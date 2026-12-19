#Requires -Version 5.1
<#
.SYNOPSIS
    adb 驱动的 UI 小工具：dump 界面、按文字点击、清空输入框、输入 ASCII、发送按键。
.DESCRIPTION
    为什么不用截图 + 坐标硬编码：手机分辨率、字体缩放、语言一变坐标就废。
    这里统一走 uiautomator dump 拿控件树，按文字定位再点它的几何中心。

    踩过的坑（都写进代码里了）：
      · input text 会吞掉点号：输入 "heytap.accessory" 得到 "heytapaccessory"。搜包名用一段关键字，或用 -Type 后回读校验。
      · input text 不支持中文：中文关键字请用 -Text 直接点已有控件。
      · adb shell 里没有 seq：批量按键要在 PowerShell 侧拼 "input keyevent 67; input keyevent 67; ..." 再一次性发过去。
      · 清空输入框要先点回输入框拿焦点，否则退格会退到别处去。

.PARAMETER List
    只列出当前界面的文字与 bounds，不点击。

.PARAMETER Text
    精确匹配的控件文字，点它的中心。

.PARAMETER Contains
    包含匹配的控件文字（精确匹配失败时用）。

.PARAMETER Index
    匹配到多个时点第几个（从 0 开始）。

.PARAMETER TapX / TapY
    直接点绝对坐标（坐标已知时的快捷方式）。

.PARAMETER Clear
    先发 N 次退格。配合 -Text 先把焦点点进输入框再用。

.PARAMETER Type
    要输入的 ASCII 文本（含点号会被吞，记得回读确认）。

.PARAMETER Key
    keyevent 编号或名称，例如 4（返回）、67（退格）。

.PARAMETER Swipe
    up / down / left / right，在屏幕中部滑动一屏。

.PARAMETER Wait
    每个动作后等待的秒数，缺省 2（等界面动画结束再 dump）。

.EXAMPLE
    .\scripts\Invoke-UiTap.ps1 -List
.EXAMPLE
    .\scripts\Invoke-UiTap.ps1 -Text "后台限制"
.EXAMPLE
    .\scripts\Invoke-UiTap.ps1 -Text "搜索" -Clear 12 -Type "tencent"
#>
[CmdletBinding(DefaultParameterSetName = 'List')]
param(
    [Parameter(ParameterSetName = 'List')][switch]$List,
    [Parameter(ParameterSetName = 'Text', Mandatory = $true)][string]$Text,
    [Parameter(ParameterSetName = 'Text')][string]$Contains,
    [Parameter(ParameterSetName = 'Text')][int]$Index = 0,
    [Parameter(ParameterSetName = 'Text')][int]$Clear = 0,
    [Parameter(ParameterSetName = 'Text')][string]$Type,
    [Parameter(ParameterSetName = 'Tap')][int]$TapX,
    [Parameter(ParameterSetName = 'Tap')][int]$TapY,
    [Parameter(ParameterSetName = 'Key')][string]$Key,
    [Parameter(ParameterSetName = 'Swipe')][ValidateSet('up', 'down', 'left', 'right')][string]$Swipe,
    [int]$Wait = 2
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# 只给一半坐标会悄悄点到 y=0（状态栏），比报错更危险。
if ($PSCmdlet.ParameterSetName -eq 'Tap') {
    if ($PSBoundParameters.ContainsKey('TapX') -ne $PSBoundParameters.ContainsKey('TapY')) { throw '-TapX 与 -TapY 必须同时给。' }
}

# keyevent 只接受编号或全大写名称：放任它是一条能带空格、分号的自由文本，等于把手机 shell 交给调用方。
if ($PSCmdlet.ParameterSetName -eq 'Key') {
    if ("$Key" -notmatch '^(\d{1,3}|[A-Z][A-Z0-9_]*)$') { throw ("-Key 只接受 1~3 位编号或全大写名称（如 4、KEYCODE_BACK），收到：" + $Key) }
}

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path (Join-Path $root 'lib') 'bootstrap.ps1')

