<#
    .SYNOPSIS
    Stream dissected packets from a pcap/pcapng file as PowerShell objects

    .DESCRIPTION
    Runs tshark -T json and parses its output one packet at a time, emitting each
    packet as soon as tshark prints it. Memory stays flat, and a downstream
    Select-Object -First stops tshark early. Field names lose their protocol prefix
    (ip.src -> src) under each protocol layer in Data.

    .PARAMETER Path
    Path to the input pcap/pcapng file

    .PARAMETER DisplayFilter
    tshark display filter (-Y), e.g. 'mqtt' or 'ip.addr == 10.0.0.1'

    .PARAMETER First
    Stop after this many packets (tshark -c)

    .PARAMETER Protocol
    Only include these protocols' fields in Data (tshark -J). frame is always included.

    .PARAMETER DecodeAs
    tshark decode-as rules (-d), e.g. 'tcp.port==1886-1888,mqtt'

    .PARAMETER TsharkArgument
    Extra arguments passed to tshark unchanged

    .EXAMPLE
    PS> Read-Pcap .\capture.pcap -DisplayFilter sip -Protocol sip | Select-Object -First 10

    .EXAMPLE
    PS> Get-ChildItem *.pcap | Read-Pcap -DecodeAs 'tcp.port==1886-1888,mqtt' | Group-Object HighestProtocol
#>
function Read-Pcap
{
    [CmdletBinding()]
    param (
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName, Position = 0)]
        [Alias('FullName', 'LiteralPath')]
        [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
        [string]$Path,

        [string]$DisplayFilter,

        [ValidateRange(1, [int]::MaxValue)]
        [int]$First,

        [string[]]$Protocol,

        [string[]]$DecodeAs,

        [string[]]$TsharkArgument
    )

    begin
    {
        Find-Tshark
        $tshark = (Get-Command tshark -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
        # Strip "proto." from keys only; values such as "10.0.0.1" must stay intact
        $keyPrefix = [regex]::new('(?m)^(\s*)"[\w-]+\.(?=[^"]*":)', 'Compiled')
    }

    process
    {
        # The child process does not share PowerShell's current location
        $fullPath = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Path)

        # Shared by both tshark runs so they select and decode the same packets
        $commonArgs = [System.Collections.Generic.List[string]]@('-r', $fullPath)
        if ($DisplayFilter) { $commonArgs.AddRange([string[]]@('-Y', $DisplayFilter)) }
        if ($First) { $commonArgs.AddRange([string[]]@('-c', $First)) }
        foreach ($rule in $DecodeAs) { $commonArgs.AddRange([string[]]@('-d', $rule)) }
        if ($TsharkArgument) { $commonArgs.AddRange($TsharkArgument) }

        $jsonArgs = [System.Collections.Generic.List[string]]@('-T', 'json', '--no-duplicate-keys')
        if ($Protocol)
        {
            $jsonFilter = (@('frame') + $Protocol | Select-Object -Unique) -join ' '
            $jsonArgs.AddRange([string[]]@('-J', $jsonFilter))
        }
        $jsonArgs.AddRange($commonArgs)

        # tshark's JSON omits Wireshark's summary columns, so a cheap fields run streams them alongside
        $columnArgs = [System.Collections.Generic.List[string]]@('-T', 'fields', '-E', 'separator=/t', '-E', 'quote=n',
            '-e', 'frame.number', '-e', '_ws.col.Source', '-e', '_ws.col.Destination',
            '-e', '_ws.col.Protocol', '-e', 'frame.len', '-e', '_ws.col.Info')
        $columnArgs.AddRange($commonArgs)

        $procs = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()
        try
        {
            $jsonProc = Start-TsharkProcess -Tshark $tshark -ArgumentList $jsonArgs
            $procs.Add($jsonProc)
            $columnProc = Start-TsharkProcess -Tshark $tshark -ArgumentList $columnArgs
            $procs.Add($columnProc)

            $stderr = $jsonProc.StandardError.ReadToEndAsync()
            $null = $columnProc.StandardError.ReadToEndAsync()
            $reader = $jsonProc.StandardOutput
            $columnReader = $columnProc.StandardOutput
            $packet = [System.Text.StringBuilder]::new()

            # tshark pretty-prints each packet between "  {" and "  }," / "  }"
            while ($null -ne ($line = $reader.ReadLine()))
            {
                if ($line -ceq '  {') { [void]$packet.Clear() }
                [void]$packet.AppendLine($line)
                if ($line -cne '  },' -and $line -cne '  }') { continue }

                # Read the matching column line before any 'continue' so the two runs stay in step
                $columns = if ($columnReader) { $columnReader.ReadLine() }

                $json = $keyPrefix.Replace($packet.ToString().TrimEnd().TrimEnd(','), '$1"')
                $parseError = $null
                $parsed = [Microsoft.PowerShell.Commands.JsonObject]::ConvertFromJson($json, [ref]$parseError)
                if ($parseError)
                {
                    $PSCmdlet.WriteError($parseError)
                    continue
                }

                $layers = $parsed._source.layers
                $frame = $layers.frame
                $number = [int]$frame.number

                $time = $null
                if ($frame.time_epoch -match '^(\d+)(?:\.(\d+))?$')
                {
                    $ticks = [long]$Matches[1] * [TimeSpan]::TicksPerSecond
                    if ($Matches[2]) { $ticks += [long]$Matches[2].PadRight(7, '0').Substring(0, 7) }
                    $time = [DateTime]::UnixEpoch.AddTicks($ticks)
                }

                $highest = if ($frame.protocols) { ($frame.protocols -split ':')[-1] }
                else { $layers.PSObject.Properties | Select-Object -Last 1 -ExpandProperty Name }

                # Info may itself contain tabs, so cap the split at the 6 known columns
                $col = if ($columns) { $columns.Split("`t", 6) }
                if ($col -and $col.Count -eq 6 -and [int]$col[0] -ne $number)
                {
                    Write-Warning "${Path}: column output out of step with JSON at frame $number; dropping summary columns"
                    $columnReader = $null
                    $col = $null
                }
                $hasColumns = $col -and $col.Count -eq 6

                [PSCustomObject]@{
                    PSTypeName      = 'DotPcap.Packet'
                    Number          = $number
                    Time            = $time
                    Source          = if ($hasColumns) { $col[1] }
                    Destination     = if ($hasColumns) { $col[2] }
                    Protocol        = if ($hasColumns) { $col[3] } else { $highest }
                    Length          = [int]$frame.len
                    Info            = if ($hasColumns) { $col[5] }
                    HighestProtocol = $highest
                    Data            = $layers
                    Path            = $fullPath
                }
            }

            $jsonProc.WaitForExit()
            if ($jsonProc.ExitCode -ne 0)
            {
                $message = $stderr.GetAwaiter().GetResult().Trim()
                if ($message -match 'cut short')
                {
                    Write-Warning "${Path}: $message"
                } else
                {
                    Write-Error "tshark exited with code $($jsonProc.ExitCode) reading ${Path}: $message"
                }
            }
        } finally
        {
            # Runs on pipeline stop (e.g. Select-Object -First) so tshark never outlives us
            foreach ($proc in $procs)
            {
                if (-not $proc.HasExited) { $proc.Kill($true) }
                $proc.Dispose()
            }
        }
    }
}

