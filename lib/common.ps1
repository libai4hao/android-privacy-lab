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

function Format-WindowSpan {
    <# 19 位时间键 → 「2026-12-14 21:45 → 22:02」，让报告里能直接看到窗口落在哪天。 #>
    param([string]$Start, [string]$End)
    if (-not $Start -or -not $End) { return '（未解析出）' }
    $s = if ($Start.Length -ge 16) { $Start.Substring(0, 16).Replace('T', ' ') } else { $Start }
    $e = if ($End.Length -ge 16) { $End.Substring(0, 16).Replace('T', ' ') } else { $End }
    return ($s + ' → ' + $e)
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

function Format-Clock {
    <# 时分秒补零成 HH:mm:ss：9:5 这种手写值也能和系统导出的时间串按字符串比较。 #>
    param(
        [Parameter(Mandatory = $true)][int]$Hour,
        [Parameter(Mandatory = $true)][int]$Minute,
        [int]$Second = 0
    )
    return ('{0:D2}:{1:D2}:{2:D2}' -f $Hour, $Minute, $Second)
}

function ConvertTo-LabDateTime {
    <#
        ISO 时间戳 → datetime，固定用 InvariantCulture。
        不固定文化时，默认历法不是公历的区域设置（如 fa-IR）会把 ISO 串**静默**解析成
        错误的日期——比报错糟得多。解析失败直接抛，给出值本身，方便定位是哪行数据。
        不用 4 参 TryParse：.NET Framework 5.1 没有这个重载，Parse + try/catch 两边通吃。
        带偏移量的时间戳取日志里的墙上时钟（DateTimeOffset.DateTime），不转成本机时区：
        否则在非 +08:00 的机器 / CI 上，同一份导出包会落到前一天或后一天，
        与全链路按时间字符串前缀（yyyy-MM-ddTHH:mm:ss）比较的口径对不上。
    #>
    param([Parameter(Mandatory = $true)][string]$Value)
    try {
        return [datetimeoffset]::Parse($Value, [System.Globalization.CultureInfo]::InvariantCulture).DateTime
    } catch {
        throw ("时间戳解析失败（已按 InvariantCulture 尝试）：'$Value'。揪咪日志的 time / start / end 应为 ISO 8601 格式，这条数据可能坏了。")
    }
}

function ConvertTo-TimeKey {
    <#
        把 2026-12-14T21:45:12+08:00 / 2026-12-14 21:45 / 9:45 统一成可比较的 yyyy-MM-ddTHH:mm:ss 前缀。
        只给时分时用 -Anchor 的日期补全（默认今天）。调用方应传导出包自己的日期，
        否则隔天再跑会把窗口落到今天、静默得到一份全零的报告。
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Value,
        [datetime]$Anchor = [datetime]::MinValue
    )

    $v = $Value.Trim()
    if ($Anchor -eq [datetime]::MinValue) { $Anchor = Get-Date }

    $date = $null
    $hour = 0
    $minute = 0
    $second = 0

    if ($v -match '^(\d{1,2}):(\d{2})(?::(\d{2}))?$') {
        $date = $Anchor.ToString('yyyy-MM-dd')
        $hour = [int]$Matches[1]
        $minute = [int]$Matches[2]
        if ($Matches[3]) { $second = [int]$Matches[3] }
    } elseif ($v -match '^(\d{4})-(\d{2})-(\d{2})[ T](\d{1,2}):(\d{2})(?::(\d{2}))?') {
        $date = $Matches[1] + '-' + $Matches[2] + '-' + $Matches[3]
        $hour = [int]$Matches[4]
        $minute = [int]$Matches[5]
        if ($Matches[6]) { $second = [int]$Matches[6] }
    } elseif ($v.Length -ge 19) {
        return $v.Substring(0, 19)
    } else {
        return $v
    }

    return ($date + 'T' + (Format-Clock -Hour $hour -Minute $minute -Second $second))
}

