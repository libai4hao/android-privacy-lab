#Requires -Version 5.1
<#
.SYNOPSIS
    归属分析：把一份揪咪导出拆成「调用 / 访问 / 连接」三口径，并归到进程、家族、op 类别上。
.NOTES
    只做统计与呈现，不下隐私结论；结论写在报告末尾的「判读提示」里，且只给有数据支撑的。
#>

Set-StrictMode -Version 2.0

function Get-ObservationRange {
    <#
        时间窗与监测时长。Minutes 是记录首尾的跨度（当前口径）；
        CoveredMinutes 来自 sessions.csv 的 covered_minutes，遇到监测中断会比跨度小，那个才是真实监测时长。
    #>
    param([Parameter(Mandatory = $true)]$Export)

    $first = $Export.FirstTime
    $last = $Export.LastTime
    $minutes = 0
    if ($first -and $last) {
        $minutes = ([datetime]::Parse($last) - [datetime]::Parse($first)).TotalMinutes
    }

    $covered = 0
    $interruptions = 0.0
    $sessionCount = 0

    # 裁过窗口时按会话与窗口的重叠算覆盖，不能直接拿整表的 covered_minutes 相加（那是全包口径）。
    $winStart = $null
    $winEnd = $null
    if ($Export.PSObject.Properties.Name -contains 'WindowStart' -and $Export.WindowStart) { $winStart = [datetime]::Parse($Export.WindowStart) }
    if ($Export.PSObject.Properties.Name -contains 'WindowEnd' -and $Export.WindowEnd) { $winEnd = [datetime]::Parse($Export.WindowEnd) }

    $sessionRows = @()
    if ($Export.PSObject.Properties.Name -contains 'Sessions') { $sessionRows = @($Export.Sessions) }
    foreach ($row in $sessionRows) {
        $rowCovered = 0
        if ($row.PSObject.Properties.Name -contains 'covered_minutes' -and "$($row.covered_minutes)" -ne '') { $rowCovered = [double]$row.covered_minutes }
        $rowInter = 0
        if ($row.PSObject.Properties.Name -contains 'interruptions' -and "$($row.interruptions)" -ne '') { $rowInter = [int]$row.interruptions }

        if ($winStart -or $winEnd) {
            # 有窗口就按重叠比例折算。会话的 end 为空表示还在进行中，用最后一条记录的时间兜底。
            $sStart = $null
            $sEnd = $null
            if ("$($row.start)") { $sStart = [datetime]::Parse("$($row.start)") }
            if ("$($row.end)") { $sEnd = [datetime]::Parse("$($row.end)") }
            if (-not $sStart) { if ($winStart) { $sStart = $winStart } elseif ($first) { $sStart = [datetime]::Parse($first) } }
            if (-not $sEnd) { if ($winEnd) { $sEnd = $winEnd } elseif ($last) { $sEnd = [datetime]::Parse($last) } }
            if ($sStart -and $sEnd) {
                $from = if ($winStart -and $sStart -lt $winStart) { $winStart } else { $sStart }
                $to = if ($winEnd -and $sEnd -gt $winEnd) { $winEnd } else { $sEnd }
                $overlap = ($to - $from).TotalMinutes
                $span = ($sEnd - $sStart).TotalMinutes
                if ($overlap -gt 0 -and $span -gt 0) {
                    $sessionCount++
                    $covered += [Math]::Round($rowCovered * $overlap / $span, 1)
                    $interruptions += $rowInter * $overlap / $span
                }
            }
        } else {
            $sessionCount++
            $covered += $rowCovered
            $interruptions += $rowInter
        }
    }

    return [pscustomobject]@{
        FirstTime       = $first
        LastTime        = $last
        Minutes         = [double]$minutes
        CoveredMinutes  = [double]$covered
        SessionCount    = $sessionCount
        Interruptions   = [int][Math]::Round($interruptions, 0)
    }
}

function Get-DnsBreakdown {
    <# dns.csv 按域名聚合（lookups 求和），并把 uid 翻成包名。 #>
    param(
        [Parameter(Mandatory = $true)]$Export,
        [int]$Top = 15
    )

    if ($Export.PSObject.Properties.Name -notcontains 'Dns' -or @($Export.Dns).Count -eq 0) { return @() }

    $pkgByUid = @{}
    foreach ($row in @($Export.Accesses)) {
        $uid = "$($row.uid)"
        if (-not $pkgByUid.ContainsKey($uid) -and -not [string]::IsNullOrWhiteSpace("$($row.package)")) { $pkgByUid[$uid] = "$($row.package)" }
    }

    $buckets = @{}
    foreach ($row in @($Export.Dns)) {
        $domain = "$($row.domain)"
        if ([string]::IsNullOrWhiteSpace($domain)) { continue }
        $uid = "$($row.uid)"
        $key = $domain + '|' + $uid
        if (-not $buckets.ContainsKey($key)) {
            $buckets[$key] = [pscustomobject]@{
                Domain  = $domain
                Package = if ($pkgByUid.ContainsKey($uid)) { $pkgByUid[$uid] } else { "uid $uid" }
                Lookups = 0
                Rows    = 0
            }
        }
        $b = $buckets[$key]
        $b.Rows += 1
        if ($row.PSObject.Properties.Name -contains 'lookups') { $b.Lookups += [int]$row.lookups } else { $b.Lookups += 1 }
    }
    return @($buckets.Values | Sort-Object -Property @{ Expression = 'Lookups'; Descending = $true }, @{ Expression = 'Domain'; Descending = $false } | Select-Object -First $Top)
}

