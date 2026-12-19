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

function Get-AdbTimeoutSeconds {
    <# 从配置读 adb 超时秒数（Command=AdbTimeoutSec 默认 30；Pull=AdbPullTimeoutSec 默认 300）；非法/缺失值回退默认。 #>
    param(
        $Config,
        [ValidateSet('Command', 'Pull')][string]$Kind = 'Command'
    )
    $key = if ($Kind -eq 'Pull') { 'AdbPullTimeoutSec' } else { 'AdbTimeoutSec' }
    $fallback = if ($Kind -eq 'Pull') { 300 } else { 30 }
    if ($null -eq $Config -or $null -eq $Config.Settings) { return $fallback }
    $settings = $Config.Settings
    $present = $false
    $raw = $null
    if ($settings -is [System.Collections.IDictionary]) {
        if ($settings.Contains($key)) { $present = $true; $raw = $settings[$key] }
    } else {
        $prop = $settings.PSObject.Properties[$key]
        if ($null -ne $prop) { $present = $true; $raw = $prop.Value }
    }
    if (-not $present) { return $fallback }
    $value = 0
    if ([int]::TryParse("$raw", [ref]$value) -and $value -gt 0) { return $value }
    return $fallback
}

function Resolve-DeviceSerial {
    <# 取设备序列号：配置显式指定 > 唯一在线设备 > 报错。 #>
    param(
        [Parameter(Mandatory = $true)]$Config,
        [Parameter(Mandatory = $true)][string]$AdbPath
    )

    if (-not [string]::IsNullOrWhiteSpace($Config.Settings.DeviceSerial)) { return $Config.Settings.DeviceSerial }

    # 走带超时的子进程执行：adb 卡住（设备掉线、daemon 异常）时不会把整条脚本拖死。
    $timeoutSec = Get-AdbTimeoutSeconds -Config $Config
    $devicesResult = Invoke-ProcessCapture -FilePath $AdbPath -ArgumentList @('devices') -TimeoutSec $timeoutSec -Label 'adb devices'
    if ($devicesResult.ExitCode -ne 0) {
        $detail = ($devicesResult.Lines -join ' | ').Trim()
        throw ('adb devices 失败（退出码 ' + $devicesResult.ExitCode + '）' + $(if ($detail) { '：' + $detail } else { '' }))
    }
    $raw = @($devicesResult.Lines | Select-Object -Skip 1 | Where-Object { -not [string]::IsNullOrWhiteSpace("$_") })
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

function ConvertTo-ProcessArgument {
    <# 按 Windows 命令行规则给单个参数加引号：含空白/双引号时包双引号，内部反斜杠与双引号按规则转义。 #>
    param([AllowEmptyString()][string]$Value)
    $text = "$Value"
    if ($text.Length -eq 0) { return '""' }
    if ($text -notmatch '[\s"]') { return $text }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $backslashes = 0
    foreach ($ch in $text.ToCharArray()) {
        if ($ch -eq '\') { $backslashes++; continue }
        if ($ch -eq '"') {
            if ($backslashes -gt 0) { [void]$sb.Append([char]'\', [int](2 * $backslashes + 1)) } else { [void]$sb.Append('\') }
            [void]$sb.Append('"')
            $backslashes = 0
            continue
        }
        if ($backslashes -gt 0) {
            [void]$sb.Append([char]'\', [int]$backslashes)
            $backslashes = 0
        }
        [void]$sb.Append($ch)
    }
    if ($backslashes -gt 0) { [void]$sb.Append([char]'\', [int](2 * $backslashes)) }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Invoke-ProcessCapture {
    <#
        带超时的同步子进程执行，返回 { ExitCode; Lines; StdOut; StdErr }；超时直接 throw。
        为什么不用 & 直接调 + 管道捕获：
          · 管道捕获在 adb 首次拉起 daemon 时会挂死——server 继承了 stdout/stderr 管道句柄，
            读取端等不到 EOF（实测离线自检挂起 >7 分钟）。
          · 这里把 stdout/stderr 重定向到临时文件，只等客户端进程退出；daemon 即使继承了文件句柄
            也堵不住我们，读出来的内容照常返回。
    #>
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [AllowEmptyCollection()][string[]]$ArgumentList = @(),
        [int]$TimeoutSec = 30,
        [string]$Label = '子进程'
    )
    if ($TimeoutSec -lt 1) { $TimeoutSec = 1 }
    $argString = (@($ArgumentList | ForEach-Object { ConvertTo-ProcessArgument ([string]$_) }) -join ' ')
    $token = [guid]::NewGuid().ToString('N')
    $outFile = Join-Path ([System.IO.Path]::GetTempPath()) ("lab-proc-$token.out")
    $errFile = Join-Path ([System.IO.Path]::GetTempPath()) ("lab-proc-$token.err")
    $proc = $null
    try {
        $proc = Start-Process -FilePath $FilePath -ArgumentList $argString -NoNewWindow -PassThru `
            -RedirectStandardOutput $outFile -RedirectStandardError $errFile
        # PS 5.1 的怪癖：Start-Process -PassThru 返回的对象在退出后 ExitCode 是 $null，
        # 先碰一次 Handle 把进程句柄缓存住，之后 ExitCode 才读得到（PS 7 无此问题，碰一下也无害）。
        $null = $proc.Handle
        if (-not $proc.WaitForExit($TimeoutSec * 1000)) {
            try { $proc.Kill() } catch { Write-Verbose ('终止超时子进程失败：' + $_.Exception.Message) }
            try { [void]$proc.WaitForExit(2000) } catch { Write-Verbose ('等待超时子进程退出失败：' + $_.Exception.Message) }
            throw ($Label + ' 超时（超过 ' + $TimeoutSec + ' 秒未返回），已终止。')
        }
        $proc.WaitForExit()
        $exitCode = $proc.ExitCode

        $outText = if (Test-Path -LiteralPath $outFile) { [System.IO.File]::ReadAllText($outFile, [System.Text.Encoding]::UTF8) } else { '' }
        $errText = if (Test-Path -LiteralPath $errFile) { [System.IO.File]::ReadAllText($errFile, [System.Text.Encoding]::UTF8) } else { '' }
        $lines = New-Object System.Collections.Generic.List[string]
        # stdout 在前、stderr 在后：getprop/setting 取第一行时优先拿到真实输出，错误行仍留在后面供 Test-AdbError 识别。
        foreach ($block in @($outText, $errText)) {
            foreach ($line in ($block -split "`r?`n")) {
                if ($line -ne '') { $lines.Add($line) }
            }
        }
        return [pscustomobject]@{
            ExitCode = $exitCode
            Lines    = $lines.ToArray()
            StdOut   = $outText
            StdErr   = $errText
        }
    } finally {
        if ($proc) { try { $proc.Dispose() } catch { Write-Verbose ('释放子进程句柄失败：' + $_.Exception.Message) } }
        foreach ($f in @($outFile, $errFile)) {
            if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
        }
    }
}

function Invoke-Adb {
    <# 执行 adb -s <serial> <Args>，返回标准输出行数组（含 stderr 行，交给 Test-AdbError 判别）；超时抛出。 #>
    param(
        [Parameter(Mandatory = $true)][string]$AdbPath,
        [Parameter(Mandatory = $true)][string]$Serial,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [int]$TimeoutSec = 30
    )
    $result = Invoke-ProcessCapture -FilePath $AdbPath -ArgumentList (@('-s', $Serial) + @($Arguments)) -TimeoutSec $TimeoutSec -Label 'adb'
    return @($result.Lines)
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
