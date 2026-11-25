BeforeAll {
    Import-Module $PSScriptRoot/../*.psd1 -Force

    $script:Widgets = [pscustomobject]@{
        'Serial'      = 'AAA111'
        'Description' = 'ALPHA WIDGET BLUE MODEL1'
        'Reference'   = '100200300400500'
        'Region'      = 'US'
    },
    [pscustomobject]@{
        'Serial'      = 'ZZZ999'
        'Description' = 'ALPHA WIDGET GREEN MODEL1'
        'Reference'   = '100200300400501'
        'Region'      = 'CA'
    }

    $script:Nested = [pscustomobject]@{
        Id        = 1
        Component = [pscustomobject]@{ Code = '100.200.300'; Variant = 'BLUE' }
    },
    [pscustomobject]@{
        Id        = 2
        Component = [pscustomobject]@{ Code = '100.200.301'; Variant = 'GREEN' }
    }
}

$SearchFlatCases = @(
    @{ Name = 'a value in any property'; SearchArgs = @{ Match = $true; Value = 'BLUE' }; Expected = 1 }
    @{ Name = 'a wildcard across properties'; SearchArgs = @{ Like = $true; Value = '*WIDGET*' }; Expected = 2 }
    @{ Name = 'an exact value'; SearchArgs = @{ EQ = $true; Value = 'US' }; Expected = 1 }
    @{ Name = 'nothing for the wrong case'; SearchArgs = @{ CMatch = $true; Value = 'blue' }; Expected = 0 }
    @{ Name = 'the right case'; SearchArgs = @{ CMatch = $true; Value = 'BLUE' }; Expected = 1 }
    @{ Name = 'a partial match in every object'; SearchArgs = @{ Match = $true; Value = '3004' }; Expected = 2 }
    @{ Name       = 'nothing when a property name is not searched'
        SearchArgs = @{ Match = $true; Value = 'Serial' }; Expected = 0
    }
    @{ Name       = 'objects where no property matches, for -NotMatch'
        SearchArgs = @{ NotMatch = $true; Value = 'BLUE' }; Expected = 1
    }
    @{ Name       = 'nothing for -NotMatch when every object has a match'
        SearchArgs = @{ NotMatch = $true; Value = 'WIDGET' }; Expected = 0
    }
    @{ Name       = 'objects where no property equals the value, for -NE'
        SearchArgs = @{ NE = $true; Value = 'US' }; Expected = 1
    }
    @{ Name       = 'nothing for -NotLike when every object has a match'
        SearchArgs = @{ NotLike = $true; Value = '*WIDGET*' }; Expected = 0
    }
)

$SearchNestedCases = @(
    @{ Name = 'a nested value at depth 1'; SearchArgs = @{ Match = $true; Value = 'BLUE'; Depth = 1 }; Expected = 1 }
    @{ Name       = 'a nested value shared by both'
        SearchArgs = @{ Match = $true; Value = '100\.200'; Depth = 1 }; Expected = 2
    }
    @{ Name       = 'a nested property name with -IncludeName'
        SearchArgs = @{ Match = $true; Value = 'Variant'; Depth = 1; IncludeName = $true }; Expected = 2
    }
    @{ Name       = 'an inverted nested match'
        SearchArgs = @{ NotMatch = $true; Value = 'BLUE'; Depth = 1 }; Expected = 1
    }
)

Describe 'Search-Object' {
    It 'finds <Name>' -TestCases $SearchFlatCases {
        @($script:Widgets | Search-Object @SearchArgs).Count | Should -Be $Expected
    }

    It 'finds <Name>' -TestCases $SearchNestedCases {
        @($script:Nested | Search-Object @SearchArgs).Count | Should -Be $Expected
    }

    It 'searches property names when -IncludeName is supplied' {
        @($script:Widgets | Search-Object -Match 'Serial' -IncludeName).Count | Should -Be 2
    }

    It 'returns the whole object, not the matching property' {
        $result = $script:Widgets | Search-Object -Match 'BLUE'
        $result.Region | Should -BeExactly 'US'
        $result.Reference | Should -BeExactly '100200300400500'
    }

    It 'forwards a positional script block to Where-Object' {
        $result = $script:Widgets | Search-Object { $_.Region -eq 'CA' }
        @($result).Count | Should -Be 1
        $result.Region | Should -BeExactly 'CA'
    }

    It 'forwards an explicit -FilterScript to Where-Object' {
        @($script:Widgets | Search-Object -FilterScript { $_.Region -eq 'US' }).Count | Should -Be 1
    }

    It 'works through the <AliasName> alias' -TestCases @(
        @{ AliasName = 'so' }
        @{ AliasName = 'wbo' }
        @{ AliasName = 'Where-BetterObject' }
    ) {
        @($script:Widgets | & $AliasName -Match 'BLUE').Count | Should -Be 1
    }

    It 'mirrors the <Operator> operator from Where-Object' -TestCases @(
        @{ Operator = 'Match' }
        @{ Operator = 'CMatch' }
        @{ Operator = 'NotIn' }
        @{ Operator = 'Is' }
        @{ Operator = 'CNotContains' }
    ) {
        (Get-Command Search-Object).Parameters.Keys | Should -Contain $Operator
    }

    It 'mirrors every operator Where-Object declares' {
        $skip = @('InputObject', 'Property', 'Value', 'FilterScript') +
        [System.Management.Automation.Cmdlet]::CommonParameters +
        [System.Management.Automation.Cmdlet]::OptionalCommonParameters
        $expected = (Get-Command Where-Object).Parameters.Keys | Where-Object { $_ -notin $skip }
        $actual = (Get-Command Search-Object).Parameters.Keys
        foreach ($operator in $expected)
        {
            $actual | Should -Contain $operator
        }
    }

    It 'terminates on a self-referencing object instead of recursing forever' {
        $first = [pscustomobject]@{ Name = 'first'; Peer = $null }
        $second = [pscustomobject]@{ Name = 'second'; Peer = $first }
        $first.Peer = $second
        @($first | Search-Object -Match 'nothing-matches-this' -Depth 10).Count | Should -Be 0
    }

    It 'finds a deeply nested value once depth allows it' {
        $first = [pscustomobject]@{ Name = 'first'; Peer = $null }
        $second = [pscustomobject]@{ Name = 'second'; Peer = $first }
        $first.Peer = $second
        @($first | Search-Object -Match 'second' -Depth 1).Count | Should -Be 1
    }

    It 'emits nothing when no property matches' {
        @($script:Widgets | Search-Object -Match 'no-such-value').Count | Should -Be 0
    }

    It 'handles an object with no properties' {
        @([pscustomobject]@{} | Search-Object -Match 'anything').Count | Should -Be 0
    }
}