function Get-ProcessStartBreakdown {
    <# process_starts.csv 按进程聚合拉起次数，并给出最主要的原因。 #>
    param(
        [Parameter(Mandatory = $true)]$Export,
        [int]$Top = 15
    )

    if ($Export.PSObject.Properties.Name -notcontains 'ProcessStarts' -or @($Export.ProcessStarts).Count -eq 0) { return @() }

    $buckets = @{}
    foreach ($row in @($Export.ProcessStarts)) {
        $proc = "$($row.process)"
        if ([string]::IsNullOrWhiteSpace($proc)) { continue }
        if (-not $buckets.ContainsKey($proc)) {
            $buckets[$proc] = [pscustomobject]@{ Process = $proc; Starts = 0; Reasons = @{} }
        }
        $b = $buckets[$proc]
        $b.Starts += 1
        $reason = ("$($row.reason)" -split ',')[0].Trim()
        if (-not $b.Reasons.ContainsKey($reason)) { $b.Reasons[$reason] = 0 }
        $b.Reasons[$reason] = $b.Reasons[$reason] + 1
    }

    $result = @()
    foreach ($b in $buckets.Values) {
        $topReason = ''
        $topCount = -1
        # 键按名称排序后再取最大：并列时结果固定，同一份包跑两次的报告才能逐字节对比。
        foreach ($reason in ($b.Reasons.Keys | Sort-Object)) {
            if ($b.Reasons[$reason] -gt $topCount) { $topCount = $b.Reasons[$reason]; $topReason = $reason }
        }
        $result += [pscustomobject]@{
            Process    = $b.Process
            Starts     = $b.Starts
            TopReason  = $topReason
            TopReasonCount = $topCount
        }
    }
    return @($result | Sort-Object -Property @{ Expression = 'Starts'; Descending = $true }, @{ Expression = 'Process'; Descending = $false } | Select-Object -First $Top)
}

function Get-CallBreakdown {
    <# calls.csv 按指定键聚合：调用次数（count 求和）、行数、占比。 #>
    param(
        [Parameter(Mandatory = $true)]$Export,
        [Parameter(Mandatory = $true)][ValidateSet('process', 'method', 'interface', 'thread', 'state')][string]$By,
        [Parameter(Mandatory = $true)]$Config,
        [int]$Top = 15
    )

    $rows = $Export.Calls
    if ($rows.Count -eq 0) { return @() }

    $total = 0
    foreach ($row in $rows) { $total += [int]$row.count }
    if ($total -eq 0) { return @() }

    $groups = $rows | Group-Object -Property $By
    $result = @()
    foreach ($group in $groups) {
        $sum = 0
        foreach ($row in $group.Group) { $sum += [int]$row.count }
        $key = "$($group.Name)"
        $result += [pscustomobject]@{
            Key      = $key
            Label    = $key
            Family   = if ($By -eq 'process') { ConvertTo-Family -Name $key -Config $Config } else { '' }
            Calls    = $sum
            Rows     = $group.Count
            Share    = [Math]::Round(100.0 * $sum / $total, 1)
        }
    }
    return @($result | Sort-Object -Property @{ Expression = 'Calls'; Descending = $true }, @{ Expression = 'Key'; Descending = $false } | Select-Object -First $Top)
}

function Get-AccessBreakdown {
    <# accesses.csv 按 op 类别聚合，并给出允许/被拒的拆分。 #>
    param(
        [Parameter(Mandatory = $true)]$Export,
        [Parameter(Mandatory = $true)]$Config,
        [int]$Top = 15
    )

    $rows = $Export.Accesses
    if ($rows.Count -eq 0) { return @() }

    $buckets = @{}
    foreach ($row in $rows) {
        $cat = Resolve-OpCategory -Op $row.op -Config $Config
        $name = $cat.Name
        if (-not $buckets.ContainsKey($name)) {
            $buckets[$name] = [pscustomobject]@{
                Category  = $name
                Sensitive = $cat.Sensitive
                Rows      = 0
                Calls     = 0
                Allowed   = 0
                Refused   = 0
            }
        }
        $b = $buckets[$name]
        $b.Rows += 1
        $b.Calls += [int]$row.count
        if ((Resolve-ResultGroup -Result $row.result -Config $Config) -eq 'Allowed') { $b.Allowed += [int]$row.count } else { $b.Refused += [int]$row.count }
    }

    return @($buckets.Values | Sort-Object -Property @{ Expression = 'Calls'; Descending = $true }, @{ Expression = 'Category'; Descending = $false } | Select-Object -First $Top)
}

