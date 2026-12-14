#Requires -Version 5.1
<#
.SYNOPSIS
    公共工具：配置加载、adb 调用、导出包读取、子串匹配与 Markdown 渲染。
.NOTES
    兼容 PowerShell 5.1 与 7.x。不依赖任何第三方模块。
#>

Set-StrictMode -Version 2.0

function Get-LabRoot {
    <# 返回仓库根目录（lib 的上一级）。 #>
    $here = $PSScriptRoot
    if ([string]::IsNullOrWhiteSpace($here)) { $here = Split-Path -Parent $MyInvocation.MyCommand.Path }
    return (Split-Path -Parent $here)
}

function Get-LabConfig {
    <# 读取 config/settings.psd1 与 config/categories.psd1，并叠加 config/local.psd1（本机覆盖，已 gitignore）。 #>
    $root = Get-LabRoot
    $settingsPath = Join-Path (Join-Path $root 'config') 'settings.psd1'
    $categoriesPath = Join-Path (Join-Path $root 'config') 'categories.psd1'
    $localPath = Join-Path (Join-Path $root 'config') 'local.psd1'

    if (-not (Test-Path -LiteralPath $settingsPath)) { throw "缺少配置文件：$settingsPath" }
    if (-not (Test-Path -LiteralPath $categoriesPath)) { throw "缺少配置文件：$categoriesPath" }

    $settings = Import-PowerShellDataFile -LiteralPath $settingsPath
    $categories = Import-PowerShellDataFile -LiteralPath $categoriesPath

    if (Test-Path -LiteralPath $localPath) {
        $local = Import-PowerShellDataFile -LiteralPath $localPath
        foreach ($key in $local.Keys) { $settings[$key] = $local[$key] }
    }

    return [pscustomobject]@{
        Root       = $root
        Settings   = $settings
        Categories = $categories
    }
}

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

function Normalize-TimeKey {
    <# 把 2026-12-14T21:45:12+08:00 / 2026-12-14 21:45 / 21:45 统一成可比较的 yyyy-MM-ddTHH:mm:ss 前缀。 #>
    param([Parameter(Mandatory = $true)][string]$Value)

    $v = $Value.Trim()
    # 只给时间（HH:mm 或 HH:mm:ss）时，补今天日期。
    if ($v -match '^\d{1,2}:\d{2}(:\d{2})?$') {
        if ($v.Length -eq 5) { $v = "${v}:00" }
        return ((Get-Date).ToString('yyyy-MM-dd') + 'T' + $v)
    }
    # 2026-12-14 21:45(:ss)?  → 2026-12-14T21:45(:ss)
    if ($v -match '^(\d{4}-\d{2}-\d{2})[ T](\d{1,2}:\d{2})(:\d{2})?') {
        $date = $Matches[1]
        $clock = $Matches[2]
        $sec = if ($Matches[3]) { $Matches[3] } else { ':00' }
        return ($date + 'T' + $clock + $sec)
    }
    if ($v.Length -ge 19) { return $v.Substring(0, 19) }
    return $v
}

function Select-TimeWindow {
    <# 按 time 字段的 ISO 前缀截取窗口（左闭右开）。$Start/$End 可为空。 #>
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()]$Rows,
        [string]$Start,
        [string]$End
    )
    $startKey = if ($Start) { Normalize-TimeKey -Value $Start } else { $null }
    $endKey = if ($End) { Normalize-TimeKey -Value $End } else { $null }

    return @($Rows | Where-Object {
        $key = $null
        if ("$($_.time)".Length -ge 19) { $key = "$($_.time)".Substring(0, 19) } else { $key = "$($_.time)" }
        $ok = $true
        if ($startKey -and [string]::CompareOrdinal($key, $startKey) -lt 0) { $ok = $false }
        if ($ok -and $endKey -and [string]::CompareOrdinal($key, $endKey) -ge 0) { $ok = $false }
        $ok
    })
}

