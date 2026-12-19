#Requires -Version 5.1
<#
.SYNOPSIS
    时间窗口：时间戳解析（固定 InvariantCulture、取墙上时钟）、时分键归一、窗口落点与裁剪。
.NOTES
    兼容 PowerShell 5.1 与 7.x。不依赖任何第三方模块。
#>

Set-StrictMode -Version 2.0

function Format-WindowSpan {
    <# 19 位时间键 → 「2026-12-14 21:45 → 22:02」，让报告里能直接看到窗口落在哪天。 #>
    param([string]$Start, [string]$End)
    if (-not $Start -or -not $End) { return '（未解析出）' }
    $s = if ($Start.Length -ge 16) { $Start.Substring(0, 16).Replace('T', ' ') } else { $Start }
    $e = if ($End.Length -ge 16) { $End.Substring(0, 16).Replace('T', ' ') } else { $End }
    return ($s + ' → ' + $e)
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
        throw ("时间戳解析失败（已按 InvariantCulture 尝试）：'$Value'。明迹日志的 time / start / end 应为 ISO 8601 格式，这条数据可能坏了。")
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
                if ($startKey) {
                    # 只写时分且结束不晚于开始（含相等）→ 跨零点；写完整日期时间时只有结束严格早于开始才补次日。
                    # 不能只靠给 Anchor 加一天：带日期的时间串里日期由值本身决定，Anchor 加天不会生效。
                    $endIsClockOnly = ("$End".Trim() -match '^\d{1,2}:\d{2}(:\d{2})?$')
                    $endDt = ConvertTo-LabDateTime $endKey
                    $startDt = ConvertTo-LabDateTime $startKey
                    if (($endIsClockOnly -and $endDt -le $startDt) -or ((-not $endIsClockOnly) -and $endDt -lt $startDt)) {
                        $endKey = $endDt.AddDays(1).ToString('yyyy-MM-ddTHH:mm:ss')
                    }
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
    <# 按时间窗裁剪导出对象（各层数据一起裁），返回新的导出对象。窗口为空则原样返回。 #>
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