$config = Get-LabConfig
$adb = Resolve-AdbPath -Config $config
$serial = Resolve-DeviceSerial -Config $config -AdbPath $adb
$adbTimeout = Get-AdbTimeoutSeconds -Config $config
$adbPullTimeout = Get-AdbTimeoutSeconds -Config $config -Kind Pull

function Get-UiSnapshot {
    <# dump 到手机临时文件再拉回来；返回 [xml]。失败时带上 adb 的真实输出，不把 pull 失败误报成 dump 失败。 #>
    param([string]$AdbPath, [string]$Serial, [int]$TimeoutSec = 30, [int]$PullTimeoutSec = 300)

    $remote = '/sdcard/lab-uitap.xml'
    $local = Join-Path ([System.IO.Path]::GetTempPath()) ('lab-uitap-' + [guid]::NewGuid().ToString('N') + '.xml')
    try {
        # 先删旧文件：上一次残留的 xml 会在本次 dump 失败时被拉回来，点错界面比报错更糟。
        Invoke-Adb -AdbPath $AdbPath -Serial $Serial -Arguments @('shell', ('rm -f ' + $remote)) -TimeoutSec $TimeoutSec | Out-Null
        Invoke-Adb -AdbPath $AdbPath -Serial $Serial -Arguments @('shell', ('uiautomator dump ' + $remote)) -TimeoutSec $TimeoutSec | Out-Null
        $pull = Invoke-ProcessCapture -FilePath $AdbPath -ArgumentList @('-s', $Serial, 'pull', $remote, $local) -TimeoutSec $PullTimeoutSec -Label 'adb pull'
        if ($pull.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $local)) {
            $detail = ($pull.Lines -join ' | ').Trim()
            throw ('uiautomator dump / pull 失败（界面可能是纯 SurfaceView 或处于动画中）' + $(if ($detail) { '：' + $detail } else { '' }))
        }
        return [xml](Get-Content -LiteralPath $local -Raw -Encoding UTF8)
    } finally {
        # 解析失败（[xml] 抛错）时也要把本地临时文件收掉。
        if (Test-Path -LiteralPath $local) { Remove-Item -LiteralPath $local -Force -ErrorAction SilentlyContinue }
        # 清理失败（如设备刚掉线）不能覆盖原始异常。
        try { Invoke-Adb -AdbPath $AdbPath -Serial $Serial -Arguments @('shell', ('rm -f ' + $remote)) -TimeoutSec $TimeoutSec | Out-Null }
        catch { Write-Debug ('清理远端临时 xml 失败：' + $_.Exception.Message) }
    }
}

function Get-NodeCenter {
    <# bounds 形如 [156,412][942,556] → 中心点。 #>
    param([string]$Bounds)
    if ($Bounds -match '\[(\d+),(\d+)\]\[(\d+),(\d+)\]') {
        $x1 = [int]$Matches[1]; $y1 = [int]$Matches[2]; $x2 = [int]$Matches[3]; $y2 = [int]$Matches[4]
        return [pscustomobject]@{ X = [int](($x1 + $x2) / 2); Y = [int](($y1 + $y2) / 2) }
    }
    return $null
}

# 只有列表/按文字点击需要控件树；坐标点击、按键、滑动不必 dump（SurfaceView 会 dump 失败）。
$nodes = @()
if ($PSCmdlet.ParameterSetName -eq 'List' -or $PSCmdlet.ParameterSetName -eq 'Text') {
    $xml = Get-UiSnapshot -AdbPath $adb -Serial $serial -TimeoutSec $adbTimeout -PullTimeoutSec $adbPullTimeout
    $nodes = @($xml.SelectNodes('//node[@text!=""]'))
}