function Select-ExportWindow {
    <# 按时间窗裁剪导出对象（三口径一起裁），返回新的导出对象。窗口为空则原样返回。 #>
    param(
        [Parameter(Mandatory = $true)]$Export,
        [string]$Start,
        [string]$End
    )
    if (-not $Start -and -not $End) { return $Export }

    $calls = @(Select-TimeWindow -Rows $Export.Calls -Start $Start -End $End)
    $accesses = @(Select-TimeWindow -Rows $Export.Accesses -Start $Start -End $End)
    $connections = @(Select-TimeWindow -Rows $Export.Connections -Start $Start -End $End)

    # 附加数据源可能不存在（老导出包没有 dns/process_starts），逐个判空再裁。
    $dns = @()
    if ($Export.PSObject.Properties.Name -contains 'Dns') { $dns = @(Select-TimeWindow -Rows $Export.Dns -Start $Start -End $End) }
    $starts = @()
    if ($Export.PSObject.Properties.Name -contains 'ProcessStarts') { $starts = @(Select-TimeWindow -Rows $Export.ProcessStarts -Start $Start -End $End) }
    $events = @()
    if ($Export.PSObject.Properties.Name -contains 'MonitorEvents') { $events = @(Select-TimeWindow -Rows $Export.MonitorEvents -Start $Start -End $End) }
    $sessions = @()
    if ($Export.PSObject.Properties.Name -contains 'Sessions') { $sessions = $Export.Sessions }

    $first = $null
    $last = $null
    foreach ($set in @($calls, $accesses, $connections)) {
        foreach ($row in $set) {
            $t = "$($row.time)"
            if ([string]::IsNullOrWhiteSpace($t)) { continue }
            if (-not $first -or [string]::CompareOrdinal($t, $first) -lt 0) { $first = $t }
            if (-not $last -or [string]::CompareOrdinal($t, $last) -gt 0) { $last = $t }
        }
    }

    return [pscustomobject]@{
        Directory   = $Export.Directory
        Accesses    = $accesses
        Calls       = $calls
        Connections = $connections
        Dns         = $dns
        ProcessStarts = $starts
        Sessions    = $sessions
        MonitorEvents = $events
        Timeline    = if ($Export.PSObject.Properties.Name -contains 'Timeline') { $Export.Timeline } else { @() }
        FirstTime   = $first
        LastTime    = $last
        WindowStart = if ($Start) { Normalize-TimeKey -Value $Start } else { $null }
        WindowEnd   = if ($End) { Normalize-TimeKey -Value $End } else { $null }
    }
}

function Expand-ListArg {
    <#
        把命令行传进来的列表参数摊平：pwsh -File 会把 "a,b,c" 当成一个字符串，
        所以每个元素再按逗号切一次并去空白。
    #>
    param([string[]]$Value)
    $out = @()
    foreach ($item in @($Value)) {
        if ([string]::IsNullOrWhiteSpace($item)) { continue }
        foreach ($part in ($item -split ',')) {
            $trim = $part.Trim()
            if ($trim) { $out += $trim }
        }
    }
    return $out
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

function Get-Median {
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][double[]]$Values)
    if ($Values.Count -eq 0) { return 0 }
    $sorted = $Values | Sort-Object
    $mid = [int][Math]::Floor($sorted.Count / 2)
    if ($sorted.Count % 2 -eq 1) { return [double]$sorted[$mid] }
    return ([double]$sorted[$mid - 1] + [double]$sorted[$mid]) / 2.0
}

function Get-WorkDirectory {
    <# 解析并创建工作目录：配置 WorkDir > %TEMP%\privacy-lab。 #>
    param([Parameter(Mandatory = $true)]$Config)

    $dir = $Config.Settings.WorkDir
    if ([string]::IsNullOrWhiteSpace($dir)) {
        if ([string]::IsNullOrWhiteSpace($env:TEMP)) { throw '$env:TEMP 为空，无法确定工作目录，请在 config/local.psd1 设置 WorkDir。' }
        $dir = Join-Path $env:TEMP 'privacy-lab'
    }
    $full = [System.IO.Path]::GetFullPath($dir)
    if (-not (Test-Path -LiteralPath $full)) { New-Item -ItemType Directory -Path $full -Force | Out-Null }
    return $full
}