function Resolve-TimeWindow {
    <#
        把用户写的 -Start/-End 落到具体时间点，返回 Start / End 两个 19 位键（可为 $null）。
        规则：
          · 只写时分（21:45）→ 用导出包开始那天的日期补全，不是"今天"。
          · 只写日期（2026-12-14）→ 作为 -End 时含当天整天（右开边界落到次日 00:00）。
          · 两端都只写时分且结束早于开始 → 视为跨零点（结束补次日）。
          · 补全后整个窗口落在导出范围之外 → 再试次日，避免夜里测跨零点的窗口被误判为空。
    #>
    param(
        [string]$Start,
        [string]$End,
        $Export
    )

    $first = $null
    $last = $null
    if ($Export) {
        if ("$($Export.FirstTime)") { try { $first = ConvertTo-LabDateTime "$($Export.FirstTime)" } catch { $first = $null } }
        if ("$($Export.LastTime)") { try { $last = ConvertTo-LabDateTime "$($Export.LastTime)" } catch { $last = $null } }
    }

    $hasClockOnly = $false
    foreach ($v in @($Start, $End)) {
        if ($v -and ("$v".Trim() -match '^\d{1,2}:\d{2}(:\d{2})?$')) { $hasClockOnly = $true }
    }

    $baseAnchor = if ($first) { $first.Date } else { (Get-Date).Date }
    $anchors = @($baseAnchor)
    if ($hasClockOnly) { $anchors += $baseAnchor.AddDays(1) }

    $chosen = [pscustomobject]@{ Start = $null; End = $null }
    foreach ($anchor in $anchors) {
        $startKey = $null
        $endKey = $null
        if ($Start) { $startKey = ConvertTo-TimeKey -Value $Start -Anchor $anchor }
        if ($End) {
            if ("$End".Trim() -match '^\d{4}-\d{2}-\d{2}$') {
                # 只写日期的 End 按"含当天整天"处理：右开边界推到次日 00:00。
                $endKey = (ConvertTo-LabDateTime "$End".Trim()).AddDays(1).ToString('yyyy-MM-ddTHH:mm:ss')
            } else {
                $endKey = ConvertTo-TimeKey -Value $End -Anchor $anchor
                if ($startKey -and ((ConvertTo-LabDateTime $endKey) -le (ConvertTo-LabDateTime $startKey))) {
                    # 两端只写时分且结束早于开始 → 跨零点。
                    $endKey = ConvertTo-TimeKey -Value $End -Anchor $anchor.AddDays(1)
                }
            }
        }

        $chosen = [pscustomobject]@{ Start = $startKey; End = $endKey }

        if (-not $first -or -not $last) { break }
        $probeStart = if ($startKey) { ConvertTo-LabDateTime $startKey } else { $first }
        $probeEnd = if ($endKey) { ConvertTo-LabDateTime $endKey } else { $last }
        if ($probeEnd -gt $first -and $probeStart -lt $last) { break }
    }
    return $chosen
}

function Select-TimeWindow {
    <# 按 time 字段的 ISO 前缀截取窗口（左闭右开）。$Start/$End 可为空。 #>
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()]$Rows,
        [string]$Start,
        [string]$End
    )
    $startKey = if ($Start) { ConvertTo-TimeKey -Value $Start } else { $null }
    $endKey = if ($End) { ConvertTo-TimeKey -Value $End } else { $null }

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

    # 先落到具体日期（只写时分时按导出包自己的日期补），再裁。见 Resolve-TimeWindow。
    $window = Resolve-TimeWindow -Start $Start -End $End -Export $Export
    $startKey = $window.Start
    $endKey = $window.End

    $calls = @(Select-TimeWindow -Rows $Export.Calls -Start $startKey -End $endKey)
    $accesses = @(Select-TimeWindow -Rows $Export.Accesses -Start $startKey -End $endKey)
    $connections = @(Select-TimeWindow -Rows $Export.Connections -Start $startKey -End $endKey)

    # 附加数据源可能不存在（老导出包没有 dns/process_starts），逐个判空再裁。
    $dns = @()
    if ($Export.PSObject.Properties.Name -contains 'Dns') { $dns = @(Select-TimeWindow -Rows $Export.Dns -Start $startKey -End $endKey) }
    $starts = @()
    if ($Export.PSObject.Properties.Name -contains 'ProcessStarts') { $starts = @(Select-TimeWindow -Rows $Export.ProcessStarts -Start $startKey -End $endKey) }
    $events = @()
    if ($Export.PSObject.Properties.Name -contains 'MonitorEvents') { $events = @(Select-TimeWindow -Rows $Export.MonitorEvents -Start $startKey -End $endKey) }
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
        Extracted   = if ($Export.PSObject.Properties.Name -contains 'Extracted') { [bool]$Export.Extracted } else { $false }
        FirstTime   = $first
        LastTime    = $last
        WindowStart = $startKey
        WindowEnd   = $endKey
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