function Get-FamilyBreakdown {
    <# 把调用与访问都归到家族，给出家族维度的对照表。 #>
    param(
        [Parameter(Mandatory = $true)]$Export,
        [Parameter(Mandatory = $true)]$Config
    )

    $table = @{}
    foreach ($row in $Export.Calls) {
        $family = ConvertTo-Family -Name "$($row.process)" -Config $Config
        if (-not $table.ContainsKey($family)) { $table[$family] = [pscustomobject]@{ Family = $family; Calls = 0; Accesses = 0 } }
        $table[$family].Calls += [int]$row.count
    }
    foreach ($row in $Export.Accesses) {
        $family = ConvertTo-Family -Name "$($row.package)" -Config $Config
        if (-not $table.ContainsKey($family)) { $table[$family] = [pscustomobject]@{ Family = $family; Calls = 0; Accesses = 0 } }
        $table[$family].Accesses += [int]$row.count
    }
    return @($table.Values | Sort-Object -Property @{ Expression = 'Calls'; Descending = $true }, @{ Expression = 'Family'; Descending = $false })
}

function Get-ProcessCallTotals {
    <#
        按「包名基名」合计调用次数：com.tencent.mm:push 归到 com.tencent.mm。
        开关是按包走的，所以「已知行为特征」和「可动作性」都该用这张表——
        否则前者按 Top N 进程表匹配、后者按全量合计，同一份 KnownPollers 会出现两个口径。
    #>
    param([Parameter(Mandatory = $true)]$Export)

    $totals = @{}
    foreach ($row in $Export.Calls) {
        $name = "$($row.process)"
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        $idx = $name.IndexOf(':')
        if ($idx -gt 0) { $name = $name.Substring(0, $idx) }
        if (-not $totals.ContainsKey($name)) { $totals[$name] = 0 }
        $totals[$name] = $totals[$name] + [int]$row.count
    }
    return $totals
}

function Get-PollingCandidates {
    <# 识别「稳态轮询」：同一进程 + 同一接口方法，频率达到阈值即入榜，并给出间隔中位数与前后台分布。 #>
    param(
        [Parameter(Mandatory = $true)]$Export,
        [Parameter(Mandatory = $true)]$Config,
        [ValidateSet('span', 'covered')][string]$Basis = 'span'
    )

    $rows = $Export.Calls
    if ($rows.Count -eq 0) { return @() }

    $window = Get-ObservationRange -Export $Export
    $minutes = $window.Minutes
    # 覆盖分钟（sessions.csv）比记录跨度小：关屏/中断那段没数据。按覆盖算频率更高、更接近"运行时有多吵"。
    if ($Basis -eq 'covered' -and $window.CoveredMinutes -gt 0) { $minutes = $window.CoveredMinutes }
    if ($minutes -le 0) { return @() }

    $groups = $rows | Group-Object -Property { "$($_.process)|$($_.interface)|$($_.method)" }
    $result = @()
    foreach ($group in $groups) {
        $sum = 0
        $times = New-Object System.Collections.ArrayList
        $states = @{}
        foreach ($row in $group.Group) {
            $sum += [int]$row.count
            [void]$times.Add([datetime]::Parse($row.time))
            $s = "$($row.state)"
            if (-not $states.ContainsKey($s)) { $states[$s] = 0 }
            $states[$s] = $states[$s] + [int]$row.count
        }
        $rate = $sum / $minutes
        if ($rate -lt [double]$Config.Settings.PollingMinRatePerMin) { continue }

        $sorted = $times | Sort-Object
        $diffs = @()
        for ($i = 1; $i -lt $sorted.Count; $i++) { $diffs += ($sorted[$i] - $sorted[$i - 1]).TotalSeconds }

        $first = $group.Group[0]
        $bgSum = 0
        foreach ($key in $states.Keys) {
            if ($key -eq 'bg' -or $key -eq 'cch' -or $key -eq 'gone') { $bgSum += $states[$key] }
        }

        $result += [pscustomobject]@{
            Process       = "$($first.process)"
            Family        = ConvertTo-Family -Name "$($first.process)" -Config $Config
            Interface     = "$($first.interface)"
            Method        = "$($first.method)"
            Calls         = $sum
            Rows          = $group.Count
            PerMinute     = [Math]::Round($rate, 2)
            MedianGapSec  = if ($diffs.Count -gt 0) { [Math]::Round((Get-Median -Values $diffs), 1) } else { 0 }
            BackgroundPct = if ($sum -gt 0) { [Math]::Round(100.0 * $bgSum / $sum, 1) } else { 0 }
        }
    }
    return @($result | Sort-Object -Property @{ Expression = 'Calls'; Descending = $true }, @{ Expression = 'Process'; Descending = $false }, @{ Expression = 'Method'; Descending = $false })
}