function Expand-JiumiExport {
    <# 把导出目录或 zip 解到工作目录，返回含 raw/*.csv 的目录。 #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$Config
    )

    $resolved = (Resolve-Path -LiteralPath $Path).Path
    if (Test-Path -LiteralPath $resolved -PathType Container) {
        if (Test-Path -LiteralPath (Join-Path (Join-Path $resolved 'raw') 'calls.csv')) { return $resolved }
        throw "目录里没有 raw/calls.csv，不像揪咪导出包：$resolved"
    }
    if ($resolved -notmatch '\.zip$') { throw "只支持目录或 .zip：$resolved" }

    $work = Get-WorkDirectory -Config $Config
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $target = Join-Path $work ("export-$stamp")
    New-Item -ItemType Directory -Path $target -Force | Out-Null

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    try {
        [System.IO.Compression.ZipFile]::ExtractToDirectory($resolved, $target)
    } catch {
        # 只有「文件不是有效 zip」才能怪到截断头上；目录已存在、磁盘满、权限不足要说清是别的原因，
        # 否则用户会去重拉一个本来没问题的包。
        $reason = "$($_.Exception.Message)"
        $isCorrupt = ($_.Exception -is [System.IO.InvalidDataException]) -or ($reason -match 'not a valid zip|End of Central Directory|corrupt|CRC')
        $hint = if ($isCorrupt) { '包里像是缺了结尾（End of Central Directory），通常是手机上还没写完就 adb pull，或下载被中断。重新导出一次再拉。' } else { '这不是包损坏导致的（见上面的原始错误），常见原因：目标目录已存在同名文件、磁盘空间不足、文件被占用。' }
        throw ("解压失败：" + $resolved + "`n" + $reason + "`n" + $hint)
    }

    if (Test-Path -LiteralPath (Join-Path (Join-Path $target 'raw') 'calls.csv')) { return $target }
    throw "解压后找不到 raw/calls.csv：$target"
}

function Import-JiumiExport {
    <# 读取导出包，返回各类记录数组与基本信息。 #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$Config
    )

    $dir = Expand-JiumiExport -Path $Path -Config $Config
    $raw = Join-Path $dir 'raw'

    $accesses = @()
    $calls = @()
    $connections = @()
    $timeline = @()
    $dns = @()
    $processStarts = @()
    $sessions = @()
    $monitorEvents = @()

    $accessesPath = Join-Path $raw 'accesses.csv'
    if (Test-Path -LiteralPath $accessesPath) { $accesses = @(Import-Csv -LiteralPath $accessesPath -Encoding UTF8) }
    $callsPath = Join-Path $raw 'calls.csv'
    if (Test-Path -LiteralPath $callsPath) { $calls = @(Import-Csv -LiteralPath $callsPath -Encoding UTF8) }
    $connPath = Join-Path $raw 'connections.csv'
    if (Test-Path -LiteralPath $connPath) { $connections = @(Import-Csv -LiteralPath $connPath -Encoding UTF8) }
    $dnsPath = Join-Path $raw 'dns.csv'
    if (Test-Path -LiteralPath $dnsPath) { $dns = @(Import-Csv -LiteralPath $dnsPath -Encoding UTF8) }
    $startsPath = Join-Path $raw 'process_starts.csv'
    if (Test-Path -LiteralPath $startsPath) { $processStarts = @(Import-Csv -LiteralPath $startsPath -Encoding UTF8) }
    $eventsPath = Join-Path $raw 'monitor_events.csv'
    if (Test-Path -LiteralPath $eventsPath) { $monitorEvents = @(Import-Csv -LiteralPath $eventsPath -Encoding UTF8) }
    # timeline.csv 是给人看的逐行视图（实测比 calls.csv 还大），分析用不到，不读，省几秒和几十 MB 内存。
    $sessionsPath = Join-Path $dir 'sessions.csv'
    if (Test-Path -LiteralPath $sessionsPath) { $sessions = @(Import-Csv -LiteralPath $sessionsPath -Encoding UTF8) }

    $first = $null
    $last = $null
    foreach ($set in @($calls, $accesses, $connections)) {
        foreach ($row in $set) {
            $t = "$($row.time)"
            if ([string]::IsNullOrWhiteSpace($t)) { continue }
            if (-not $first -or [string]::CompareOrdinal($t, $first) -lt 0) { $first = $t }
            if (-not $last -or [string]::CompareOrdinal($t, $last) -gt 0) { $last = $t }
        }
    }

    return [pscustomobject]@{
        Directory   = $dir
        Accesses    = $accesses
        Calls       = $calls
        Connections = $connections
        Dns         = $dns
        ProcessStarts = $processStarts
        Sessions    = $sessions
        MonitorEvents = $monitorEvents
        Timeline    = $timeline
        FirstTime   = $first
        LastTime    = $last
    }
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

function Format-Number {
    param($Value)
    if ($null -eq $Value) { return '0' }
    return ('{0:N0}' -f [double]$Value)
}

function Format-Rate {
    param($Value)
    return ('{0:N1}' -f [double]$Value)
}

function Write-LabNote {
    param([string]$Message)
    Write-Host ("[privacy-lab] " + $Message)
}