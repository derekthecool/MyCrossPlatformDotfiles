function Get-ArchiveBaseName
{
    [CmdletBinding()]
    [OutputType([string])]
    param ([string]$FileName)
    $name = [IO.Path]::GetFileName($FileName)
    # Strip a compound tarball extension whole, so foo.tar.gz -> foo, not foo.tar
    if ($name -match '^(?<base>.+)\.tar\.(gz|bz2|xz|zst|lz|lzma|Z)$') { return $Matches.base }
    if ($name -match '^(?<base>.+)\.(tgz|tbz|tbz2|txz|tzst)$') { return $Matches.base }
    return [IO.Path]::GetFileNameWithoutExtension($name)
}

function Read-ArchiveEntry
{
    [CmdletBinding()]
    param ([string]$LiteralArchivePath)
    $stream = [IO.File]::OpenRead($LiteralArchivePath)
    try
    {
        $reader = [SharpCompress.Readers.ReaderFactory]::OpenReader($stream)
        try
        {
            while ($reader.MoveToNextEntry())
            {
                $entry = $reader.Entry
                # A bare .gz carries no entry name; fall back to the archive's own
                $key = if ($entry.Key) { $entry.Key } else { Get-ArchiveBaseName $LiteralArchivePath }
                [pscustomobject]@{
                    Archive          = $LiteralArchivePath
                    Key              = $key
                    Size             = $entry.Size
                    CompressedSize   = $entry.CompressedSize
                    IsDirectory      = $entry.IsDirectory
                    LastModifiedTime = $entry.LastModifiedTime
                    Crc              = $entry.Crc
                }
            }
        } finally
        {
            $reader.Dispose()
        }
    } finally
    {
        # Tolerated double dispose: SharpCompress 0.49+ defaults LeaveStreamOpen to false
        $stream.Dispose()
    }
}

<#
    .SYNOPSIS
    Extracts any archive SharpCompress can read, or lists its contents.

    .DESCRIPTION
    Handles zip, 7z, rar, tar and tar.gz/bz2/xz/zst among others. With no
    -Destination the target is inferred from the archive's layout.

    .PARAMETER Path
    The archive to read. Accepts pipeline input from Get-ChildItem.

    .PARAMETER Destination
    Where to extract. When given it is used unconditionally.

    .PARAMETER Force
    Overwrite existing files instead of refusing.

    .PARAMETER List
    List the archive's entries and extract nothing.

    .EXAMPLE
    Get-ChildItem .\Something.zip | unpack

    .EXAMPLE
    unpack .\Something.zip -List

    .NOTES
    With no -Destination: a lone root file extracts into the current directory;
    an archive that carries its own top-level folder extracts as-is; anything
    else goes into a new directory named after the archive.
#>
function Expand-Everything
{
    [CmdletBinding(DefaultParameterSetName = 'Expand')]
    [Alias('unpack')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('FullName', 'PSPath')]
        [string]$Path,

        [Parameter(Position = 1, ParameterSetName = 'Expand')]
        [string]$Destination,

        [Parameter(ParameterSetName = 'Expand')]
        [switch]$Force,

        [Parameter(Mandatory, ParameterSetName = 'List')]
        [switch]$List
    )
    process
    {
        $archive = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Path)
        if (-not (Test-Path -LiteralPath $archive -PathType Leaf))
        {
            Write-Error "Archive not found: $Path"
            return
        }

        try
        {
            $entries = @(Read-ArchiveEntry -LiteralArchivePath $archive)
        } catch
        {
            Write-Error "Failed to read '$Path': $_"
            return
        }

        if ($List)
        {
            $entries
            return
        }

        # $PWD, never [Environment]::CurrentDirectory, which is what [IO.*] would use
        $here = $PWD.ProviderPath
        $keys = @($entries | Where-Object { -not $_.IsDirectory } | ForEach-Object { $_.Key -replace '\\', '/' })
        if ($keys.Count -eq 0)
        {
            Write-Warning "No files to extract from '$Path'"
            return
        }

        $rooted = @($keys | Where-Object { $_ -notmatch '/' })
        $topLevels = @($keys | ForEach-Object { ($_ -split '/')[0] } | Select-Object -Unique)

        $target = if ($Destination)
        {
            $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Destination)
        } elseif ($keys.Count -eq 1 -and $rooted.Count -eq 1)
        {
            $here
        } elseif ($rooted.Count -eq 0 -and $topLevels.Count -eq 1)
        {
            $here
        } else
        {
            Join-Path $here (Get-ArchiveBaseName $archive)
        }
        $target = [IO.Path]::GetFullPath($target)

        # GetFullPath keeps a trailing separator, and a drive root always has one, so
        # normalise before prefix matching rather than blindly appending
        $boundary = $target
        if (-not $boundary.EndsWith([IO.Path]::DirectorySeparatorChar))
        {
            $boundary += [IO.Path]::DirectorySeparatorChar
        }

        # Plan every write before making any, so a rejected archive leaves no partial tree
        $plan = @{}
        foreach ($key in $keys)
        {
            $full = [IO.Path]::GetFullPath([IO.Path]::Combine($target, ($key -replace '^/+', '')))
            if (-not $full.StartsWith($boundary, [StringComparison]::Ordinal))
            {
                Write-Error "Refusing '$Path': entry escapes the destination: $key"
                return
            }
            $plan[$key] = $full
        }

        $existing = @($plan.Values | Where-Object { Test-Path -LiteralPath $_ })
        if ($existing.Count -gt 0 -and -not $Force)
        {
            $sample = ($existing | Select-Object -First 5) -join ', '
            Write-Error "Refusing '$Path': $($existing.Count) file(s) already exist, use -Force. $sample"
            return
        }

        Write-Verbose "Expanding '$archive' into '$target'"
        [IO.Directory]::CreateDirectory($target) | Out-Null

        try
        {
            $stream = [IO.File]::OpenRead($archive)
            try
            {
                $reader = [SharpCompress.Readers.ReaderFactory]::OpenReader($stream)
                try
                {
                    while ($reader.MoveToNextEntry())
                    {
                        if ($reader.Entry.IsDirectory) { continue }
                        $key = if ($reader.Entry.Key) { $reader.Entry.Key } else { Get-ArchiveBaseName $archive }
                        $out = $plan[($key -replace '\\', '/')]
                        if (-not $out) { continue }

                        $outDir = [IO.Path]::GetDirectoryName($out)
                        if ($outDir) { [IO.Directory]::CreateDirectory($outDir) | Out-Null }

                        $outStream = [IO.File]::Create($out)
                        try
                        {
                            $reader.WriteEntryTo($outStream)
                        } finally
                        {
                            $outStream.Dispose()
                        }
                    }
                } finally
                {
                    $reader.Dispose()
                }
            } finally
            {
                $stream.Dispose()
            }
        } catch
        {
            Write-Error "Failed to expand '$Path': $_"
        }
    }
}