function Start-TsharkProcess
{
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Tshark,

        [Parameter(Mandatory)]
        [string[]]$ArgumentList
    )

    $psi = [System.Diagnostics.ProcessStartInfo]::new($Tshark)
    foreach ($arg in $ArgumentList) { $psi.ArgumentList.Add($arg) }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    Write-Verbose "tshark $($ArgumentList -join ' ')"
    [System.Diagnostics.Process]::Start($psi)
}

function Find-Tshark
{
    if (-not $(Get-Command tshark -ErrorAction SilentlyContinue))
    {
        throw "The command [tshark] not found, cannot continue program"
    }
}

function Find-Mergecap
{
    if (-not $(Get-Command mergecap -ErrorAction SilentlyContinue))
    {
        throw "The command [mergecap] not found, cannot continue program"
    }
}


function Split-Pcap
{
    param (
        [Parameter(Mandatory, ValueFromPipeline, Position = 0)]
        [ValidateScript({ Test-Path -Path $_ -PathType Leaf })]
        [string]$Path
    )

    # for stream in $(tshark -r "$file" -T fields -e tcp.stream | sort -n | uniq); do
    #     tshark -r "$file" -Y "tcp.stream in {$stream}" # -w "$file.stream_$stream.pcap"
    # done

    tshark -r MqttTcpdumpCapture_2025-09-10_1757540368.pcap -T fields -e mqtt.clientid | Sort-Object -Unique | Where-Object { $_ } | ForEach-Object { tshark -r MqttTcpdumpCapture_2025-09-10_1757540368.pcap -T fields -e tcp.stream --display-filter "mqtt contains `"$_`"" }
}

function Get-PcapField
{
    param (
        [Parameter(Mandatory, ValueFromPipeline)]
        [ValidateScript({ Test-Path -Path $_ -PathType Leaf })]
        [string]$Path,
        [Parameter(Mandatory, Position = 0)]
        [string]$Field,
        [string]$DisplayFilter = ''
    )
    process
    {
        Write-Verbose "Processing Path: $Path, Field: $Field, DisplayFilter: $DisplayFilter"
        tshark -r "$Path" -d "tcp.port==1886-1888,mqtt" -T fields -e "$Field" --display-filter $DisplayFilter 2>$null |
            Where-Object { $_ } |
            Sort-Object -Unique
    }
}


function Get-PcapTcpStream
{
    param (
        [Parameter(Mandatory, ValueFromPipeline, Position = 0)]
        [ValidateScript({ Test-Path -Path $_ -PathType Leaf })]
        [string]$Path
    )
    process
    {
        $Path | Get-PcapField -Field 'tcp.stream'
    }
}

<#
    .SYNOPSIS
    Split pcap network captures into multiple pcaps grouped by mqtt client id

    .DESCRIPTION
    Using tshark find all mqtt client ids and associated tcp streams and group them into new pcap files

    .PARAMETER Path
    Path to the input pcap/pcapng file

    .PARAMETER ClientIdFilter
    Regex to filter client ids to keep, ".+" by default

    .EXAMPLE
    # Basic example with a ClientIdFilter set to 6 letter long client ids
    PS> Split-PcapMqtt -Path .\MqttTcpdumpCapture_2025-06-12_1749744827.pcap -ClientIdFilter '^\w{6}$'
#>
function Split-PcapMqtt
{
    param (
        [Parameter(Mandatory, ValueFromPipeline, Position = 0)]
        [ValidateScript({ Test-Path -Path $_ -PathType Leaf })]
        [string]$Path,
        [string]$ClientIdFilter = ".+"
    )
    begin
    {
        Write-Verbose "Begin parsing pcap files for mqtt data with ClientIdFilter: $ClientIdFilter"
        $script:allPaths = @()
    }
    process
    {
        $script:allPaths += $Path
    }

    end
    {
        $file_index = 0
        Write-Verbose "Processing $($script:allPaths.Length) files"
        $script:AllPaths | ForEach-Object {
            $CurrentPath = $_
            $client_ids = $CurrentPath |
                Get-PcapField -Field 'mqtt.clientid' |
                Where-Object { $_ -match $ClientIdFilter }

                if ($client_ids)
                {
                    Write-Verbose "$client_ids"
                } else
                {
                    Write-Verbose "No mqtt client ids matching pattern ($ClientIdFilter) were found in file $((Get-ChildItem $CurrentPath).Name)"
                }

                $FilesPercentComplete = [Math]::Floor(($file_index / $script:allPaths.Length) * 100)
                Write-Progress -Id 1 -Activity $MyInvocation.MyCommand.Name -Status "File Percent complete: $FilesPercentComplete, Current Item: $((Get-ChildItem $CurrentPath).Name)" -PercentComplete $FilesPercentComplete
                $client_count = $client_ids.Length
                $count = 0
                $client_ids |
                    ForEach-Object { 
                        $count++
                        $streams = Get-PcapField -Path $CurrentPath -Field 'tcp.stream' -DisplayFilter "mqtt.clientid contains `"$_`"" | Join-String -Separator ','
                        $outputDirectory = "$([System.IO.Path]::GetFileNameWithoutExtension($CurrentPath))_parsed"
                        New-Item -ItemType Directory -ErrorAction SilentlyContinue $outputDirectory | Out-Null
                        tshark -r "$CurrentPath" -Y "tcp.stream in {$streams}" -w "$outputDirectory/mqtt_session_${_}.pcap" 2>$null
                        $PercentComplete = $([Math]::Floor(($count / $client_count) * 100))
                        Write-Progress -Id 2 -Activity $MyInvocation.MyCommand.Name -Status "Percent complete: $PercentComplete, Current Item: $_" -PercentComplete $PercentComplete
                    }
                    $file_index++
                }
            }
        }

        function Get-PcapSummary
        {
            param (
                [Parameter(Mandatory, ValueFromPipeline, Position = 0)]
                [ValidateScript({ Test-Path -Path $_ -PathType Leaf })]
                [string]$Path
            )
            process
            {
                # Throw away stderr with all calls to these commands
                $summary = capinfos -T -m $Path 2>$null | ConvertFrom-Csv
                if (-not $? -or $LASTEXITCODE -ne 0)
                {
                    Write-Verbose "capinfos failed - attempting to fix corrupted final packets of the pcap file"
                    $packetCount = (tshark -r $Path 2>$null | Measure-Object).Count
                    Write-Verbose "Using tshark to count packets found: $packetCount"
                    if ($packetCount -le 0)
                    {
                        throw "tshark could not read the packet count"
                    }

                    # Edit the pcap in place cutting out the corrupted packets
                    editcap $Path $Path -r 0-$($packetCount) 2>$null
                    if (-not $? -or $LASTEXITCODE -ne 0)
                    {
                        throw "editcap failure"
                    }
                    Write-Verbose "Successfully repaired pcap file using editcap"

                    # Finally rerun the initial command
                    $summary = capinfos -T -m $Path 2>$null | ConvertFrom-Csv
                    if (-not $? -or $LASTEXITCODE -ne 0)
                    {
                        throw "capinfos failure"
                    }
                }
                $protocols = tshark -T fields -e _ws.col.Protocol -r "$Path" | Sort-Object -Unique
                if (-not $? -or $LASTEXITCODE -ne 0)
                {
                    throw "tshark failure"
                }

                $summary | Add-Member -MemberType NoteProperty -Name Protocols -Value $protocols
                $summary | Where-Object { $_.'Number of packets' }
            }
        }

        function Join-Pcap
        {
            param(
                [Parameter(ValueFromPipeline, Mandatory)]
                [string[]]$Path,
                [Parameter(Mandatory)]
                [string]$OutputPath
            )
            begin
            {
                Find-Mergecap
                $paths = @()
            }
            process
            {
                foreach ($item in $Path)
                {
                    $paths += $item
                }
            }
            end
            {
                # mergecap command: -w $OutputPath @paths | Write-Verbose
                & mergecap -w $OutputPath @paths
            }
        }
