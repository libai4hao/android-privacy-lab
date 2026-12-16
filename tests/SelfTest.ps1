#Requires -Version 5.1
<#
.SYNOPSIS
    离线自检总入口：加载公共夹具后，按文件名顺序跑 tests/cases/*.ps1 的断言。
.DESCRIPTION
    不需要手机、不需要网络。改了解析逻辑之后先跑这个，再上真机。
    公共件（Test-Assert / New-AdbStub）在 tests/lib/TestHarness.ps1，用例按主题拆在 tests/cases/。
.EXAMPLE
    .\tests\SelfTest.ps1
.EXAMPLE
    .\tests\SelfTest.ps1 -Filter 04
#>
[CmdletBinding()]
param(
    # 只跑文件名包含该字样（或序号）的用例组，调试用；留空 = 全部。
    [string]$Filter = ''
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
# 统一由 lib\bootstrap.ps1 加载全部模块（config/adb/timewin/maps/format/export/stats/report/abtest/device）。
. (Join-Path (Join-Path $root 'lib') 'bootstrap.ps1')
. (Join-Path (Join-Path $PSScriptRoot 'lib') 'TestHarness.ps1')

# 公共夹具：一次加载，各用例组只读。
$config = Get-LabConfig
$sample = Join-Path (Join-Path $root 'samples') 'mini-export'
$export = Read-ExportPackage -Path $sample -Config $config
if ($export.Calls.Count -eq 0) { throw ('公共夹具为空：' + $sample) }

$caseFiles = @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'cases') -Filter '*.ps1' |
    Sort-Object -Property Name |
    Where-Object { $Filter -eq '' -or $_.Name -like ('*' + $Filter + '*') })
if ($caseFiles.Count -eq 0) { throw ('没有匹配的用例文件：' + $Filter) }

foreach ($caseFile in $caseFiles) {
    Write-Host ''
    Write-Host ('══ ' + $caseFile.BaseName + ' ' + ('─' * 20)) -ForegroundColor Cyan
    . $caseFile.FullName
}

Write-Host ''
$passed = [int]$LabTestState.Passed
$failed = [int]$LabTestState.Failed
$total = $passed + $failed
if ($failed -eq 0) {
    Write-Host ("全部通过：" + $passed + " / " + $total) -ForegroundColor Green
    exit 0
} else {
    Write-Host ("失败：" + $failed + " / " + $total) -ForegroundColor Red
    exit 1
}