function Get-PairedSources {
    <#
        找出「同一方法、时间戳高度重合」的成对来源——它们通常是同一事件的双份取样，不是两个独立轮询。
        判定用较小的那个集合做分母：小集合里的时间戳有 MinMatchRatio 以上也出现在大集合里，就算成对。
        只检查调用量最大的 MaxMethods 个接口，每个接口取前 MaxProcessesPerMethod 个进程，避免组合爆炸。
    #>
    param(
        [Parameter(Mandatory = $true)]$Export,
        [int]$MaxMethods = 8,
        [int]$MaxProcessesPerMethod = 5,
        [int]$MinRows = 20,
        [double]$MinMatchRatio = 0.9
    )

    $rows = $Export.Calls
    if ($rows.Count -eq 0) { return @() }

    $byMethod = $rows | Group-Object -Property { "$($_.interface)|$($_.method)" } | Sort-Object -Property @{ Expression = 'Count'; Descending = $true }, @{ Expression = 'Name'; Descending = $false }
    $output = @()
    $checked = 0
    foreach ($methodGroup in $byMethod) {
        if ($checked -ge $MaxMethods) { break }
        $checked++
        $byProcess = @($methodGroup.Group | Group-Object -Property process | Sort-Object -Property @{ Expression = 'Count'; Descending = $true }, @{ Expression = 'Name'; Descending = $false } | Select-Object -First $MaxProcessesPerMethod)
        if ($byProcess.Count -lt 2) { continue }

        $sets = @{}
        foreach ($proc in $byProcess) {
            $set = @{}
            foreach ($row in $proc.Group) { $set["$($row.time)"] = $true }
            $sets["$($proc.Name)"] = $set
        }

        $names = @($sets.Keys)
        for ($i = 0; $i -lt $names.Count - 1; $i++) {
            for ($j = $i + 1; $j -lt $names.Count; $j++) {
                $aName = $names[$i]
                $bName = $names[$j]
                $aSet = $sets[$aName]
                $bSet = $sets[$bName]
                $denom = [Math]::Min($aSet.Count, $bSet.Count)
                if ($denom -lt $MinRows) { continue }
                $same = 0
                foreach ($t in $aSet.Keys) { if ($bSet.ContainsKey($t)) { $same++ } }
                $ratio = $same / $denom
                if ($ratio -lt $MinMatchRatio) { continue }
                $output += [pscustomobject]@{
                    Method   = $methodGroup.Name
                    ProcessA = $aName
                    ProcessB = $bName
                    Rows     = $denom
                    MatchPct = [Math]::Round(100.0 * $ratio, 1)
                }
            }
        }
    }
    return @($output | Sort-Object -Property @{ Expression = 'Rows'; Descending = $true }, @{ Expression = 'Method'; Descending = $false }, @{ Expression = 'ProcessA'; Descending = $false }, @{ Expression = 'ProcessB'; Descending = $false })
}

function Get-ProcessAccessBreakdown {
    <#
        把访问层挂到调用层的进程上：按 uid 对齐 accesses 的 package 与 calls 的 process。
        给出「谁在问权限、问到了几次、被拒几次、主要在问哪类」——两张表各看各的时候看不出来的东西。
    #>
    param(
        [Parameter(Mandatory = $true)]$Export,
        [Parameter(Mandatory = $true)]$Config,
        [int]$Top = 15
    )

    if ($Export.Accesses.Count -eq 0) { return @() }

    # uid → 进程名列表（同一个 uid 常被多个包共用，例如 android.uid.system=1000）
    $procsByUid = @{}
    foreach ($group in ($Export.Calls | Group-Object -Property uid)) {
        $list = @($group.Group | Group-Object -Property process | Sort-Object -Property @{ Expression = 'Count'; Descending = $true }, @{ Expression = 'Name'; Descending = $false } | ForEach-Object { "$($_.Name)" })
        $procsByUid["$($group.Name)"] = $list
    }

    $buckets = @{}
    foreach ($row in $Export.Accesses) {
        $uid = "$($row.uid)"
        $key = $uid + '|' + "$($row.package)"
        if (-not $buckets.ContainsKey($key)) {
            # 优先找进程名以包名开头的那个；找不到说明这个 uid 被多个包共用，标注出来。
            $process = '(无对应调用)'
            if ($procsByUid.ContainsKey($uid)) {
                $list = @($procsByUid[$uid])
                $own = @($list | Where-Object { $_ -eq "$($row.package)" -or $_ -like ("$($row.package):*") })
                if ($own.Count -gt 0) { $process = $own[0] }
                elseif ($list.Count -gt 0) { $process = $list[0] + '（uid 共用）' }
            }
            $buckets[$key] = [pscustomobject]@{
                Package   = "$($row.package)"
                Uid       = $uid
                Process   = $process
                Allowed   = 0
                Refused   = 0
                Calls     = 0
                CatCounts = @{}
            }
        }
        $b = $buckets[$key]
        $count = [int]$row.count
        $b.Calls += $count
        if ((Resolve-ResultGroup -Result $row.result -Config $Config) -eq 'Allowed') { $b.Allowed += $count } else { $b.Refused += $count }
        $cat = (Resolve-OpCategory -Op $row.op -Config $Config).Name
        if (-not $b.CatCounts.ContainsKey($cat)) { $b.CatCounts[$cat] = 0 }
        $b.CatCounts[$cat] = $b.CatCounts[$cat] + $count
    }

    $result = @()
    foreach ($b in $buckets.Values) {
        $topCat = ''
        $topCatVal = -1
        foreach ($cat in ($b.CatCounts.Keys | Sort-Object)) {
            if ($b.CatCounts[$cat] -gt $topCatVal) { $topCatVal = $b.CatCounts[$cat]; $topCat = $cat }
        }
        $result += [pscustomobject]@{
            Package   = $b.Package
            Process   = $b.Process
            Uid       = $b.Uid
            Allowed   = $b.Allowed
            Refused   = $b.Refused
            Total     = $b.Calls
            RefusePct = if ($b.Calls -gt 0) { [Math]::Round(100.0 * $b.Refused / $b.Calls, 1) } else { 0 }
            TopCategory = $topCat
            TopCategoryCalls = $topCatVal
        }
    }
    return @($result | Sort-Object -Property @{ Expression = 'Total'; Descending = $true }, @{ Expression = 'Package'; Descending = $false } | Select-Object -First $Top)
}

