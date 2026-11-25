BeforeAll {
    Import-Module $PSScriptRoot/../../*.psd1 -Force
}

Describe 'ConvertFrom-Base64' {
    It 'ConvertFrom-Base64 with input <Base64Text> converts to <Expected>' -TestCases @(
        @{
            Base64Text = "SGVsbG8gd29ybGQ="
            Expected   = [System.Text.Encoding]::UTF8.GetBytes("Hello world")
        },
        @{
            Base64Text = "AQIDBAUGBwgJCg=="
            Expected   = [byte[]]@(1 .. 10)
        }
    ) {
        $Base64Text | ConvertFrom-Base64 | Should -BeExactly $Expected
    }

    It 'ConvertFrom-Base64 with input <Base64Text> converts to text <ExpectedText>' -TestCases @(
        @{
            Base64Text   = "SGVsbG8gd29ybGQ="
            ExpectedText = "Hello world"
        },
        @{
            Base64Text   = "REVGR0hJSktMTU5PUA=="
            ExpectedText = "DEFGHIJKLMNOP"
        }
    ) {
        $Base64Text | ConvertFrom-Base64 -AsText | Should -BeExactly $ExpectedText
    }
}

$ConvertToTestCases = @(
    @{
        InputBytes           = [byte[]]@(1 .. 10)
        ExpectedBase64String = 'AQIDBAUGBwgJCg=='
    }
)

Describe 'ConvertTo-Base64' {
    It 'ConvertTo-Base64 with input through pipeline <InputBytes> converts to <ExpectedBase64String>' -TestCases $ConvertToTestCases {
        $InputBytes | ConvertTo-Base64 | Should -BeExactly $ExpectedBase64String
        # Aliased version
        $InputBytes | ConvertTo-64 | Should -BeExactly $ExpectedBase64String
    }
    It 'ConvertTo-Base64 with input as argument <InputBytes> converts to <ExpectedBase64String>' -TestCases $ConvertToTestCases {
        ConvertTo-Base64 -Bytes $InputBytes | Should -BeExactly $ExpectedBase64String
        # Aliased version
        ConvertTo-64 -Bytes $InputBytes | Should -BeExactly $ExpectedBase64String
    }
}

$EditContentRemoveCases = @(
    @{ Name = 'a line in the middle of an LF file'
        Content = "a`nb`nc"; Pattern = '^b$'; Expected = "a`nc"
    }
    @{ Name = 'a line from an LF file with a trailing newline'
        Content = "a`nb`nc`n"; Pattern = '^b$'; Expected = "a`nc`n"
    }
    @{ Name = 'a line from a CRLF file with a trailing newline'
        Content = "a`r`nb`r`nc`r`n"; Pattern = '^b$'; Expected = "a`r`nc`r`n"
    }
    @{ Name = 'a line from a CRLF file with no trailing newline'
        Content = "a`r`nb`r`nc"; Pattern = '^b$'; Expected = "a`r`nc"
    }
    @{ Name = 'a line while keeping each surviving terminator in a mixed file'
        Content = "a`r`nb`nc`r"; Pattern = '^b$'; Expected = "a`r`nc`r"
    }
    @{ Name = 'a line from a file using lone CR terminators'
        Content = "a`rb`rc"; Pattern = '^b$'; Expected = "a`rc"
    }
    @{ Name = 'the last unterminated line, keeping its predecessor terminator'
        Content = "a`r`nb"; Pattern = '^b$'; Expected = "a`r`n"
    }
    @{ Name = 'the first line'
        Content = "a`r`nb`nc"; Pattern = '^a$'; Expected = "b`nc"
    }
    @{ Name = 'a single line with no terminator'
        Content = 'only'; Pattern = 'only'; Expected = ''
    }
    @{ Name = 'a single line with a terminator'
        Content = "only`n"; Pattern = 'only'; Expected = ''
    }
    @{ Name = 'every line of a file with a trailing newline'
        Content = "x`nx`nx`n"; Pattern = '^x$'; Expected = ''
    }
    @{ Name = 'every line of a file with no trailing newline'
        Content = "x`nx`nx"; Pattern = '^x$'; Expected = ''
    }
    @{ Name = 'nothing when no line matches'
        Content = "a`r`nb`r`n"; Pattern = 'zzz'; Expected = "a`r`nb`r`n"
    }
    @{ Name = 'nothing from an empty file'
        Content = ''; Pattern = '.*'; Expected = ''
    }
    @{ Name = 'a blank line exactly once, ignoring the phantom trailing segment'
        Content = "a`n`nb`n"; Pattern = '^$'; Expected = "a`nb`n"
    }
    @{ Name = 'nothing for a pattern spanning a newline, since -Remove is line-wise'
        Content = "a`nb`n"; Pattern = "a`nb"; Expected = "a`nb`n"
    }
    @{ Name = 'nothing from a file that is a single terminator'
        Content = "`n"; Pattern = 'zzz'; Expected = "`n"
    }
)

Describe 'Edit-Content' {
    # [IO.File]::WriteAllText / ReadAllText rather than Set-Content / Get-Content -Raw:
    # WriteAllText is byte-exact on every platform, and Get-Content -Raw returns $null
    # rather than '' for a zero-byte file, which breaks the 'every line removed' cases.
    BeforeAll {
        $script:Utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    }

    It 'Edit-Content works as expected' -TestCases @(
        @{
            Content                         = 'Hello world'
            ReplacementArgs                 = @{
                Pattern     = 'Hello'
                Replacement = 'Goodbye'
                Confirm     = $false
            }
            ExpectedContentAfterReplacement = 'Goodbye world'
        }
    ) {
        Set-Content -Path ($tempFile = [IO.Path]::GetTempFileName()) -Value $Content -NoNewline
        Get-ChildItem $tempFile | Edit-Content @ReplacementArgs
        Get-Content -Raw $tempFile | Should -BeExactly $ExpectedContentAfterReplacement
        Remove-Item $tempFile
    }

    It 'replaces when -Path is supplied directly instead of through the pipeline' {
        $tempFile = [IO.Path]::GetTempFileName()
        try
        {
            [IO.File]::WriteAllText($tempFile, 'Hello world', $script:Utf8NoBom)
            Edit-Content -Path $tempFile -Pattern 'Hello' -Replacement 'Goodbye' -Confirm:$false
            [IO.File]::ReadAllText($tempFile) | Should -BeExactly 'Goodbye world'
        } finally
        {
            Remove-Item $tempFile -ErrorAction SilentlyContinue
        }
    }

    It 'replaces with an empty string' {
        $tempFile = [IO.Path]::GetTempFileName()
        try
        {
            [IO.File]::WriteAllText($tempFile, 'Hello world', $script:Utf8NoBom)
            Edit-Content -Path $tempFile -Pattern 'Hello ' -Replacement '' -Confirm:$false
            [IO.File]::ReadAllText($tempFile) | Should -BeExactly 'world'
        } finally
        {
            Remove-Item $tempFile -ErrorAction SilentlyContinue
        }
    }

    It '-Remove removes <Name>' -TestCases $EditContentRemoveCases {
        $tempFile = [IO.Path]::GetTempFileName()
        try
        {
            [IO.File]::WriteAllText($tempFile, $Content, $script:Utf8NoBom)
            Get-ChildItem $tempFile | Edit-Content $Pattern -Remove -Confirm:$false
            [IO.File]::ReadAllText($tempFile) | Should -BeExactly $Expected
        } finally
        {
            Remove-Item $tempFile -ErrorAction SilentlyContinue
        }
    }

    It '-Remove removes <Name> when -Path is supplied directly' -TestCases $EditContentRemoveCases {
        $tempFile = [IO.Path]::GetTempFileName()
        try
        {
            [IO.File]::WriteAllText($tempFile, $Content, $script:Utf8NoBom)
            Edit-Content -Path $tempFile -Pattern $Pattern -Remove -Confirm:$false
            [IO.File]::ReadAllText($tempFile) | Should -BeExactly $Expected
        } finally
        {
            Remove-Item $tempFile -ErrorAction SilentlyContinue
        }
    }

    It 'accepts -<SwitchName> as an alias for -Remove' -TestCases @(
        @{ SwitchName = 'Remove' }
        @{ SwitchName = 'RemoveLine' }
        @{ SwitchName = 'DeleteLine' }
        @{ SwitchName = 'Delete' }
    ) {
        $tempFile = [IO.Path]::GetTempFileName()
        try
        {
            [IO.File]::WriteAllText($tempFile, "a`r`nb`r`nc`r`n", $script:Utf8NoBom)
            $removeArgs = @{ $SwitchName = $true; Pattern = '^b$'; Confirm = $false }
            Get-ChildItem $tempFile | Edit-Content @removeArgs
            [IO.File]::ReadAllText($tempFile) | Should -BeExactly "a`r`nc`r`n"
        } finally
        {
            Remove-Item $tempFile -ErrorAction SilentlyContinue
        }
    }

    It 'removes lines through the <FunctionAlias> alias' -TestCases @(
        @{ FunctionAlias = 'psed' }
        @{ FunctionAlias = 'ec' }
    ) {
        $tempFile = [IO.Path]::GetTempFileName()
        try
        {
            [IO.File]::WriteAllText($tempFile, "a`nb`nc`n", $script:Utf8NoBom)
            $removeArgs = @{ Remove = $true; Pattern = '^b$'; Confirm = $false }
            Get-ChildItem $tempFile | & $FunctionAlias @removeArgs
            [IO.File]::ReadAllText($tempFile) | Should -BeExactly "a`nc`n"
        } finally
        {
            Remove-Item $tempFile -ErrorAction SilentlyContinue
        }
    }

    It '-Remove -WhatIf reports the line count and leaves the file untouched' {
        $tempFile = [IO.Path]::GetTempFileName()
        try
        {
            [IO.File]::WriteAllText($tempFile, "a`r`nb`r`nc`r`n", $script:Utf8NoBom)
            $output = Get-ChildItem $tempFile | Edit-Content '^b$' -Remove -WhatIf
            ($output | Out-String) | Should -Match 'Would remove 1 line'
            [IO.File]::ReadAllText($tempFile) | Should -BeExactly "a`r`nb`r`nc`r`n"
        } finally
        {
            Remove-Item $tempFile -ErrorAction SilentlyContinue
        }
    }

    It 'is case sensitive, matching the -replace behaviour of a [regex] pattern' {
        $tempFile = [IO.Path]::GetTempFileName()
        try
        {
            [IO.File]::WriteAllText($tempFile, "KEEP`nkeep`n", $script:Utf8NoBom)
            Edit-Content -Path $tempFile -Pattern '^keep$' -Remove -Confirm:$false
            [IO.File]::ReadAllText($tempFile) | Should -BeExactly "KEEP`n"
        } finally
        {
            Remove-Item $tempFile -ErrorAction SilentlyContinue
        }
    }

    It 'leaves an emptied file at zero bytes rather than adding a terminator' {
        $tempFile = [IO.Path]::GetTempFileName()
        try
        {
            [IO.File]::WriteAllText($tempFile, "x`r`nx`r`n", $script:Utf8NoBom)
            Edit-Content -Path $tempFile -Pattern '^x$' -Remove -Confirm:$false
            [IO.File]::ReadAllBytes($tempFile).Length | Should -Be 0
        } finally
        {
            Remove-Item $tempFile -ErrorAction SilentlyContinue
        }
    }

    It 'preserves <Name> when removing a line' -TestCases @(
        @{ Name = 'UTF-8 with no BOM'; EncodingName = 'Utf8NoBom'; ExpectedBom = @() }
        @{ Name = 'UTF-8 with a BOM'; EncodingName = 'Utf8Bom'; ExpectedBom = @(0xEF, 0xBB, 0xBF) }
        @{ Name = 'UTF-16 LE with a BOM'; EncodingName = 'Utf16Le'; ExpectedBom = @(0xFF, 0xFE) }
    ) {
        $encoding = switch ($EncodingName)
        {
            'Utf8NoBom'
            { [System.Text.UTF8Encoding]::new($false)
            }
            'Utf8Bom'
            { [System.Text.UTF8Encoding]::new($true)
            }
            'Utf16Le'
            { [System.Text.UnicodeEncoding]::new($false, $true)
            }
        }
        $tempFile = [IO.Path]::GetTempFileName()
        try
        {
            [IO.File]::WriteAllText($tempFile, "a`r`nb`r`nc`r`n", $encoding)
            Edit-Content -Path $tempFile -Pattern '^b$' -Remove -Confirm:$false
            $bytes = [IO.File]::ReadAllBytes($tempFile)
            @($bytes | Select-Object -First $ExpectedBom.Count) | Should -Be $ExpectedBom
            [IO.File]::ReadAllText($tempFile) | Should -BeExactly "a`r`nc`r`n"
        } finally
        {
            Remove-Item $tempFile -ErrorAction SilentlyContinue
        }
    }

    It 'preserves a BOM when replacing text' {
        $tempFile = [IO.Path]::GetTempFileName()
        try
        {
            [IO.File]::WriteAllText($tempFile, 'Hello world', [System.Text.UTF8Encoding]::new($true))
            Edit-Content -Path $tempFile -Pattern 'Hello' -Replacement 'Goodbye' -Confirm:$false
            $bytes = [IO.File]::ReadAllBytes($tempFile)
            @($bytes | Select-Object -First 3) | Should -Be @(0xEF, 0xBB, 0xBF)
            [IO.File]::ReadAllText($tempFile) | Should -BeExactly 'Goodbye world'
        } finally
        {
            Remove-Item $tempFile -ErrorAction SilentlyContinue
        }
    }

    It 'rejects -Replacement together with -Remove' {
        { Edit-Content -Path 'nonexistent' -Pattern 'a' -Replacement 'b' -Remove -Confirm:$false } |
            Should -Throw -ErrorId 'AmbiguousParameterSet,Edit-Content'
    }

    It 'filters piped text line by line without touching any file' {
        $tempFile = [IO.Path]::GetTempFileName()
        try
        {
            [IO.File]::WriteAllText($tempFile, "keep`r`ndrop me`r`nkeep too`r`n", $script:Utf8NoBom)
            $result = Get-Content $tempFile | Edit-Content 'drop' -Remove
            $result | Should -BeExactly @('keep', 'keep too')
            [IO.File]::ReadAllText($tempFile) | Should -BeExactly "keep`r`ndrop me`r`nkeep too`r`n"
        } finally
        {
            Remove-Item $tempFile -ErrorAction SilentlyContinue
        }
    }

    It 'replaces in piped text and emits it downstream' {
        'Hello world' | Edit-Content 'Hello' 'Goodbye' | Should -BeExactly 'Goodbye world'
    }

    It 'keeps blank lines when filtering piped text' {
        $result = @('a', '', 'b') | Edit-Content 'zzz' -Remove
        $result.Count | Should -Be 3
        $result[1] | Should -BeExactly ''
    }

    It 'streams piped text without prompting, whatever ConfirmPreference says' {
        $ConfirmPreference = 'Low'
        @('a', 'b') | Edit-Content '^b$' -Remove | Should -BeExactly 'a'
    }

    It 'passes piped text through under -WhatIf, since nothing is written' {
        @('a', 'b') | Edit-Content '^b$' -Remove -WhatIf | Should -BeExactly 'a'
    }

    It 'streams lazily, so Select-Object -First can short-circuit' {
        $result = @('a', 'b', 'c') | Edit-Content 'zzz' -Remove | Select-Object -First 2
        $result | Should -BeExactly @('a', 'b')
    }

    It 'is case sensitive when filtering piped text' {
        @('KEEP', 'keep') | Edit-Content '^keep$' -Remove | Should -BeExactly 'KEEP'
    }

    It 'reports one clean error for a path-like string that is not a path' {
        $err = $null
        Edit-Content -Path 'C:bogus:not:a:path' -Pattern 'a' -Remove -Confirm:$false -ErrorVariable err -ErrorAction SilentlyContinue
        @($err).Count | Should -Be 1
        "$err" | Should -Match 'Not a usable path|File not found'
    }

    It 'reports one clean error per missing file rather than throwing' {
        $err = $null
        Edit-Content -Path 'no-such-file-here.txt' -Pattern 'a' -Remove -Confirm:$false -ErrorVariable err -ErrorAction SilentlyContinue
        @($err).Count | Should -Be 1
        "$err" | Should -Match 'File not found'
    }
}