function Test-ExportFileName {
    <# 判断一个路径（取文件名部分）是否命中导出包通配，如 mingji-*.zip / jiumi-*.zip。 #>
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Name,
        [Parameter(Mandatory = $true)][string[]]$Patterns
    )
    $leaf = ($Name.Trim() -split '/')[-1]
    foreach ($pattern in @($Patterns)) {
        if ([string]::IsNullOrWhiteSpace("$pattern")) { continue }
        # [regex]::Escape 之后只剩 \* 需要还原成通配；其余字符按字面匹配（包括点号）。
        $regex = '^' + [regex]::Escape("$pattern").Replace('\*', '[^/]*') + '$'
        if ($leaf -match $regex) { return $true }
    }
    return $false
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
    # 同一秒内解两个包（或上次失败留下了同名目录）时会撞名，ExtractToDirectory 不允许覆盖：
    # 加个序号，别让它报成"包损坏/磁盘满"这种误导性原因。
    $suffix = 1
    while (Test-Path -LiteralPath $target) {
        $suffix++
        $target = Join-Path $work ("export-$stamp-$suffix")
    }
    New-Item -ItemType Directory -Path $target -Force | Out-Null

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    try {
        [System.IO.Compression.ZipFile]::ExtractToDirectory($resolved, $target)
    } catch {
        # 只有「文件不是有效 zip」才能怪到截断头上；目录已存在、磁盘满、权限不足要说清是别的原因，
        # 否则用户会去重拉一个本来没问题的包。
        # PowerShell 把 .NET 异常包成 MethodInvocationException，真正的 InvalidDataException 在 InnerException 里；
        # 消息随系统语言变（中文 5.1 是「找不到中央目录结尾记录」），类型判断 + 中英文关键词都要看。
        $inner = $_.Exception.InnerException
        $reason = "$($_.Exception.Message)"
        $innerMsg = if ($inner) { "$($inner.Message)" } else { '' }
        $isCorrupt = ($inner -is [System.IO.InvalidDataException]) -or
            ($reason + ' ' + $innerMsg) -match 'not a valid zip|End of Central Directory|找不到中央目录|中央目录结尾|corrupt|CRC'
        $hint = if ($isCorrupt) { '包里像是缺了结尾（End of Central Directory），通常是手机上还没写完就 adb pull，或下载被中断。重新导出一次再拉。' } else { '这不是包损坏导致的（见上面的原始错误），常见原因：目标目录已存在同名文件、磁盘空间不足、文件被占用。' }
        # 解压失败时把自己刚建的半成品目录收掉，别在工作区里留一堆空目录。
        Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue
        throw ("解压失败：" + $resolved + "`n" + $reason + "`n" + $hint)
    }

    if (Test-Path -LiteralPath (Join-Path (Join-Path $target 'raw') 'calls.csv')) { return $target }
    throw "解压后找不到 raw/calls.csv：$target"
}

function Test-CsvColumns {
    <#
        断言 CSV 表头包含统计逻辑要用的列。揪咪改格式（改列名/删列）时，
        让错误在导入时就指向"哪张表缺哪列"，而不是 StrictMode 在统计深处抛
        PropertyNotFoundException——响亮但难定位。列可以多（新增列无害），不能少。
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string[]]$Required,
        [Parameter(Mandatory = $true)][AllowNull()]$FirstRow
    )
    if ($null -eq $FirstRow) { return }   # 空表（只有表头或没有文件）不校验，走各统计函数自己的判空。
    $missing = @($Required | Where-Object { $FirstRow.PSObject.Properties.Name -notcontains $_ })
    if ($missing.Count -gt 0) {
        throw ("揪咪导出格式可能变了：$Path 缺少列 " + ($missing -join ', ') + "。本工具按 0.15.x 的表头解析，先确认揪咪有没有升级，再到 README 记的版本对照看处理办法。")
    }
}

function Import-JiumiExport {
    <# 读取导出包，返回各类记录数组与基本信息。 #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$Config
    )

    # 只有传 .zip 时才是本次自己解压出来的目录，才允许调用方在分析结束后清理；
    # 传目录说明那是别人（Invoke-Export）准备好的工作区，删了就把"下一步"打断。
    $extracted = ("$Path".Trim() -imatch '\.zip$')
    $dir = Expand-JiumiExport -Path $Path -Config $Config
    $raw = Join-Path $dir 'raw'

    # 每张表统计时直接点名的列。加列不影响解析，缺列才报错。
    # 路径相对解压目录：6 张表在 raw/ 下，sessions.csv 与 raw/ 同级——写错层级时
    # Test-Path 永远 False，校验会静默全跳过（SelfTest 有对应的防回归断言）。
    $schemas = @{
        'raw/accesses.csv'       = @('time', 'op', 'uid', 'package', 'count', 'result')
        'raw/calls.csv'          = @('time', 'uid', 'process', 'interface', 'method', 'count', 'state')
        'raw/connections.csv'    = @('time', 'uid', 'protocol', 'address', 'port', 'sockets')
        'raw/dns.csv'            = @('time', 'uid', 'domain')
        'raw/process_starts.csv' = @('time', 'process')
        'raw/monitor_events.csv' = @('time', 'state', 'reason')
        'sessions.csv'           = @('start', 'covered_minutes', 'interruptions')
    }
    foreach ($name in $schemas.Keys) {
        $csvPath = Join-Path $dir ($name -replace '/', '\')
        if (-not (Test-Path -LiteralPath $csvPath)) { continue }
        # 只探测表头，不全量读：Import-Csv 没有 -TotalCount（那是 Get-Content 的），
        # 而"读一行数据 + ConvertFrom-Csv"在数据行首列恰好有重复值时会炸（列名重复）。
        # 直接 StreamReader 读头两行、手动拆表头，行为只依赖格式本身。
        $reader = [System.IO.StreamReader]::new($csvPath, [System.Text.Encoding]::UTF8)
        try {
            $headerLine = $reader.ReadLine()
            $firstLine = $reader.ReadLine()
        } finally {
            $reader.Dispose()
        }
        if (-not $headerLine) { continue }   # 空文件，走各统计函数自己的判空。
        $columns = @("$headerLine".TrimStart([char]0xFEFF) -split ',')
        if (-not $firstLine) { continue }   # 只有表头没有数据行，同上。
        $probe = ($firstLine | ConvertFrom-Csv -Header $columns)
        Test-CsvColumns -Path $name -Required $schemas[$name] -FirstRow $probe
    }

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
        Extracted   = $extracted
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