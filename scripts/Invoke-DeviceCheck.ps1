#Requires -Version 5.1
<#
.SYNOPSIS
    手机侧体检：停用状态、进程存活、待机分组、Doze 白名单、系统开关。
.DESCRIPTION
    只读查询，不做任何写入。写入操作（停用、改待机分组）请手工在明迹（原揪咪）或系统设置里做，
    再用这个脚本回读确认 —— ColorOS 上很多写入会静默失败，不回读等于没做。

.PARAMETER Package
    要逐个查状态的包名，可多个。

.PARAMETER ProcessPattern
    要确认是否还活着的进程名片段，可多个。停用包之后必须查这一项。

.PARAMETER SettingKey
    形如 system:show_network_speed 的设置项，可多个。

.PARAMETER WithAppOps
    额外输出 `appops get` 快照（每个包一张 op/模式表）。默认不输出，避免报告过长。

.PARAMETER Out
    报告输出路径。缺省为工作目录下的「设备体检-<时间>.md」。

.EXAMPLE
    .\scripts\Invoke-DeviceCheck.ps1 `
        -Package com.heytap.accessory,com.oplus.dmp,com.tencent.mm `
        -ProcessPattern com.heytap.accessory,com.oplus.dmp,tencent.mm
#>
[CmdletBinding()]
param(
    [string[]]$Package = @(),
    [string[]]$ProcessPattern = @(),
    [string[]]$SettingKey = @('system:show_network_speed', 'global:wifi_scan_always_enabled'),
    [switch]$WithAppOps,
    [string]$Out
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path (Join-Path $root 'lib') 'bootstrap.ps1')

$config = Get-LabConfig
$adb = Resolve-AdbPath -Config $config
$serial = Resolve-DeviceSerial -Config $config -AdbPath $adb

if (-not $Out) {
    $work = Get-WorkDirectory -Config $config
    $Out = Join-Path $work ('设备体检-' + (Get-Date -Format 'yyyyMMdd-HHmm') + '.md')
}

# 命令行里 "a,b,c" 会被当成一个参数，这里统一摊平。
$packageList = @(Expand-ListArg -Value $Package)
$patternList = @(Expand-ListArg -Value $ProcessPattern)
$settingList = @(Expand-ListArg -Value $SettingKey)

$text = New-DeviceReport -AdbPath $adb -Serial $serial -TimeoutSec (Get-AdbTimeoutSeconds -Config $config) `
    -Packages $packageList -ProcessPatterns $patternList -SettingKeys $settingList `
    -WithAppOps:$WithAppOps -OutFile $Out
Write-Host $text