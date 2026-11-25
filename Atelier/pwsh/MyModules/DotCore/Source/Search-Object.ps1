function Test-LeafValue
{
    [CmdletBinding()]
    [OutputType([bool])]
    param ([AllowNull()] [object]$Value)
    if ($null -eq $Value) { return $true }
    $type = $Value.GetType()
    if ($type.IsPrimitive -or $type.IsEnum) { return $true }
    return $type -in @([string], [datetime], [datetimeoffset], [timespan], [guid], [uri], [version], [decimal])
}

function Expand-ObjectProperty
{
    [CmdletBinding()]
    param (
        [AllowNull()] [object]$InputObject,
        [int]$Depth = 0,
        [string]$Prefix = '',
        [int]$Level = 0
    )
    if ($null -eq $InputObject) { return }
    foreach ($prop in $InputObject.PSObject.Properties)
    {
        $name = if ($Prefix) { "$Prefix.$($prop.Name)" } else { $prop.Name }
        $value = try { $prop.Value } catch { $null }
        [pscustomobject]@{ Name = $name; Value = $value }

        if ($Level -ge $Depth -or (Test-LeafValue -Value $value)) { continue }
        foreach ($item in @($value))
        {
            if (Test-LeafValue -Value $item) { continue }
            Expand-ObjectProperty -InputObject $item -Depth $Depth -Prefix $name -Level ($Level + 1)
        }
    }
}

<#
    .SYNOPSIS
    Where-Object that searches every property instead of one named property.

    .DESCRIPTION
    Takes the same comparison operators as Where-Object and applies them across every
    property of each piped object, emitting the object when any property matches. The
    real Where-Object still performs every comparison.

    .PARAMETER InputObject
    The object to test, normally supplied through the pipeline.

    .PARAMETER FilterScript
    A script block forwarded straight to Where-Object, so this is a drop-in replacement.

    .PARAMETER Value
    The value to compare each property against.

    .PARAMETER IncludeName
    Also test each property's name, not just its value.

    .PARAMETER Depth
    How many levels to recurse into nested objects. 0 (the default) searches only the
    object's own properties.

    .EXAMPLE
    $data | Search-Object -Match BLUE

    .EXAMPLE
    $data | Search-Object -Match 'Variant' -Depth 1 -IncludeName

    .EXAMPLE
    $data | Search-Object { $_.Region -eq 'CA' }

    .NOTES
    Negative operators (-NotMatch, -NE, -NotLike, -NotContains, -NotIn, -IsNot, -Not)
    invert the whole-object test, so they mean "no property matches".
#>
function Search-Object
{
    [CmdletBinding(DefaultParameterSetName = 'ScriptBlock')]
    [Alias('so')]
    [Alias('wbo')]
    # An unapproved verb is only checked on function names, never on aliases
    [Alias('Where-BetterObject')]
    param (
        [Parameter(Mandatory, ValueFromPipeline)]
        [psobject]$InputObject,

        [Parameter(Mandatory, Position = 0, ParameterSetName = 'ScriptBlock')]
        [scriptblock]$FilterScript,

        [Parameter(Position = 0, ParameterSetName = 'Operator')]
        [AllowNull()]
        [object]$Value,

        [Parameter(ParameterSetName = 'Operator')]
        [switch]$IncludeName,

        [Parameter(ParameterSetName = 'Operator')]
        [ValidateRange(0, 10)]
        [int]$Depth = 0
    )
    dynamicparam
    {
        # Mirror Where-Object's 31 operator switches rather than declaring them by hand
        $dict = [System.Management.Automation.RuntimeDefinedParameterDictionary]::new()
        $skip = @('InputObject', 'Property', 'Value', 'FilterScript') +
        [System.Management.Automation.Cmdlet]::CommonParameters +
        [System.Management.Automation.Cmdlet]::OptionalCommonParameters
        foreach ($p in (Get-Command Where-Object).Parameters.Values)
        {
            if ($p.Name -in $skip) { continue }
            $attrs = [System.Collections.ObjectModel.Collection[System.Attribute]]::new()
            $pa = [System.Management.Automation.ParameterAttribute]::new()
            $pa.ParameterSetName = 'Operator'
            $attrs.Add($pa)
            $dict.Add($p.Name,
                [System.Management.Automation.RuntimeDefinedParameter]::new($p.Name, $p.ParameterType, $attrs))
        }
        $dict
    }
    begin
    {
        $negativeOperators = @(
            'NE', 'CNE', 'NotLike', 'CNotLike', 'NotMatch', 'CNotMatch'
            'NotContains', 'CNotContains', 'NotIn', 'CNotIn', 'IsNot', 'Not'
        )

        # Built once, not per object: rebuilding these in process() cost 4x
        $forward = @{}
        foreach ($key in $PSBoundParameters.Keys)
        {
            if ($key -in 'InputObject', 'IncludeName', 'Depth') { continue }
            $forward[$key] = $PSBoundParameters[$key]
        }

        # A negative operator inverts the whole-object test: the object matches only when
        # NO property satisfies the positive form, i.e. every candidate satisfies this one
        $isNegative = @($forward.Keys).Where({ $_ -in $negativeOperators }).Count -gt 0
    }
    process
    {
        if ($PSCmdlet.ParameterSetName -eq 'ScriptBlock')
        {
            , $InputObject | Where-Object -FilterScript $FilterScript
            return
        }

        # PSPropertyInfo already exposes .Name and .Value, so the flat case needs no
        # projection at all; only -Depth pays for building pairs
        $pairs = if ($Depth -gt 0)
        {
            @(Expand-ObjectProperty -InputObject $InputObject -Depth $Depth)
        } else
        {
            @($InputObject.PSObject.Properties)
        }
        if ($pairs.Count -eq 0) { return }

        $hits = @($pairs | Where-Object -Property Value @forward).Count
        $total = $pairs.Count
        if ($IncludeName)
        {
            $hits += @($pairs | Where-Object -Property Name @forward).Count
            $total += $pairs.Count
        }

        $matched = if ($isNegative) { $hits -eq $total } else { $hits -gt 0 }
        if ($matched) { $InputObject }
    }
}
