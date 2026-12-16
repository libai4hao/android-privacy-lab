#Requires -Version 5.1
<#
.SYNOPSIS
    格式化：Markdown 表格、数字 / 速率 / 字节（跨 5.1/7 一致的舍入）、中位数、提示输出。
.NOTES
    兼容 PowerShell 5.1 与 7.x。不依赖任何第三方模块。
#>

Set-StrictMode -Version 2.0

function Get-Median {
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][double[]]$Values)
    if ($Values.Count -eq 0) { return 0 }
    $sorted = $Values | Sort-Object
    $mid = [int][Math]::Floor($sorted.Count / 2)
    if ($sorted.Count % 2 -eq 1) { return [double]$sorted[$mid] }
    return ([double]$sorted[$mid - 1] + [double]$sorted[$mid]) / 2.0
}

function New-MarkdownTable {
    <# 由对象数组渲染 Markdown 表格；$Columns 为「表头=属性名」的有序哈希。 #>
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()]$Rows,
        [Parameter(Mandatory = $true)][System.Collections.Specialized.OrderedDictionary]$Columns
    )
    $sb = New-Object System.Text.StringBuilder
    $headers = @($Columns.Keys)
    [void]$sb.AppendLine('| ' + ($headers -join ' | ') + ' |')
    [void]$sb.AppendLine('| ' + (($headers | ForEach-Object { '---' }) -join ' | ') + ' |')

    foreach ($row in $Rows) {
        $cells = @()
        foreach ($key in $headers) {
            $prop = $Columns[$key]
            $value = $row.$prop
            if ($null -eq $value) { $value = '' }
            $cells += ("$value" -replace '\|', '\|')
        }
        [void]$sb.AppendLine('| ' + ($cells -join ' | ') + ' |')
    }
    return $sb.ToString().TrimEnd()
}

function Format-Fixed {
    <#
        固定小数位 + 四舍五入（AwayFromZero）+ InvariantCulture。
        .NET Framework 与 .NET Core 的 {0:N1} 中点舍入规则不同（4.25 在 5.1 是 4.3、在 7 是 4.2），
        不显式指定的话同一份数据在 PowerShell 5.1 与 7 下报告会差最后一位，golden 与逐字节对比就跨不了版本。
    #>
    param(
        [Parameter(Mandatory = $true)][double]$Value,
        [Parameter(Mandatory = $true)][int]$Digits
    )
    $rounded = [Math]::Round($Value, $Digits, [MidpointRounding]::AwayFromZero)
    return $rounded.ToString('N' + $Digits, [System.Globalization.CultureInfo]::InvariantCulture)
}

function Format-Number {
    param($Value)
    if ($null -eq $Value) { return '0' }
    return ('{0:N0}' -f [double]$Value)
}

function Format-Rate {
    param($Value)
    return ('{0:N1}' -f [double]$Value)
}

function Format-Bytes {
    <# 字节数 → 人能读的 B / KB / MB / GB（1 KB = 1024 B，和 adb/netstat 的口径一致）。
       档位切换按舍入后的值算（1MB 档从 1023.5 KB 起），避免 1048575 B 显示成 1,024.0 KB；
       MB→GB 不做同样的提前切换：1,024.00 MB 和 1.00 GB 是同一个数，后者反而看不出大小变化。
       负数不该出现（字节数无负值），出现时按 B 原样吐出来，别让 -512 被错当成 512。 #>
    param($Value)
    $v = [double]$Value
    if ($v -lt 0) { return ((Format-Fixed -Value $v -Digits 0) + ' B') }
    if ($v -ge 1GB) { return ((Format-Fixed -Value ($v / 1GB) -Digits 2) + ' GB') }
    if ($v -ge 1KB * 1023.5) { return ((Format-Fixed -Value ($v / 1MB) -Digits 2) + ' MB') }
    if ($v -ge 1KB) { return ((Format-Fixed -Value ($v / 1KB) -Digits 1) + ' KB') }
    return ((Format-Fixed -Value $v -Digits 0) + ' B')
}

function Write-LabNote {
    param([string]$Message)
    Write-Host ("[privacy-lab] " + $Message)
}
