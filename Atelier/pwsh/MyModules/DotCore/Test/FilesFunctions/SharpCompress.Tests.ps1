BeforeAll {
    Import-Module $PSScriptRoot/../../*.psd1 -Force
    $Temp = [IO.Path]::GetTempPath()

    # Each test gets its own directory and runs from inside it, so "the current
    # directory" in the destination rules is unambiguous
    function New-Sandbox
    {
        $dir = Join-Path ([IO.Path]::GetTempPath()) "ee-$([guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $dir
    }

    function New-TestZip
    {
        param ([string]$ZipPath, [hashtable]$Entries)
        # [IO.File] resolves relative paths against .NET's cwd, not $PWD
        if (-not [IO.Path]::IsPathRooted($ZipPath))
        {
            $ZipPath = Join-Path $PWD.ProviderPath $ZipPath
        }
        $stream = [IO.File]::Open($ZipPath, [IO.FileMode]::Create)
        $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Create)
        foreach ($key in $Entries.Keys)
        {
            $entry = $zip.CreateEntry($key)
            $writer = [IO.StreamWriter]::new($entry.Open())
            $writer.Write($Entries[$key])
            $writer.Dispose()
        }
        $zip.Dispose()
        $stream.Dispose()
    }

    # A zip written to a non-seekable stream stores sizes in a trailing data
    # descriptor, leaving zeros in the local headers. Real tooling produces these.
    function New-StreamedZip
    {
        param ([string]$ZipPath, [hashtable]$Entries)
        if (-not [IO.Path]::IsPathRooted($ZipPath))
        {
            $ZipPath = Join-Path $PWD.ProviderPath $ZipPath
        }
        if (-not ('NonSeekableWrite' -as [type]))
        {
            Add-Type -TypeDefinition @'
using System;
using System.IO;
public class NonSeekableWrite : Stream {
    private readonly Stream _inner;
    public NonSeekableWrite(Stream inner) { _inner = inner; }
    public override bool CanRead => false;
    public override bool CanSeek => false;
    public override bool CanWrite => true;
    public override long Length => throw new NotSupportedException();
    public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
    public override void Flush() { _inner.Flush(); }
    public override int Read(byte[] b, int o, int c) => throw new NotSupportedException();
    public override long Seek(long o, SeekOrigin s) => throw new NotSupportedException();
    public override void SetLength(long v) => throw new NotSupportedException();
    public override void Write(byte[] b, int o, int c) { _inner.Write(b, o, c); }
}
'@
        }
        $fs = [IO.File]::Open($ZipPath, [IO.FileMode]::Create)
        $ns = [NonSeekableWrite]::new($fs)
        $zip = [IO.Compression.ZipArchive]::new($ns, [IO.Compression.ZipArchiveMode]::Create)
        foreach ($key in $Entries.Keys)
        {
            $entry = $zip.CreateEntry($key)
            $writer = [IO.StreamWriter]::new($entry.Open())
            $writer.Write($Entries[$key])
            $writer.Dispose()
        }
        $zip.Dispose(); $ns.Dispose(); $fs.Dispose()
    }
}

Describe 'Open all archive types' {
    It 'Checks to see if <ArchiveName> can be extracted and the file <Filename> has expected contents' -TestCases @(
        @{
            # Acquired with this command
            # tar czvf test.tar.gz test.txt
            Base64FileContent        = 'H4sIACdyemkAAytJLS7RK6koYaAhMDAwMDMzUwDRQIBOGxgYGhgrGJoaGpuZmBsaGJkoAAXMTUwZFAxo6SgYKC0uSSwCOoVSc9A9N0RASEZmsUJiUXJGZlmqQkllQaoCkF9cWlCQX1SSmqJQkp+vkIgX8HINtBdGwSgYBaNgFJABAP1m/PoACAAA'
            ArchiveName              = 'test.tar.gz'
            Filename                 = 'test.txt'
            ExpectedFilenameContents = 'This archive type is supported too aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
        },
        @{
            # Acquired with this command
            # Get-ChildItem test.txt | Compress-Archive -DestinationPath test.zip
            Base64FileContent        = 'UEsDBBQAAAAIAOhrPFyGsGyBKQAAAEMAAAAIAAAAdGVzdC50eHQLycgsVkgsSs7ILEtVKKksSFXILFYoLi0oyC8qSU1RKMnPV0jEC3i5AFBLAQIUABQAAAAIAOhrPFyGsGyBKQAAAEMAAAAIAAAAAAAAAAAAAAAAAAAAAAB0ZXN0LnR4dFBLBQYAAAAAAQABADYAAABPAAAAAAA='
            ArchiveName              = 'test.zip'
            Filename                 = 'test.txt'
            ExpectedFilenameContents = 'This archive type is supported too aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
        }
    ) {
        $archiveFullPath = [IO.Path]::Join($Temp, $ArchiveName)
        $archiveBytes = [convert]::FromBase64String($Base64FileContent)
        [IO.File]::WriteAllBytes($archiveFullPath, $archiveBytes)
        Get-ChildItem $Temp/$ArchiveName | Expand-Everything -Destination $Temp -Force

        $extractedFullPath = [IO.Path]::Join($Temp, $Filename)
        Test-Path $extractedFullPath | Should -BeTrue
        Get-Content $extractedFullPath | Should -BeExactly $ExpectedFilenameContents

        Remove-Item $archiveFullPath, $extractedFullPath
    }
}

Describe 'Expand-Everything destination rules' {
    BeforeEach {
        $script:Sandbox = New-Sandbox
        $script:Origin = $PWD
        Set-Location $script:Sandbox
    }
    AfterEach {
        Set-Location $script:Origin
        Remove-Item $script:Sandbox -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'extracts a lone root file into the current directory' {
        New-TestZip -ZipPath 'solo.zip' -Entries @{ 'only.txt' = 'alone' }
        Get-ChildItem solo.zip | Expand-Everything
        Join-Path $script:Sandbox 'only.txt' | Should -Exist
        Get-Content (Join-Path $script:Sandbox 'only.txt') | Should -BeExactly 'alone'
    }

    It 'keeps the archive own top-level folder' {
        New-TestZip -ZipPath 'owned.zip' -Entries @{ 'top/a.txt' = 'a'; 'top/b.txt' = 'b' }
        Get-ChildItem owned.zip | Expand-Everything
        Join-Path $script:Sandbox 'top/a.txt' | Should -Exist
        Join-Path $script:Sandbox 'top/b.txt' | Should -Exist
    }

    It 'creates a directory named after the archive for loose root entries' {
        New-TestZip -ZipPath 'loose.zip' -Entries @{ 'a.txt' = 'a'; 'b.txt' = 'b' }
        Get-ChildItem loose.zip | Expand-Everything
        Join-Path $script:Sandbox 'loose/a.txt' | Should -Exist
        Join-Path $script:Sandbox 'loose/b.txt' | Should -Exist
    }

    It 'strips both parts of a .tar.gz name, not just .gz' {
        InModuleScope DotCore {
            Get-ArchiveBaseName 'data.tar.gz' | Should -BeExactly 'data'
            Get-ArchiveBaseName 'data.tgz' | Should -BeExactly 'data'
            Get-ArchiveBaseName 'data.tar.bz2' | Should -BeExactly 'data'
            Get-ArchiveBaseName 'data.zip' | Should -BeExactly 'data'
        }
    }

    It 'uses -Destination unconditionally regardless of contents' {
        New-TestZip -ZipPath 'loose.zip' -Entries @{ 'a.txt' = 'a'; 'b.txt' = 'b' }
        Get-ChildItem loose.zip | Expand-Everything -Destination 'chosen'
        Join-Path $script:Sandbox 'chosen/a.txt' | Should -Exist
        Join-Path $script:Sandbox 'loose' | Should -Not -Exist
    }

    It 'resolves a relative -Destination against PWD, not the .NET working directory' {
        New-TestZip -ZipPath 'rel.zip' -Entries @{ 'only.txt' = 'here' }
        Get-ChildItem rel.zip | Expand-Everything -Destination '.'
        Join-Path $script:Sandbox 'only.txt' | Should -Exist
        Join-Path ([Environment]::CurrentDirectory) 'only.txt' | Should -Not -Exist
    }
}

Describe 'Expand-Everything overwrite protection' {
    BeforeEach {
        $script:Sandbox = New-Sandbox
        $script:Origin = $PWD
        Set-Location $script:Sandbox
    }
    AfterEach {
        Set-Location $script:Origin
        Remove-Item $script:Sandbox -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'refuses to overwrite an existing file without -Force' {
        New-TestZip -ZipPath 'solo.zip' -Entries @{ 'only.txt' = 'fresh' }
        Set-Content -Path 'only.txt' -Value 'original' -NoNewline
        { Get-ChildItem solo.zip | Expand-Everything -ErrorAction Stop } | Should -Throw -ExpectedMessage '*already exist*'
        Get-Content 'only.txt' | Should -BeExactly 'original'
    }

    It 'overwrites when -Force is supplied' {
        New-TestZip -ZipPath 'solo.zip' -Entries @{ 'only.txt' = 'fresh' }
        Set-Content -Path 'only.txt' -Value 'original' -NoNewline
        Get-ChildItem solo.zip | Expand-Everything -Force
        Get-Content 'only.txt' | Should -BeExactly 'fresh'
    }

    It 'writes nothing at all when one file of many collides' {
        New-TestZip -ZipPath 'multi.zip' -Entries @{ 'a.txt' = 'a'; 'b.txt' = 'b'; 'c.txt' = 'c' }
        New-Item -ItemType Directory -Path 'multi' | Out-Null
        Set-Content -Path 'multi/b.txt' -Value 'keep' -NoNewline
        Get-ChildItem multi.zip | Expand-Everything -ErrorAction SilentlyContinue
        Join-Path $script:Sandbox 'multi/a.txt' | Should -Not -Exist
        Join-Path $script:Sandbox 'multi/c.txt' | Should -Not -Exist
        Get-Content 'multi/b.txt' | Should -BeExactly 'keep'
    }
}

Describe 'Expand-Everything safety and listing' {
    BeforeEach {
        $script:Sandbox = New-Sandbox
        $script:Origin = $PWD
        Set-Location $script:Sandbox
    }
    AfterEach {
        Set-Location $script:Origin
        Remove-Item $script:Sandbox -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'refuses an entry that escapes the destination' {
        New-TestZip -ZipPath 'evil.zip' -Entries @{ '../evil.txt' = 'pwned'; 'fine.txt' = 'ok' }
        Get-ChildItem evil.zip | Expand-Everything -Destination 'out' -ErrorAction SilentlyContinue
        Join-Path (Split-Path $script:Sandbox -Parent) 'evil.txt' | Should -Not -Exist
        Join-Path $script:Sandbox 'out/fine.txt' | Should -Not -Exist
    }

    It '-List reports entries and extracts nothing' {
        New-TestZip -ZipPath 'listing.zip' -Entries @{ 'a.txt' = 'aaa'; 'dir/b.txt' = 'bb' }
        $entries = Get-ChildItem listing.zip | Expand-Everything -List
        @($entries).Count | Should -Be 2
        ($entries | ForEach-Object Key) | Should -Contain 'a.txt'
        ($entries | Where-Object Key -eq 'a.txt').Size | Should -Be 3
        Join-Path $script:Sandbox 'a.txt' | Should -Not -Exist
        Join-Path $script:Sandbox 'listing' | Should -Not -Exist
    }

    It 'reports real sizes for a streamed zip whose local headers hold zeros' {
        New-StreamedZip -ZipPath 'streamed.zip' -Entries @{ 'big.txt' = ('x' * 500); 'small.txt' = 'hi' }
        $entries = Get-ChildItem streamed.zip | Expand-Everything -List
        ($entries | Where-Object Key -eq 'big.txt').Size | Should -Be 500
        ($entries | Where-Object Key -eq 'small.txt').Size | Should -Be 2
        ($entries | Where-Object Key -eq 'big.txt').CompressedSize | Should -BeGreaterThan 0
    }

    It 'still lists a .tar.gz, which the random-access API cannot open' {
        $b64 = 'H4sIACdyemkAAytJLS7RK6koYaAhMDAwMDMzUwDRQIBOGxgYGhgrGJoaGpuZmBsaGJkoAAXMTUwZFAxo6SgYKC0uSSwCOoVSc9A9N0RASEZmsUJiUXJGZlmqQkllQaoCkF9cWlCQX1SSmqJQkp+vkIgX8HINtBdGwSgYBaNgFJABAP1m/PoACAAA'
        [IO.File]::WriteAllBytes((Join-Path $PWD.ProviderPath 'test.tar.gz'), [convert]::FromBase64String($b64))
        $entries = Get-ChildItem test.tar.gz | Expand-Everything -List
        @($entries).Count | Should -Be 1
        $entries.Key | Should -BeExactly 'test.txt'
        $entries.Size | Should -Be 67
    }

    It 'keeps the repeated archive path out of the default view' {
        New-TestZip -ZipPath 'view.zip' -Entries @{ 'a.txt' = 'aaa' }
        $entry = Get-ChildItem view.zip | Expand-Everything -List
        $entry.PSObject.TypeNames | Should -Contain 'DotCore.ArchiveEntry'
        $shown = $entry.PSStandardMembers.DefaultDisplayPropertySet.ReferencedPropertyNames
        $shown | Should -Be @('Key', 'Size', 'CompressedSize', 'LastModifiedTime')
        # still reachable, just not displayed
        $entry.Archive | Should -Match 'view\.zip$'
    }

    It 'works through the unpack alias' {
        New-TestZip -ZipPath 'aliased.zip' -Entries @{ 'only.txt' = 'via alias' }
        Get-ChildItem aliased.zip | unpack
        Get-Content (Join-Path $script:Sandbox 'only.txt') | Should -BeExactly 'via alias'
    }

    It 'accepts a positional path without the pipeline' {
        New-TestZip -ZipPath 'positional.zip' -Entries @{ 'only.txt' = 'direct' }
        unpack './positional.zip'
        Get-Content (Join-Path $script:Sandbox 'only.txt') | Should -BeExactly 'direct'
    }

    It 'reports a missing archive without throwing' {
        { Expand-Everything -Path 'no-such-archive.zip' -ErrorAction Stop } |
            Should -Throw -ExpectedMessage '*not found*'
    }
}