function New-AnalysisReport {
    <# 生成 Markdown 分析报告。 #>
    param(
        [Parameter(Mandatory = $true)]$Export,
        [Parameter(Mandatory = $true)]$Config,
        [string]$OutFile,
        [int]$TopN = 15,
        [int]$PairMinRows = 20,
        [double]$PairMinRatio = 0.9,
        [string[]]$ExtraBy = @(),
        [ValidateSet('span', 'covered')][string]$RateBasis = 'span',
        [switch]$Advise
    )

    $range = Get-ObservationRange -Export $Export
    $totalCalls = 0
    foreach ($row in $Export.Calls) { $totalCalls += [int]$row.count }
    $totalAccess = 0
    foreach ($row in $Export.Accesses) { $totalAccess += [int]$row.count }
    $totalConn = 0
    foreach ($row in $Export.Connections) {
        # connections.csv 没有 count 字段，连接数是 sockets；兼容两种写法。
        if ($row.PSObject.Properties.Name -contains 'sockets') { $totalConn += [int]$row.sockets }
        elseif ($row.PSObject.Properties.Name -contains 'count') { $totalConn += [int]$row.count }
    }

    $sb = New-Object System.Text.StringBuilder
    $sec = 0
    [void]$sb.AppendLine('# 隐私开销与来源分析')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('数据来源：揪咪（Jiumi）导出包 `' + $Export.Directory + '`')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('- 时间范围：`' + $range.FirstTime + '` → `' + $range.LastTime + '`（共 ' + ('{0:N1}' -f $range.Minutes) + ' 分钟）')
    if ($range.SessionCount -gt 0 -and $range.CoveredMinutes -gt 0) {
        $coverBasis = '默认按上面的记录跨度算频率，不是按覆盖分钟数'
        if ($RateBasis -eq 'covered') { $coverBasis = '频率按覆盖分钟算（-RateBasis covered），与按跨度的历史报告不可直接比' }
        [void]$sb.AppendLine('- 监测覆盖：' + ('{0:N1}' -f $range.CoveredMinutes) + ' 分钟 / ' + $range.SessionCount + ' 个会话 / ' + $range.Interruptions + ' 次中断（sessions.csv）。' + $coverBasis + '。')
    }
    [void]$sb.AppendLine('- 记录规模：调用 ' + (Format-Number $totalCalls) + ' 次 / ' + (Format-Number $Export.Calls.Count) + ' 行；权限访问 ' + (Format-Number $totalAccess) + ' 次 / ' + (Format-Number $Export.Accesses.Count) + ' 行；网络连接 ' + (Format-Number $totalConn) + ' 个（sockets 求和） / ' + (Format-Number $Export.Connections.Count) + ' 行')
    [void]$sb.AppendLine('')

    # ── 进程榜 ──
    $sec++
    [void]$sb.AppendLine("## $sec. 调用量 Top 进程")
    [void]$sb.AppendLine('')
    $procRows = @()
    foreach ($item in (Get-CallBreakdown -Export $Export -By process -Config $Config -Top $TopN)) {
        $procRows += [pscustomobject]@{
            进程   = $item.Label
            家族   = $item.Family
            调用   = (Format-Number $item.Calls)
            占比   = "$($item.Share) %"
            行数   = $item.Rows
        }
    }
    $cols = [ordered]@{ '进程' = '进程'; '家族' = '家族'; '调用次数' = '调用'; '占比' = '占比'; '行数' = '行数' }
    [void]$sb.AppendLine((New-MarkdownTable -Rows $procRows -Columns $cols))
    [void]$sb.AppendLine('')

    # ── 敏感访问 ──
    $sec++
    [void]$sb.AppendLine("## $sec. 权限访问（按 op 类别）")
    [void]$sb.AppendLine('')
    $accessRows = @()
    foreach ($item in (Get-AccessBreakdown -Export $Export -Config $Config -Top $TopN)) {
        $accessRows += [pscustomobject]@{
            类别    = $item.Category
            敏感    = if ($item.Sensitive) { '是' } else { '否' }
            次数    = (Format-Number $item.Calls)
            允许    = (Format-Number $item.Allowed)
            被拒    = (Format-Number $item.Refused)
            行数    = $item.Rows
        }
    }
    $cols = [ordered]@{ '类别' = '类别'; '敏感' = '敏感'; '次数' = '次数'; '允许' = '允许'; '被拒/受限' = '被拒'; '行数' = '行数' }
    [void]$sb.AppendLine((New-MarkdownTable -Rows $accessRows -Columns $cols))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('> ' + (Format-ResultLegend -Config $Config))
    [void]$sb.AppendLine('')

    # ── 进程 × 权限（按 uid 把访问层挂到调用层） ──
    $accessByProcess = @(Get-ProcessAccessBreakdown -Export $Export -Config $Config -Top $TopN)
    if ($accessByProcess.Count -gt 0) {
        $sec++
        [void]$sb.AppendLine("## $sec. 进程 × 权限访问（按 uid 对齐）")
        [void]$sb.AppendLine('')
        $procAccessRows = @()
        foreach ($item in $accessByProcess) {
            $procAccessRows += [pscustomobject]@{
                包名   = $item.Package
                进程   = $item.Process
                允许   = (Format-Number $item.Allowed)
                被拒   = (Format-Number $item.Refused)
                被拒占比 = "$(Format-Rate $item.RefusePct) %"
                主要类别 = ($item.TopCategory + '（' + (Format-Number $item.TopCategoryCalls) + '）')
            }
        }
        $cols = [ordered]@{ '包名' = '包名'; '进程' = '进程'; '允许' = '允许'; '被拒' = '被拒'; '被拒占比' = '被拒占比'; '主要类别' = '主要类别' }
        [void]$sb.AppendLine((New-MarkdownTable -Rows $procAccessRows -Columns $cols))
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('> 对齐键是 `uid`：`accesses.csv` 只有包名，`calls.csv` 只有进程名，uid 是两边唯一共有的标识。`（uid 共用）` 表示该 uid 上有多个包（如 `android.uid.system`），进程列只是该 uid 调用最多的那个，不代表这行就是它干的；`(无对应调用)` 表示调用层没有该 uid 的记录。')
        [void]$sb.AppendLine('')
    }

    # ── 家族对照 ──
    $sec++
    [void]$sb.AppendLine("## $sec. 家族维度")
    [void]$sb.AppendLine('')
    $familyRows = @()
    foreach ($item in (Get-FamilyBreakdown -Export $Export -Config $Config)) {
        $familyRows += [pscustomobject]@{
            家族   = $item.Family
            调用   = (Format-Number $item.Calls)
            访问   = (Format-Number $item.Accesses)
        }
    }
    $cols = [ordered]@{ '家族' = '家族'; '调用次数' = '调用'; '访问次数' = '访问' }
    [void]$sb.AppendLine((New-MarkdownTable -Rows $familyRows -Columns $cols))
    [void]$sb.AppendLine('')

    # ── 稳态轮询 ──
    $sec++
    [void]$sb.AppendLine("## $sec. 稳态轮询榜")
    [void]$sb.AppendLine('')
    $polling = Get-PollingCandidates -Export $Export -Config $Config -Basis $RateBasis
    $pollRows = @()
    foreach ($item in ($polling | Select-Object -First $TopN)) {
        $pollRows += [pscustomobject]@{
            进程   = $item.Process
            接口   = ($item.Interface + '.' + $item.Method)
            频率   = "$(Format-Rate $item.PerMinute) 次/分"
            间隔   = "$(Format-Rate $item.MedianGapSec) s"
            后台占比 = "$($item.BackgroundPct) %"
        }
    }
    if ($pollRows.Count -eq 0) {
        [void]$sb.AppendLine('_没有来源达到轮询阈值（' + $Config.Settings.PollingMinRatePerMin + ' 次/分）。_')
    } else {
        $cols = [ordered]@{ '进程' = '进程'; '接口方法' = '接口'; '频率' = '频率'; '间隔中位数' = '间隔'; '后台占比' = '后台占比' }
        [void]$sb.AppendLine((New-MarkdownTable -Rows $pollRows -Columns $cols))
    }
    [void]$sb.AppendLine('')
    $basisText = if ($RateBasis -eq 'covered') { '监测覆盖分钟（sessions.csv）' } else { '记录首尾跨度' }
    [void]$sb.AppendLine('> 频率 = 调用次数 ÷ ' + $basisText + '；间隔中位数为相邻两行时间差的中位数。轮询榜只表示「有规律地重复」，不等于「有危害」。换口径会让历史报告不可比，比较时先确认两边的口径。')
    [void]$sb.AppendLine('')

    # ── 成对来源 ──
    $pairs = @(Get-PairedSources -Export $Export -MinRows $PairMinRows -MinMatchRatio $PairMinRatio)
    if ($pairs.Count -gt 0) {
        $sec++
        [void]$sb.AppendLine("## $sec. 成对取样（同一事件的重复记账）")
        [void]$sb.AppendLine('')
        $pairRows = @()
        foreach ($item in $pairs) {
            $pairRows += [pscustomobject]@{
                方法   = $item.Method
                进程A  = $item.ProcessA
                进程B  = $item.ProcessB
                一致率 = "$($item.MatchPct) %"
                行数   = $item.Rows
            }
        }
        $cols = [ordered]@{ '接口方法' = '方法'; '进程 A' = '进程A'; '进程 B' = '进程B'; '时间戳一致率' = '一致率'; '比对行数' = '行数' }
        [void]$sb.AppendLine((New-MarkdownTable -Rows $pairRows -Columns $cols))
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('> 判定：以较小的那个时间戳集合为分母，重合 ≥ ' + [Math]::Round(100.0 * $PairMinRatio, 0) + ' % 且样本 ≥ ' + $PairMinRows + ' 行。只检查调用量最大的几个接口，没进榜不代表没有成对来源。')
        [void]$sb.AppendLine('')
    }

    # ── 域名查询 ──
    $dnsRows = @(Get-DnsBreakdown -Export $Export -Top $TopN)
    if ($dnsRows.Count -gt 0) {
        $sec++
        [void]$sb.AppendLine("## $sec. 域名查询（raw/dns.csv）")
        [void]$sb.AppendLine('')
        $dnsTable = @()
        foreach ($item in $dnsRows) {
            $dnsTable += [pscustomobject]@{
                域名   = $item.Domain
                应用   = $item.Package
                查询次数 = (Format-Number $item.Lookups)
            }
        }
        $cols = [ordered]@{ '域名' = '域名'; '应用' = '应用'; '查询次数' = '查询次数' }
        [void]$sb.AppendLine((New-MarkdownTable -Rows $dnsTable -Columns $cols))
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('> 来自本地转发器看到的查询，私有 DNS / DoH 会绕过它——这里为空不代表没联网。')
        [void]$sb.AppendLine('')
    }

    # ── 进程拉起 ──
    $startRows = @(Get-ProcessStartBreakdown -Export $Export -Top $TopN)
    if ($startRows.Count -gt 0) {
        $sec++
        [void]$sb.AppendLine("## $sec. 进程拉起（raw/process_starts.csv）")
        [void]$sb.AppendLine('')
        $startTable = @()
        foreach ($item in $startRows) {
            $startTable += [pscustomobject]@{
                进程   = $item.Process
                拉起次数 = (Format-Number $item.Starts)
                主要原因 = ($item.TopReason + '（' + (Format-Number $item.TopReasonCount) + '）')
            }
        }
        $cols = [ordered]@{ '进程' = '进程'; '拉起次数' = '拉起次数'; '主要原因' = '主要原因' }
        [void]$sb.AppendLine((New-MarkdownTable -Rows $startTable -Columns $cols))
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('> 拉起原因是系统给的（broadcast / content provider / started-service 等），不是应用自述。冷启动次数多的应用，改后台策略的收益最大。')
        [void]$sb.AppendLine('')
    }

    # ── 监测启停 ──
    $eventRows = @()
    if ($Export.PSObject.Properties.Name -contains 'MonitorEvents') { $eventRows = @($Export.MonitorEvents) }
    if ($eventRows.Count -gt 0) {
        $byState = @{}
        $byReason = @{}
        foreach ($e in $eventRows) {
            $st = "$($e.state)"
            if ([string]::IsNullOrWhiteSpace($st)) { $st = '未知' }
            if (-not $byState.ContainsKey($st)) { $byState[$st] = 0 }
            $byState[$st] = $byState[$st] + 1
            $rs = "$($e.reason)"
            if ([string]::IsNullOrWhiteSpace($rs)) { $rs = '未给原因' }
            if (-not $byReason.ContainsKey($rs)) { $byReason[$rs] = 0 }
            $byReason[$rs] = $byReason[$rs] + 1
        }
        $sec++
        [void]$sb.AppendLine("## $sec. 监测启停（raw/monitor_events.csv）")
        [void]$sb.AppendLine('')
        $stateTable = @()
        foreach ($k in ($byState.Keys | Sort-Object)) {
            $stateTable += [pscustomobject]@{ 事件 = $k; 次数 = (Format-Number $byState[$k]) }
        }
        $cols = [ordered]@{ '事件' = '事件'; '次数' = '次数' }
        [void]$sb.AppendLine((New-MarkdownTable -Rows $stateTable -Columns $cols))
        [void]$sb.AppendLine('')
        $reasonTable = @()
        foreach ($k in ($byReason.Keys | Sort-Object { $byReason[$_] } -Descending | Select-Object -First 5)) {
            $reasonTable += [pscustomobject]@{ 原因 = $k; 次数 = (Format-Number $byReason[$k]) }
        }
        $cols = [ordered]@{ '原因' = '原因'; '次数' = '次数' }
        [void]$sb.AppendLine((New-MarkdownTable -Rows $reasonTable -Columns $cols))
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('> 这一节只解释「数据为什么断」，不产生结论：`stop` 前后的样本不可比，做 A/B 时窗口要避开中断点。')
        [void]$sb.AppendLine('')
    }

    # ── 重点关注方法 ──
    $sec++
    [void]$sb.AppendLine("## $sec. 重点关注接口")
    [void]$sb.AppendLine('')
    # 按 interface.method 聚合一次，WatchMethods 里写全名就精确比，只写接口名就合并该接口所有方法。
    $watchStats = @{}
    foreach ($row in $Export.Calls) {
        $full = "$($row.interface).$($row.method)"
        if (-not $watchStats.ContainsKey($full)) { $watchStats[$full] = 0 }
        $watchStats[$full] = $watchStats[$full] + [int]$row.count
    }
    $methodRows = @()
    foreach ($watch in $Config.Categories.WatchMethods) {
        $key = "$($watch.Key)".Trim()
        if ([string]::IsNullOrWhiteSpace($key)) { continue }
        $sum = 0
        $matched = @()
        foreach ($name in $watchStats.Keys) {
            $hit = if ($key.Contains('.')) { $name -eq $key } else { $name.StartsWith($key + '.', [System.StringComparison]::OrdinalIgnoreCase) }
            if ($hit) { $sum += $watchStats[$name]; $matched += $name }
        }
        if ($sum -eq 0) { continue }
        $methodRows += [pscustomobject]@{
            关注点 = $watch.Name
            接口   = (@($matched | Sort-Object) -join '、')
            调用   = (Format-Number $sum)
            占比   = "$(Format-Rate ([Math]::Round(100.0 * $sum / $totalCalls, 1))) %"
        }
    }
    if ($methodRows.Count -gt 0) {
        $cols = [ordered]@{ '关注点' = '关注点'; '接口方法' = '接口'; '调用次数' = '调用'; '占比' = '占比' }
        [void]$sb.AppendLine((New-MarkdownTable -Rows $methodRows -Columns $cols))
        [void]$sb.AppendLine('')
    } else {
        [void]$sb.AppendLine('_categories.psd1 的 WatchMethods 在本包数据里一条都没命中。_')
        [void]$sb.AppendLine('')
    }

    # ── 已知行为特征（按基名全量统计，不受 -TopN 影响） ──
    $callTotals = Get-ProcessCallTotals -Export $Export
    $hits = @()
    foreach ($known in $Config.Categories.KnownPollers) {
        $base = "$($known.Process)"
        if (-not $callTotals.ContainsKey($base)) { continue }
        if ($callTotals[$base] -le 0) { continue }
        $hits += [pscustomobject]@{ Process = $base; Calls = $callTotals[$base]; Note = "$($known.Note)" }
    }
    if ($hits.Count -gt 0) {
        $sec++
        [void]$sb.AppendLine("## $sec. 已知行为特征")
        [void]$sb.AppendLine('')
        foreach ($hit in @($hits | Sort-Object -Property @{ Expression = 'Calls'; Descending = $true }, @{ Expression = 'Process'; Descending = $false })) {
            [void]$sb.AppendLine('- **' + $hit.Process + '**（基名合计 ' + (Format-Number $hit.Calls) + ' 次）：' + $hit.Note)
        }
        [void]$sb.AppendLine('')
    }

    # 建议段：只在明确要求时输出，且只对配置里写死了「已知可动作性」的进程开口。
    if ($Advise) {
        # 与「已知行为特征」共用 $callTotals（基名合计），两处数字不会互相打架。
        $adviceRows = @()
        foreach ($known in $Config.Categories.KnownPollers) {
            $base = "$($known.Process)"
            if (-not $callTotals.ContainsKey($base)) { continue }
            if ($callTotals[$base] -le 0) { continue }
            $action = ''
            if ($known.ContainsKey('Action')) { $action = "$($known.Action)" }
            if ([string]::IsNullOrWhiteSpace($action)) { $action = '暂无已验证的动作' }
            $adviceRows += [pscustomobject]@{
                进程   = $base
                调用   = (Format-Number $callTotals[$base])
                可动作性 = $action
            }
        }
        if ($adviceRows.Count -gt 0) {
            $sec++
            [void]$sb.AppendLine("## $sec. 可动作性（只列已知进程）")
            [void]$sb.AppendLine('')
            $cols = [ordered]@{ '进程' = '进程'; '调用次数' = '调用'; '可动作性' = '可动作性' }
            [void]$sb.AppendLine((New-MarkdownTable -Rows $adviceRows -Columns $cols))
            [void]$sb.AppendLine('')
            [void]$sb.AppendLine('> 只覆盖 `categories.psd1` 的 KnownPollers，不推断未知进程。动作都要回读确认（见 docs/ColorOS-权限边界.md）。')
            [void]$sb.AppendLine('')
        }
    }

    # 额外维度（-ExtraBy interface / thread / state）
    foreach ($by in @($ExtraBy)) {
        if ([string]::IsNullOrWhiteSpace($by)) { continue }
        $extraRows = @()
        foreach ($item in (Get-CallBreakdown -Export $Export -By $by -Config $Config -Top $TopN)) {
            $extraRows += [pscustomobject]@{
                键值   = $item.Label
                调用   = (Format-Number $item.Calls)
                占比   = "$(Format-Rate $item.Share) %"
                行数   = $item.Rows
            }
        }
        if ($extraRows.Count -eq 0) { continue }
        $sec++
        [void]$sb.AppendLine("## $sec. 调用维度：$by")
        [void]$sb.AppendLine('')
        $cols = [ordered]@{ $by = '键值'; '调用次数' = '调用'; '占比' = '占比'; '行数' = '行数' }
        [void]$sb.AppendLine((New-MarkdownTable -Rows $extraRows -Columns $cols))
        [void]$sb.AppendLine('')
    }

    $text = $sb.ToString()
    if ($OutFile) {
        $dir = Split-Path -Parent $OutFile
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $utf8 = New-Object System.Text.UTF8Encoding($true)
        [System.IO.File]::WriteAllText($OutFile, $text, $utf8)
        Write-LabNote ("报告已写入 " + $OutFile)
    }
    return $text
}