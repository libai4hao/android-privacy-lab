#Requires -Version 5.1
<#
.SYNOPSIS
    统计口径：四层数据归属（调用 / 访问 / 连接 / 域名）、轮询榜、成对识别、字节量与代理标签。
.NOTES
    只算数、不渲染。报告长什么样由 report.ps1 决定，两者分开是为了能单独改其中一边。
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
        $minutes = ((ConvertTo-LabDateTime $last) - (ConvertTo-LabDateTime $first)).TotalMinutes
    }

    $covered = 0
    $interruptions = 0.0
    $sessionCount = 0

    # 裁过窗口时按会话与窗口的重叠算覆盖，不能直接拿整表的 covered_minutes 相加（那是全包口径）。
    $winStart = $null
    $winEnd = $null
    if ($Export.PSObject.Properties.Name -contains 'WindowStart' -and $Export.WindowStart) { $winStart = ConvertTo-LabDateTime $Export.WindowStart }
    if ($Export.PSObject.Properties.Name -contains 'WindowEnd' -and $Export.WindowEnd) { $winEnd = ConvertTo-LabDateTime $Export.WindowEnd }

    $sessionRows = @()
    if ($Export.PSObject.Properties.Name -contains 'Sessions') { $sessionRows = @($Export.Sessions) }
    foreach ($row in $sessionRows) {
        $rowCovered = 0
        if ($row.PSObject.Properties.Name -contains 'covered_minutes' -and "$($row.covered_minutes)" -ne '') { $rowCovered = [double]$row.covered_minutes }
        $rowInter = 0
        if ($row.PSObject.Properties.Name -contains 'interruptions' -and "$($row.interruptions)" -ne '') { $rowInter = [int]$row.interruptions }

        if ($winStart -or $winEnd) {
            # 有窗口就按重叠比例折算。会话的 end 为空表示还在进行中，用最后一条记录的时间兜底；
            # 老导出包没有 end 列时同样走这条兜底（可选列，不做表头强制校验）。
            $hasStart = ($row.PSObject.Properties.Name -contains 'start')
            $hasEnd = ($row.PSObject.Properties.Name -contains 'end')
            $sStart = $null
            $sEnd = $null
            if ($hasStart -and "$($row.start)") { $sStart = ConvertTo-LabDateTime "$($row.start)" }
            if ($hasEnd -and "$($row.end)") { $sEnd = ConvertTo-LabDateTime "$($row.end)" }
            if (-not $sStart) { if ($winStart) { $sStart = $winStart } elseif ($first) { $sStart = ConvertTo-LabDateTime $first } }
            if (-not $sEnd) { if ($winEnd) { $sEnd = $winEnd } elseif ($last) { $sEnd = ConvertTo-LabDateTime $last } }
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

function Get-PackageByUid {
    <#
        uid → { Package; Shared }。accesses.csv 是唯一同时带 uid 和包名的表，取第一次出现的那个；
        同一个 uid 出现多个不同包名（sharedUserid，如系统应用共用 android.uid.system）时
        Shared = $true，展示层会在包名后加「（uid 共用）」，避免把记录错算到第一个包头上。
    #>
    param([Parameter(Mandatory = $true)]$Export)

    $first = @{}
    $packages = @{}
    foreach ($row in @($Export.Accesses)) {
        $uid = "$($row.uid)"
        if ([string]::IsNullOrWhiteSpace($uid)) { continue }
        $pkg = "$($row.package)"
        if ([string]::IsNullOrWhiteSpace($pkg)) { continue }
        if (-not $first.ContainsKey($uid)) { $first[$uid] = $pkg }
        if (-not $packages.ContainsKey($uid)) { $packages[$uid] = @{} }
        $packages[$uid][$pkg] = $true
    }
    $map = @{}
    foreach ($uid in $first.Keys) {
        $map[$uid] = [pscustomobject]@{
            Package = $first[$uid]
            Shared  = ($packages[$uid].Count -gt 1)
        }
    }
    return $map
}

function Get-PackageLabelByUid {
    <# 把 uid 翻成展示用包名；uid 不在映射里回退 "uid N"，多个包共用时加「（uid 共用）」后缀。 #>
    param([hashtable]$PackageByUid, [string]$Uid)
    if ($null -eq $PackageByUid -or -not $PackageByUid.ContainsKey($Uid)) { return "uid $Uid" }
    $entry = $PackageByUid[$Uid]
    if ($entry.Shared) { return $entry.Package + '（uid 共用）' }
    return $entry.Package
}

function Get-DnsBreakdown {
    <# dns.csv 按域名聚合（lookups 求和），并把 uid 翻成包名。 #>
    param(
        [Parameter(Mandatory = $true)]$Export,
        [int]$Top = 15
    )

    if ($Export.PSObject.Properties.Name -notcontains 'Dns' -or @($Export.Dns).Count -eq 0) { return @() }

    $pkgByUid = Get-PackageByUid -Export $Export

    $buckets = @{}
    foreach ($row in @($Export.Dns)) {
        $domain = "$($row.domain)"
        if ([string]::IsNullOrWhiteSpace($domain)) { continue }
        $uid = "$($row.uid)"
        $key = $domain + '|' + $uid
        if (-not $buckets.ContainsKey($key)) {
            $buckets[$key] = [pscustomobject]@{
                Domain  = $domain
                Package = Get-PackageLabelByUid -PackageByUid $pkgByUid -Uid $uid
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
        # reason 是可选列（schema 只强制 time/process）：缺列时按空原因计，别在 StrictMode 下抛 PropertyNotFound。
        $reasonText = ''
        if ($row.PSObject.Properties.Name -contains 'reason') { $reasonText = "$($row.reason)" }
        $reason = ($reasonText -split ',')[0].Trim()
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

function Get-ConnectionByteBreakdown {
    <#
        connections.csv 按 uid 聚合收发字节、后台上行与并发 sockets，并把 uid 翻成包名。
        注意口径：这些是每次快照的值，同一个长连接会在相邻快照里重复出现，
        求和只能看「谁的量级大 / 前后有没有降」，不能当流量账单。
    #>
    param(
        [Parameter(Mandatory = $true)]$Export,
        [int]$Top = 15
    )

    if ($Export.PSObject.Properties.Name -notcontains 'Connections' -or @($Export.Connections).Count -eq 0) { return @() }

    $pkgByUid = Get-PackageByUid -Export $Export
    $buckets = @{}
    foreach ($row in @($Export.Connections)) {
        $uid = "$($row.uid)"
        if (-not $buckets.ContainsKey($uid)) {
            $buckets[$uid] = [pscustomobject]@{
                Uid            = $uid
                Package        = Get-PackageLabelByUid -PackageByUid $pkgByUid -Uid $uid
                Sent           = [long]0
                Received       = [long]0
                BackgroundSent = [long]0
                Sockets        = [long]0
                Rows           = 0
            }
        }
        $b = $buckets[$uid]
        $b.Rows += 1
        if ($row.PSObject.Properties.Name -contains 'sent_bytes' -and "$($row.sent_bytes)" -ne '') { $b.Sent += [long]$row.sent_bytes }
        if ($row.PSObject.Properties.Name -contains 'received_bytes' -and "$($row.received_bytes)" -ne '') { $b.Received += [long]$row.received_bytes }
        if ($row.PSObject.Properties.Name -contains 'sent_in_background_bytes' -and "$($row.sent_in_background_bytes)" -ne '') { $b.BackgroundSent += [long]$row.sent_in_background_bytes }
        if ($row.PSObject.Properties.Name -contains 'sockets' -and "$($row.sockets)" -ne '') { $b.Sockets += [long]$row.sockets }
    }

    $result = @()
    foreach ($b in $buckets.Values) {
        $result += [pscustomobject]@{
            Uid            = $b.Uid
            Package        = $b.Package
            Sent           = $b.Sent
            Received       = $b.Received
            Total          = $b.Sent + $b.Received
            BackgroundSent = $b.BackgroundSent
            BackgroundPct  = if ($b.Sent -gt 0) { [Math]::Round(100.0 * $b.BackgroundSent / $b.Sent, 1) } else { 0 }
            Sockets        = $b.Sockets
            Rows           = $b.Rows
        }
    }
    return @($result | Sort-Object -Property @{ Expression = 'Total'; Descending = $true }, @{ Expression = 'Package'; Descending = $false } | Select-Object -First $Top)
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
    # thread 不在表头强制列里（只有 -ExtraBreakdown thread 才用到）：缺列时明确报错，而不是静默产出一行空键。
    if ($rows[0].PSObject.Properties.Name -notcontains $By) {
        throw ("calls.csv 缺少列 $By，无法按 $By 维度统计（-ExtraBreakdown $By 需要该列）。")
    }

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
            [void]$times.Add((ConvertTo-LabDateTime "$($row.time)"))
            $s = "$($row.state)"
            if (-not $states.ContainsKey($s)) { $states[$s] = 0 }
            $states[$s] = $states[$s] + [int]$row.count
        }
        $rate = $sum / $minutes
        if ($rate -lt [double]$Config.Settings.PollingMinRatePerMin) { continue }

        # 只有一个样本时管道会把它拆成标量，.Count 在 StrictMode 下会直接报错，先包成数组。
        $sorted = @($times | Sort-Object)
        # List[double] 而不是 $diffs +=：后者每次扩容都整数组拷贝，几万行的轮询来源会退化成二次方。
        $diffs = New-Object 'System.Collections.Generic.List[double]'
        for ($i = 1; $i -lt $sorted.Count; $i++) { $diffs.Add(($sorted[$i] - $sorted[$i - 1]).TotalSeconds) }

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
            MedianGapSec  = if ($diffs.Count -gt 0) { [Math]::Round((Get-Median -Values $diffs.ToArray()), 1) } else { 0 }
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
        # 0 = 读配置（settings.psd1 的 PairMinRows / PairMinRatio）；显式传正值才覆盖。
        [int]$MinRows = 0,
        [double]$MinMatchRatio = 0,
        $Config
    )

    if (-not $Config) { $Config = Get-LabConfig }
    if ($MinRows -le 0) { $MinRows = [int]$Config.Settings.PairMinRows }
    if ($MinMatchRatio -le 0) { $MinMatchRatio = [double]$Config.Settings.PairMinRatio }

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

        # Hashtable 枚举顺序随进程随机化，先按名称排序，A/B 两列才不会跨次运行互换。
        $names = @($sets.Keys | Sort-Object)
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
                Proxied   = 0
                CatCounts = @{}
                AttributionCounts = @{}
            }
        }
        $b = $buckets[$key]
        $count = [int]$row.count
        $b.Calls += $count
        if ((Resolve-ResultGroup -Result $row.result -Config $Config) -eq 'Allowed') { $b.Allowed += $count } else { $b.Refused += $count }
        $cat = (Resolve-OpCategory -Op $row.op -Config $Config).Name
        if (-not $b.CatCounts.ContainsKey($cat)) { $b.CatCounts[$cat] = 0 }
        $b.CatCounts[$cat] = $b.CatCounts[$cat] + $count

        # proxied / attribution 是可选列（schema 只强制到 result）：老导出包没有这两列时按 0 处理。
        $proxiedText = ''
        if ($row.PSObject.Properties.Name -contains 'proxied') { $proxiedText = "$($row.proxied)" }
        if ($proxiedText -match '^(1|true)$') {
            $b.Proxied += $count
            $attr = ''
            if ($row.PSObject.Properties.Name -contains 'attribution') { $attr = "$($row.attribution)" }
            if (-not [string]::IsNullOrWhiteSpace($attr)) {
                if (-not $b.AttributionCounts.ContainsKey($attr)) { $b.AttributionCounts[$attr] = 0 }
                $b.AttributionCounts[$attr] = $b.AttributionCounts[$attr] + $count
            }
        }
    }

    $result = @()
    foreach ($b in $buckets.Values) {
        $topCat = ''
        $topCatVal = -1
        foreach ($cat in ($b.CatCounts.Keys | Sort-Object)) {
            if ($b.CatCounts[$cat] -gt $topCatVal) { $topCatVal = $b.CatCounts[$cat]; $topCat = $cat }
        }
        # 代理标签取量最大的一条；并列按名称排序，保证同一份包两次跑出同样的表。
        $topAttr = ''
        $topAttrVal = -1
        foreach ($attr in ($b.AttributionCounts.Keys | Sort-Object)) {
            if ($b.AttributionCounts[$attr] -gt $topAttrVal) { $topAttrVal = $b.AttributionCounts[$attr]; $topAttr = $attr }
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
            Proxied   = $b.Proxied
            Attribution = $topAttr
            AttributionCalls = if ($topAttrVal -gt 0) { $topAttrVal } else { 0 }
        }
    }
    return @($result | Sort-Object -Property @{ Expression = 'Total'; Descending = $true }, @{ Expression = 'Package'; Descending = $false } | Select-Object -First $Top)
}
