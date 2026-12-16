#Requires -Version 5.1
<#
.SYNOPSIS
    配置映射：家族归属、op 分类、state / result 口径与图例。
.NOTES
    兼容 PowerShell 5.1 与 7.x。不依赖任何第三方模块。
#>

Set-StrictMode -Version 2.0

function Find-SubstringMatch {
    <# 返回第一个与 $Value 命中的规则（规则的 Match 为通配符片段数组，逐段做 -like）。 #>
    param(
        [string]$Value,
        [Parameter(Mandatory = $true)]$Rules
    )
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    foreach ($rule in $Rules) {
        foreach ($pattern in $rule.Match) {
            if ($Value -like $pattern) { return $rule }
        }
    }
    return $null
}

function ConvertTo-Family {
    <# 包名/进程名 → 家族名。 #>
    param(
        [string]$Name,
        [Parameter(Mandatory = $true)]$Config
    )
    if ([string]::IsNullOrWhiteSpace($Name)) { return $Config.Settings.DefaultFamily }
    $hit = Find-SubstringMatch -Value $Name -Rules $Config.Categories.Families
    if ($hit) { return $hit.Name }
    return $Config.Settings.DefaultFamily
}

function Resolve-OpCategory {
    <# op 名（android:fine_location）→ 分类对象（Name / Sensitive）。命中不到返回「其他」。 #>
    param(
        [string]$Op,
        [Parameter(Mandatory = $true)]$Config
    )
    $needle = "$Op"
    foreach ($cat in $Config.Categories.OpCategories) {
        foreach ($fragment in $cat.Match) {
            if ($needle.IndexOf($fragment, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                return [pscustomobject]@{ Name = $cat.Name; Sensitive = [bool]$cat.Sensitive }
            }
        }
    }
    return [pscustomobject]@{ Name = '其他'; Sensitive = $false }
}

function Resolve-StateName {
    <# state 字段 → 中文口径。 #>
    param([string]$State, [Parameter(Mandatory = $true)]$Config)
    if ([string]::IsNullOrWhiteSpace($State)) { return '未知' }
    if ($Config.Categories.StateNames.ContainsKey($State)) { return $Config.Categories.StateNames[$State] }
    return $State
}

function Resolve-ResultGroup {
    <# result 码 → 'Allowed' / 'Refused'。分组表在 categories.psd1 的 ResultGroups，未登记的码按 Refused 处理。 #>
    param([string]$Result, [Parameter(Mandatory = $true)]$Config)
    $code = "$Result".Trim()
    foreach ($group in @('Allowed', 'Refused')) {
        $codes = $Config.Categories.ResultGroups[$group]
        if ($null -ne $codes -and ($codes -contains $code)) { return $group }
    }
    return 'Refused'
}

function Format-ResultLegend {
    <# 用 ResultNames / ResultGroups 生成「被拒/受限包含哪几码」的说明句。 #>
    param([Parameter(Mandatory = $true)]$Config)
    $names = $Config.Categories.ResultNames
    $refused = @($Config.Categories.ResultGroups.Refused | ForEach-Object { if ($names.ContainsKey($_)) { $_ + '（' + $names[$_] + '）' } else { $_ } })
    $allowed = @($Config.Categories.ResultGroups.Allowed | ForEach-Object { if ($names.ContainsKey($_)) { $_ + '（' + $names[$_] + '）' } else { $_ } })
    return '「被拒/受限」= ' + ($refused -join '、') + '；' + ($allowed -join '、') + ' 计入允许。被拒计数说明应用在反复尝试，但没拿到数据。'
}
