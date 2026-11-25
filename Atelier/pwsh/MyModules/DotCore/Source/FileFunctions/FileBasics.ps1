function ConvertFrom-Base64
{
    [Alias('ConvertFrom-64')]
    param (
        [Parameter(Mandatory, ValueFromPipeline)]
        [ValidatePattern('^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$')]
        [string[]]$Base64String,
        [switch]$AsText
    )
    process
    {
        foreach ($b64 in $Base64String)
        {
            if ($AsText)
            {
                [System.Text.Encoding]::UTF8.GetString([convert]::FromBase64String($b64))
            } else
            {
                [convert]::FromBase64String($b64)
            }
        }
    }
}

function ConvertTo-Base64
{
    [Alias('ConvertTo-64')]
    param (
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName, ParameterSetName = "Path")]
        [System.IO.FileInfo[]]$Path,

        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName, ParameterSetName = "String")]
        [string[]]$String,

        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName, ParameterSetName = "ByteArray")]
        [byte[]]$Bytes
    )
    begin
    {
        Write-Verbose "Parameters received: $($PSBoundParameters | Out-String)"
        Write-Verbose "Using parameter set $($PSCmdlet.ParameterSetName)"
        $AllBytes = New-Object System.Collections.Generic.List[byte]
    }
    process
    {
        Write-Verbose "Value of Path: $($Path | Out-String)"
        Write-Verbose "Value of String: $($String | Out-String)"
        Write-Verbose "Value of Bytes: $($Bytes | Out-String)"
        if ($Path)
        {
            foreach ($pathItem in $Path)
            {
                $fileBytes = [IO.File]::ReadAllBytes($pathItem)
                $AllBytes.AddRange($fileBytes)
            }
        }

        if ($String)
        {
            foreach ($stringItem in $String)
            {
                foreach ($textByte in [System.Text.Encoding]::UTF8.GetBytes($stringItem))
                {
                    $AllBytes.Add($textByte)
                }
            }
        }

        if ($Bytes)
        {
            # $AllBytes.AddRange($Byte)
            foreach ($byteItem in $Bytes)
            {
                $AllBytes.Add($byteItem)
            }
        }
    }
    end
    {
        [convert]::ToBase64String($AllBytes)
    }
}

<#
.SYNOPSIS
    Replaces text in files, or removes whole lines matching a pattern.
.EXAMPLE
    Get-ChildItem *.md | Edit-Content 'colour' 'color'
.EXAMPLE
    Edit-Content -Path notes.txt -Pattern '^\s*#' -Delete
.EXAMPLE
    Get-Content app.log | Edit-Content 'DEBUG' -Remove
.NOTES
    Piped file objects are edited in place; piped strings are filtered to the
    pipeline instead, one line at a time, leaving no file touched.
    -Remove is line-wise, so a pattern containing a newline never matches.
    Line endings and any byte order mark are preserved as-is.
