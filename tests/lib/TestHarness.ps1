#Requires -Version 5.1
<#
.SYNOPSIS
    自检公共件：Test-Assert 断言与 New-AdbStub 假 Invoke-Adb 桩。
.DESCRIPTION
    由 tests/SelfTest.ps1 dot-source；断言计数放 $LabTestState（dot-source 后落在入口脚本作用域，
    Test-Assert 与各用例文件都从作用域链上读写同一个哈希表）。
#>

Set-StrictMode -Version 2.0

$LabTestState = @{ Passed = 0; Failed = 0 }

function Test-Assert {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        # Actual 允许 $null（断言"返回空"的用例），比较时统一转成字符串。
        [Parameter(Mandatory = $true)][AllowNull()]$Actual,
        [Parameter(Mandatory = $true)][AllowNull()]$Expected
    )
    if ("$Actual" -eq "$Expected") {
        $LabTestState.Passed = [int]$LabTestState.Passed + 1
        Write-Host ('  PASS  ' + $Name + ' = ' + $Actual) -ForegroundColor Green
    } else {
        $LabTestState.Failed = [int]$LabTestState.Failed + 1
        Write-Host ('  FAIL  ' + $Name + '：期望 ' + $Expected + '，实际 ' + $Actual) -ForegroundColor Red
    }
}

function New-AdbStub {
    <#
        假 Invoke-Adb：按子串匹配 adb 参数（'shell ' 之后的部分），命中就吐预置行。
        匹配前把 cmd 里的单引号剥掉——device.ps1 传参走 ConvertTo-RemoteArg，
        包名会带引号（'com.pkg.installed'），键里写不带引号的裸命令更省事。
        用 [regex]::Escape + -match 而不是 -like：键里有 [ ] 时 -like 会把它当字符类。
        SuppressMessage：$Responses 由返回的脚本块经 GetNewClosure 闭包捕获，分析器看不到；
        $AdbPath/$Serial 桩本身用不上，但参数名要和 Invoke-Adb 的调用形状对齐。
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Responses 被内层脚本块闭包捕获；AdbPath/Serial/TimeoutSec 保持与 Invoke-Adb 调用形状一致')]
    param([Parameter(Mandatory = $true)][hashtable]$Responses)
    return {
        param($AdbPath, $Serial, $Arguments, $TimeoutSec)
        $cmd = (($Arguments -join ' ') -replace "'", '')
        foreach ($key in $Responses.Keys) {
            if ($cmd -match [regex]::Escape("$key")) { return @($Responses[$key]) }
        }
        return @()
    }.GetNewClosure()
}