switch ($PSCmdlet.ParameterSetName) {
    'List' {
        foreach ($node in $nodes) {
            Write-Host (('{0,-40} {1}') -f $node.text, $node.bounds)
        }
    }
    'Text' {
        $target = $null
        $hits = @($nodes | Where-Object { $_.text -eq $Text })
        if ($hits.Count -eq 0 -and $Contains) {
            $hits = @($nodes | Where-Object { $_.text -like ("*" + $Contains + "*") })
        }
        if ($hits.Count -eq 0) { throw "界面上找不到文字：「$Text」（可先 -List 看有哪些）" }
        if ($Index -ge $hits.Count) { throw "只匹配到 $($hits.Count) 个，取不到第 $Index 个" }
        $target = $hits[$Index]

        $center = Get-NodeCenter -Bounds $target.bounds
        if (-not $center) { throw ("控件 bounds 解析失败（" + $target.bounds + "），不敢盲点。") }
        Invoke-Adb -AdbPath $adb -Serial $serial -Arguments @('shell', ('input tap ' + $center.X + ' ' + $center.Y)) -TimeoutSec $adbTimeout | Out-Null
        Start-Sleep -Seconds 1

        if ($Clear -gt 0) {
            $cmds = @()
            for ($i = 0; $i -lt $Clear; $i++) { $cmds += 'input keyevent 67' }
            Invoke-Adb -AdbPath $adb -Serial $serial -Arguments @('shell', ($cmds -join '; ')) -TimeoutSec $adbTimeout | Out-Null
            Start-Sleep -Milliseconds 500
        }
        if ($Type) {
            if ($Type -match '[^\x20-\x7E]') { throw 'input text 只支持 ASCII，中文请改用 -Text 点已有控件' }
            if ($Type -match '\.') { Write-Warning 'input text 会吞掉点号，输入后请用 -List 回读确认' }
            # 单引号包裹：空格、&、;、$ 这些字符否则会被手机上的 sh 当成命令分隔符。
            Invoke-Adb -AdbPath $adb -Serial $serial -Arguments @('shell', ('input text ' + (ConvertTo-RemoteArg $Type))) -TimeoutSec $adbTimeout | Out-Null
        }
        Start-Sleep -Seconds $Wait
    }
    'Tap' {
        Invoke-Adb -AdbPath $adb -Serial $serial -Arguments @('shell', ('input tap ' + $TapX + ' ' + $TapY)) -TimeoutSec $adbTimeout | Out-Null
        Start-Sleep -Seconds $Wait
    }
    'Key' {
        Invoke-Adb -AdbPath $adb -Serial $serial -Arguments @('shell', ('input keyevent ' + $Key)) -TimeoutSec $adbTimeout | Out-Null
        Start-Sleep -Seconds $Wait
    }
    'Swipe' {
        $size = Invoke-Adb -AdbPath $adb -Serial $serial -Arguments @('shell', 'wm size') -TimeoutSec $adbTimeout
        $w = 1080; $h = 2400
        if ("$size" -match '(\d+)x(\d+)') { $w = [int]$Matches[1]; $h = [int]$Matches[2] }
        $cx = [int]($w / 2); $cy = [int]($h / 2)
        $dx = [int]($w * 0.35); $dy = [int]($h * 0.35)
        switch ($Swipe) {
            'up'    { $args2 = @($cx, ($cy + $dy), $cx, ($cy - $dy)) }
            'down'  { $args2 = @($cx, ($cy - $dy), $cx, ($cy + $dy)) }
            'left'  { $args2 = @(($cx + $dx), $cy, ($cx - $dx), $cy) }
            'right' { $args2 = @(($cx - $dx), $cy, ($cx + $dx), $cy) }
        }
        $cmd = "input swipe $($args2[0]) $($args2[1]) $($args2[2]) $($args2[3]) 400"
        Invoke-Adb -AdbPath $adb -Serial $serial -Arguments @('shell', $cmd) -TimeoutSec $adbTimeout | Out-Null
        Start-Sleep -Seconds $Wait
    }
}