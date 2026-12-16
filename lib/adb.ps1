#Requires -Version 5.1
<#
.SYNOPSIS
    adb 层：定位 adb、挑在线设备、执行命令、错误行识别、远端参数转义。
.NOTES
    兼容 PowerShell 5.1 与 7.x。不依赖任何第三方模块。
#>

Set-StrictMode -Version 2.0

function Resolve-AdbPath {
    <# 定位 adb：配置 > PATH > ANDROID_HOME/ANDROID_SDK_ROOT > 常见安装位置。 #>
    param([Parameter(Mandatory = $true)]$Config)

    $candidates = New-Object System.Collections.ArrayList
    if (-not [string]::IsNullOrWhiteSpace($Config.Settings.AdbPath)) {
        [void]$candidates.Add($Config.Settings.AdbPath)
    }
    $cmd = Get-Command 'adb' -ErrorAction SilentlyContinue
    if ($cmd) { [void]$candidates.Add($cmd.Source) }
    foreach ($envName in @('ANDROID_HOME', 'ANDROID_SDK_ROOT')) {
        $base = [Environment]::GetEnvironmentVariable($envName)
        if (-not [string]::IsNullOrWhiteSpace($base)) { [void]$candidates.Add((Join-Path (Join-Path $base 'platform-tools') 'adb.exe')) }
    }
    [void]$candidates.Add("$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe")
    [void]$candidates.Add('C:\Android\platform-tools\adb.exe')

    foreach ($path in $candidates) {
        if ([string]::IsNullOrWhiteSpace($path)) { continue }
        if (Test-Path -LiteralPath $path) { return $path }
        if ($path -eq 'adb') { return 'adb' }
    }
    throw '未找到 adb.exe。请在 config/local.psd1 里设置 AdbPath，或把 platform-tools 加入 PATH。'
}

function Resolve-DeviceSerial {
    <# 取设备序列号：配置显式指定 > 唯一在线设备 > 报错。 #>
    param(
        [Parameter(Mandatory = $true)]$Config,
        [Parameter(Mandatory = $true)][string]$AdbPath
    )

    if (-not [string]::IsNullOrWhiteSpace($Config.Settings.DeviceSerial)) { return $Config.Settings.DeviceSerial }

    $raw = @(& $AdbPath devices | Select-Object -Skip 1 | Where-Object { -not [string]::IsNullOrWhiteSpace("$_") })
    $devices = @($raw | Where-Object { $_ -match '\sdevice$' } | ForEach-Object { ($_ -split '\s+')[0] })
    if ($devices.Count -eq 1) { return $devices[0] }
    if ($devices.Count -eq 0) {
        # 只剩 offline / unauthorized 的条目时，「没有在线设备」会误导人以为没插线。
        $offline = @($raw | Where-Object { $_ -match '\soffline' } | ForEach-Object { ($_ -split '\s+')[0] })
        $unauthorized = @($raw | Where-Object { $_ -match '\sunauthorized' } | ForEach-Object { ($_ -split '\s+')[0] })
        $hint = ''
        if ($offline.Count -gt 0) { $hint += ("已连接的 " + ($offline -join ', ') + ' 处于 offline（无线调试常见：重连后旧连接没释放）。先 `adb reconnect offline`，不行就 `adb disconnect` 再 `adb connect <IP:端口>`。') }
        if ($unauthorized.Count -gt 0) { $hint += ("设备 " + ($unauthorized -join ', ') + ' 未授权，手机上点「允许 USB 调试」。') }
        if ([string]::IsNullOrWhiteSpace($hint)) { throw '没有在线设备。确认 USB 调试或无线调试已连接。' }
        throw $hint
    }
    throw ("有多台设备在线（" + ($devices -join ', ') + '），请在 config/local.psd1 里指定 DeviceSerial。')
}

function Invoke-Adb {
    <# 执行 adb -s <serial> <Args>，返回标准输出行数组。 #>
    param(
        [Parameter(Mandatory = $true)][string]$AdbPath,
        [Parameter(Mandatory = $true)][string]$Serial,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )
    $out = & $AdbPath -s $Serial @Arguments 2>&1
    return @($out | ForEach-Object { "$_" })
}

function Test-AdbError {
    <# 从 adb 的混合输出里认出真正的错误行——过滤掉 toybox 常见的 WARNING 噪声。 #>
    param([AllowEmptyCollection()][string[]]$Lines)
    $hit = @($Lines | Where-Object {
            "$_" -match '^\s*adb:\s*error' -or
            "$_" -match '^\s*error:' -or
            "$_" -match 'no devices/emulators found' -or
            "$_" -match 'device (offline|unauthorized)'
        })
    return ($hit | Select-Object -First 1)
}

function ConvertTo-RemoteArg {
    <#
        把任意字符串变成 adb shell 里安全的单参数：外层单引号，内部的单引号按 '\'' 转义。
        不做这一步时，带空格或 & ; $ 的值会被手机上的 sh 拆开、甚至当成第二条命令执行。
    #>
    param([AllowEmptyString()][string]$Value)
    $text = "$Value"
    return "'" + ($text -replace "'", "'\''") + "'"
}