#>
function Edit-Content
{
    # The default must be a Text set: a Path default resolves the Path/Text ambiguity
    # toward itself and piped strings then fail to bind at all
    [CmdletBinding( SupportsShouldProcess, ConfirmImpact = 'Medium', DefaultParameterSetName = 'TextReplace')]
    [Alias('psed')]
    [Alias('ec')]
    param (
        # By property name only, so Get-ChildItem binds here via PSPath while piped
        # strings fall through to -InputObject, the way Select-String resolves the two
        [Parameter(Mandatory, ValueFromPipelineByPropertyName, ParameterSetName = 'PathReplace')]
        [Parameter(Mandatory, ValueFromPipelineByPropertyName, ParameterSetName = 'PathRemove')]
        [Alias('PSPath', 'FullName')]
        [string[]]$Path,

        [Parameter(Mandatory, ValueFromPipeline, ParameterSetName = 'TextReplace')]
        [Parameter(Mandatory, ValueFromPipeline, ParameterSetName = 'TextRemove')]
        [AllowEmptyString()]
        [string[]]$InputObject,

        [Parameter( Mandatory, Position = 0)]
        [regex]$Pattern,

        # Mandatory alone rejects ''
        [Parameter( Mandatory, Position = 1, ParameterSetName = 'PathReplace')]
        [Parameter( Mandatory, Position = 1, ParameterSetName = 'TextReplace')]
        [AllowEmptyString()]
        [string]$Replacement,

        [Parameter( Mandatory, ParameterSetName = 'PathRemove')]
        [Parameter( Mandatory, ParameterSetName = 'TextRemove')]
        [Alias('RemoveLine', 'DeleteLine', 'Delete')]
        [switch]$Remove
    )
    process
    {
        # Not `if ($Remove)`: -Remove:$false still selects a Remove set, and would fall
        # through to replace with an unbound $Replacement, deleting the text instead.
        $removing = $PSCmdlet.ParameterSetName -in 'PathRemove', 'TextRemove'

        if ($PSCmdlet.ParameterSetName -in 'TextReplace', 'TextRemove')
        {
            # Nothing reaches disk, so no ShouldProcess: -WhatIf just passes text through
            foreach ($line in $InputObject)
            {
                if (-not $removing)
                {
                    $line -replace $Pattern, $Replacement
                } elseif (-not $Pattern.IsMatch($line))
                {
                    $line
                }
            }
            return
        }

        foreach ($file in $Path)
        {
            # [IO.*] resolves against .NET's working directory, not PowerShell's. This
            # throws on anything drive-like, so a stray string stays a tidy error.
            try
            {
                $fullPath = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($file)
            } catch
            {
                Write-Error "Not a usable path: $file"
                continue
            }
            if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf))
            {
                Write-Error "File not found: $file"
                continue
            }
            $fileName = Split-Path -Path $fullPath -Leaf
            Write-Verbose "Processing file $fileName"

            # Detects and strips a BOM; CurrentEncoding is what to write back with.
            # No BOM keeps the UTF8Encoding($false) fallback, which emits no preamble.
            $reader = [IO.StreamReader]::new($fullPath, [Text.UTF8Encoding]::new($false), $true)
            try
            {
                $rawContent = $reader.ReadToEnd()
                $encoding = $reader.CurrentEncoding
            } finally
            {
                $reader.Dispose()
            }

            if ($removing)
            {
                # Captured delimiter keeps each line's own terminator:
                # text, eol, text, eol, ..., text
                $segments = [regex]::Split($rawContent, '(\r\n|\n|\r)')

                # Trailing '' is a phantom line when the file ended with a terminator;
                # counting it inflates the -WhatIf count. The Count -gt 1 guard matters:
                # $segments[0..-1] on a 1-element array returns TWO elements, not zero.
                if ($segments.Count -gt 1 -and $segments[-1] -eq '')
                {
                    $segments = $segments[0..($segments.Count - 2)]
                } elseif ($segments.Count -eq 1 -and $segments[0] -eq '')
                {
                    $segments = @()
                }

                $keptContent = [System.Text.StringBuilder]::new()
                $removedLines = [System.Collections.Generic.List[string]]::new()
                for ($i = 0; $i -lt $segments.Count; $i += 2)
                {
                    $lineText = $segments[$i]
                    # Survivors keep their own terminator, so a mixed CRLF/LF/CR file is
                    # preserved byte for byte. No $IsWindows fallback: it is unreachable.
                    $lineEnding = if ($i + 1 -lt $segments.Count) { $segments[$i + 1] } else { '' }

                    # .IsMatch honours the regex object's options, matching the
                    # case-SENSITIVE behaviour of `-replace` with a [regex] LHS below
                    if ($Pattern.IsMatch($lineText))
                    {
                        $removedLines.Add($lineText)
                    } else
                    {
                        [void]$keptContent.Append($lineText).Append($lineEnding)
                    }
                }

                $removedCount = $removedLines.Count
                if ($removedCount -eq 0)
                {
                    Write-Verbose "No lines matched '$Pattern' in $fileName; leaving it untouched"
                    continue
                }

                if ($PSCmdlet.ShouldProcess("Removing $removedCount line(s) matching '$Pattern' from file $fileName $($removedLines | Out-String)"))
                {
                    [IO.File]::WriteAllText($fullPath, $keptContent.ToString(), $encoding)
                } else
                {
                    Write-Output "Would remove $removedCount line(s) matching '$Pattern' from file $fileName $($removedLines | Out-String)"
                }
            } else
            {
                # Not [regex]::Matches($s, $Pattern): the static overload coerces
                # $Pattern back to a string and drops its RegexOptions
                $matchesFound = $Pattern.Matches($rawContent)
                $matchCount = @($matchesFound).Count
                if ($matchCount -eq 0)
                {
                    Write-Verbose "No occurrences of '$Pattern' in $fileName; leaving it untouched"
                    continue
                }

                if ($PSCmdlet.ShouldProcess("Replacing $matchCount occurrences in file $fileName $($matchesFound | Out-String)"))
                {
                    $updatedContent = $rawContent -replace $Pattern, $Replacement
                    [IO.File]::WriteAllText($fullPath, $updatedContent, $encoding)
                } else
                {
                    Write-Output "Would replace $matchCount occurrences in file $fileName $($matchesFound | Out-String)"
                }
            }
        }
    }
}
