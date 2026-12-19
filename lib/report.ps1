#Requires -Version 5.1
<#
.SYNOPSIS
    Markdown 报告渲染：把 stats.ps1 算出来的结果拼成报告，不做统计。
.DESCRIPTION
    每个小节一个 Write-* 函数（只往 $Ctx.Sb 里追加自己那段，返回空），
    New-AnalysisReport 只负责准备上下文、按固定顺序调各小节、写文件。
    加一节 = 写一个 Write-* + 在 New-AnalysisReport 里调一行；改一节不用碰其它小节。
.NOTES
    由 bootstrap.ps1 按固定顺序加载（依赖 config / timewin / maps / format / export / stats 各模块）。
#>

Set-StrictMode -Version 2.0

function New-ReportContext {
    <# 渲染上下文：所有 Write-* 共用的入参、预计算总量与输出缓冲区。 #>
    param(
        [Parameter(Mandatory = $true)]$Export,
        [Parameter(Mandatory = $true)]$Config,
        [int]$TopN = 15,
        # 0 = 读配置（settings.psd1 的 PairMinRows / PairMinRatio）；显式传正值才覆盖。
        [int]$PairMinRows = 0,
        [double]$PairMinRatio = 0,
        [string[]]$ExtraBy = @(),
        [string]$RateBasis = 'span',
        [switch]$Advise,
        $DeviceFingerprint
    )

    if ($PairMinRows -le 0) { $PairMinRows = [int]$Config.Settings.PairMinRows }
    if ($PairMinRatio -le 0) { $PairMinRatio = [double]$Config.Settings.PairMinRatio }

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

    return [pscustomobject]@{
        Export            = $Export
        Config            = $Config
        TopN              = $TopN
        PairMinRows       = $PairMinRows
        PairMinRatio      = $PairMinRatio
        ExtraBy           = @($ExtraBy | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
        RateBasis         = $RateBasis
        Advise            = [bool]$Advise
        DeviceFingerprint = $DeviceFingerprint
        Range             = $range
        TotalCalls        = $totalCalls
        TotalAccess       = $totalAccess
        TotalConn         = $totalConn
        Sec               = 0
        Sb                = (New-Object System.Text.StringBuilder)
    }
}

function Get-NextSectionNumber {
    <# 取下一个二级标题编号（1, 2, 3… 跟着实际输出的小节走，数据不支持的小节不占号）。 #>
    param([Parameter(Mandatory = $true)]$Ctx)
    $Ctx.Sec = $Ctx.Sec + 1
    return $Ctx.Sec
}

function Write-ReportHeader {
    param([Parameter(Mandatory = $true)]$Ctx)
    $sb = $Ctx.Sb
    $range = $Ctx.Range
    $RateBasis = $Ctx.RateBasis
    $DeviceFingerprint = $Ctx.DeviceFingerprint

    [void]$sb.AppendLine('# 隐私开销与来源分析')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('数据来源：明迹（Mingji，原揪咪）导出包 `' + $Ctx.Export.Directory + '`')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('- 时间范围：`' + $range.FirstTime + '` → `' + $range.LastTime + '`（共 ' + (Format-Fixed -Value $range.Minutes -Digits 1) + ' 分钟）')
    if ($range.SessionCount -gt 0 -and $range.CoveredMinutes -gt 0) {
        $coverBasis = '默认按上面的记录跨度算频率，不是按覆盖分钟数'
        if ($RateBasis -eq 'covered') { $coverBasis = '频率按覆盖分钟算（-RateBasis covered），与按跨度的历史报告不可直接比' }
        [void]$sb.AppendLine('- 监测覆盖：' + (Format-Fixed -Value $range.CoveredMinutes -Digits 1) + ' 分钟 / ' + $range.SessionCount + ' 个会话 / ' + $range.Interruptions + ' 次中断（sessions.csv）。' + $coverBasis + '。')
    }
    [void]$sb.AppendLine('- 记录规模：调用 ' + (Format-Number $Ctx.TotalCalls) + ' 次 / ' + (Format-Number $Ctx.Export.Calls.Count) + ' 行；权限访问 ' + (Format-Number $Ctx.TotalAccess) + ' 次 / ' + (Format-Number $Ctx.Export.Accesses.Count) + ' 行；网络连接 ' + (Format-Number $Ctx.TotalConn) + ' 个（sockets 求和） / ' + (Format-Number $Ctx.Export.Connections.Count) + ' 行')
    if ($DeviceFingerprint -and "$($DeviceFingerprint.Device)") {
        $fingerprint = '设备：' + $DeviceFingerprint.Device
        if ("$($DeviceFingerprint.AppVersion)") { $fingerprint += ' / 明迹 ' + $DeviceFingerprint.AppVersion }
        [void]$sb.AppendLine('- ' + $fingerprint)
    } else {
        [void]$sb.AppendLine('- 设备：未采集（本次分析没有可用的 adb 连接；跨机型对比前先补上机型与系统版本）')
    }
    [void]$sb.AppendLine('')
}

function Write-TopProcesses {
    param([Parameter(Mandatory = $true)]$Ctx)
    $procRows = @()
    foreach ($item in (Get-CallBreakdown -Export $Ctx.Export -By process -Config $Ctx.Config -Top $Ctx.TopN)) {
        $procRows += [pscustomobject]@{
            进程   = $item.Label
            家族   = $item.Family
            调用   = (Format-Number $item.Calls)
            占比   = ((Format-Plain $item.Share) + ' %')
            行数   = $item.Rows
        }
    }
    if ($procRows.Count -eq 0) { return }
    $sb = $Ctx.Sb
    $sec = Get-NextSectionNumber -Ctx $Ctx
    [void]$sb.AppendLine("## $sec. 调用量 Top 进程")
    [void]$sb.AppendLine('')
    $cols = [ordered]@{ '进程' = '进程'; '家族' = '家族'; '调用次数' = '调用'; '占比' = '占比'; '行数' = '行数' }
    [void]$sb.AppendLine((New-MarkdownTable -Rows $procRows -Columns $cols))
    [void]$sb.AppendLine('')
}

function Write-AccessByCategory {
    param([Parameter(Mandatory = $true)]$Ctx)
    $accessRows = @()
    foreach ($item in (Get-AccessBreakdown -Export $Ctx.Export -Config $Ctx.Config -Top $Ctx.TopN)) {
        $accessRows += [pscustomobject]@{
            类别    = $item.Category
            敏感    = if ($item.Sensitive) { '是' } else { '否' }
            次数    = (Format-Number $item.Calls)
            允许    = (Format-Number $item.Allowed)
            被拒    = (Format-Number $item.Refused)
            行数    = $item.Rows
        }
    }
    if ($accessRows.Count -eq 0) { return }
    $sb = $Ctx.Sb
    $sec = Get-NextSectionNumber -Ctx $Ctx
    [void]$sb.AppendLine("## $sec. 权限访问（按 op 类别）")
    [void]$sb.AppendLine('')
    $cols = [ordered]@{ '类别' = '类别'; '敏感' = '敏感'; '次数' = '次数'; '允许' = '允许'; '被拒/受限' = '被拒'; '行数' = '行数' }
    [void]$sb.AppendLine((New-MarkdownTable -Rows $accessRows -Columns $cols))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('> ' + (Format-ResultLegend -Config $Ctx.Config))
    [void]$sb.AppendLine('')
}

function Write-ProcessAccess {
    param([Parameter(Mandatory = $true)]$Ctx)
    $accessByProcess = @(Get-ProcessAccessBreakdown -Export $Ctx.Export -Config $Ctx.Config -Top $Ctx.TopN)
    if ($accessByProcess.Count -eq 0) { return }
    $sb = $Ctx.Sb
    $sec = Get-NextSectionNumber -Ctx $Ctx
    [void]$sb.AppendLine("## $sec. 进程 × 权限访问（按 uid 对齐）")
    [void]$sb.AppendLine('')
    $procAccessRows = @()
    foreach ($item in $accessByProcess) {
        $proxyText = '—'
        if ($item.Proxied -gt 0) {
            if ($item.Attribution) {
                $proxyText = $item.Attribution + '（' + (Format-Number $item.AttributionCalls) + ' 次 / 共 ' + (Format-Number $item.Proxied) + ' 次代理）'
            } else {
                $proxyText = '代理 ' + (Format-Number $item.Proxied) + ' 次（未给 attribution）'
            }
        }
        $procAccessRows += [pscustomobject]@{
            包名   = $item.Package
            进程   = $item.Process
            允许   = (Format-Number $item.Allowed)
            被拒   = (Format-Number $item.Refused)
            被拒占比 = "$(Format-Rate $item.RefusePct) %"
            主要类别 = ($item.TopCategory + '（' + (Format-Number $item.TopCategoryCalls) + '）')
            代理标签 = $proxyText
        }
    }
    $cols = [ordered]@{ '包名' = '包名'; '进程' = '进程'; '允许' = '允许'; '被拒' = '被拒'; '被拒占比' = '被拒占比'; '主要类别' = '主要类别'; '代理标签' = '代理标签' }
    [void]$sb.AppendLine((New-MarkdownTable -Rows $procAccessRows -Columns $cols))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('> 对齐键是 `uid`：`accesses.csv` 只有包名，`calls.csv` 只有进程名，uid 是两边唯一共有的标识。`（uid 共用）` 表示该 uid 上有多个包（如 `android.uid.system`），进程列只是该 uid 调用最多的那个，不代表这行就是它干的；`(无对应调用)` 表示调用层没有该 uid 的记录。`代理标签` 来自 `proxied=1` 的行：`attribution` 是系统替谁代打的标签，责任仍按 `package` 计。')
    [void]$sb.AppendLine('')
}

function Write-FamilyBreakdown {
    param([Parameter(Mandatory = $true)]$Ctx)
    $familyRows = @()
    foreach ($item in (Get-FamilyBreakdown -Export $Ctx.Export -Config $Ctx.Config)) {
        $familyRows += [pscustomobject]@{
            家族   = $item.Family
            调用   = (Format-Number $item.Calls)
            访问   = (Format-Number $item.Accesses)
        }
    }
    if ($familyRows.Count -eq 0) { return }
    $sb = $Ctx.Sb
    $sec = Get-NextSectionNumber -Ctx $Ctx
    [void]$sb.AppendLine("## $sec. 家族维度")
    [void]$sb.AppendLine('')
    $cols = [ordered]@{ '家族' = '家族'; '调用次数' = '调用'; '访问次数' = '访问' }
    [void]$sb.AppendLine((New-MarkdownTable -Rows $familyRows -Columns $cols))
    [void]$sb.AppendLine('')
}

function Write-Polling {
    param([Parameter(Mandatory = $true)]$Ctx)
    $sb = $Ctx.Sb
    $sec = Get-NextSectionNumber -Ctx $Ctx
    [void]$sb.AppendLine("## $sec. 稳态轮询榜")
    [void]$sb.AppendLine('')
    $polling = Get-PollingCandidates -Export $Ctx.Export -Config $Ctx.Config -Basis $Ctx.RateBasis
    $pollRows = @()
    foreach ($item in ($polling | Select-Object -First $Ctx.TopN)) {
        $pollRows += [pscustomobject]@{
            进程   = $item.Process
            接口   = ($item.Interface + '.' + $item.Method)
            频率   = "$(Format-Rate $item.PerMinute) 次/分"
            间隔   = "$(Format-Rate $item.MedianGapSec) s"
            后台占比 = ((Format-Plain $item.BackgroundPct) + ' %')
        }
    }
    if ($pollRows.Count -eq 0) {
        [void]$sb.AppendLine('_没有来源达到轮询阈值（' + (Format-Plain $Ctx.Config.Settings.PollingMinRatePerMin) + ' 次/分）。_')
    } else {
        $cols = [ordered]@{ '进程' = '进程'; '接口方法' = '接口'; '频率' = '频率'; '间隔中位数' = '间隔'; '后台占比' = '后台占比' }
        [void]$sb.AppendLine((New-MarkdownTable -Rows $pollRows -Columns $cols))
    }
    [void]$sb.AppendLine('')
    # covered 口径在覆盖分钟为 0 / 无 sessions.csv 时会退回 span，脚注按实际生效的分母写，别写反。
    $effectiveBasis = $Ctx.RateBasis
    if ($effectiveBasis -eq 'covered' -and $Ctx.Range.CoveredMinutes -le 0) { $effectiveBasis = 'span' }
    $basisText = if ($effectiveBasis -eq 'covered') { '监测覆盖分钟（sessions.csv）' } else { '记录首尾跨度' }
    [void]$sb.AppendLine('> 频率 = 调用次数 ÷ ' + $basisText + '；间隔中位数为相邻两行时间差的中位数。轮询榜只表示「有规律地重复」，不等于「有危害」。换口径会让历史报告不可比，比较时先确认两边的口径。')
    [void]$sb.AppendLine('')
}

function Write-PairedSources {
    param([Parameter(Mandatory = $true)]$Ctx)
    $pairs = @(Get-PairedSources -Export $Ctx.Export -MinRows $Ctx.PairMinRows -MinMatchRatio $Ctx.PairMinRatio -Config $Ctx.Config)
    if ($pairs.Count -eq 0) { return }
    $sb = $Ctx.Sb
    $sec = Get-NextSectionNumber -Ctx $Ctx
    [void]$sb.AppendLine("## $sec. 成对取样（同一事件的重复记账）")
    [void]$sb.AppendLine('')
    $pairRows = @()
    foreach ($item in $pairs) {
        $pairRows += [pscustomobject]@{
            方法   = $item.Method
            进程A  = $item.ProcessA
            进程B  = $item.ProcessB
            一致率 = ((Format-Plain $item.MatchPct) + ' %')
            行数   = $item.Rows
        }
    }
    $cols = [ordered]@{ '接口方法' = '方法'; '进程 A' = '进程A'; '进程 B' = '进程B'; '时间戳一致率' = '一致率'; '比对行数' = '行数' }
    [void]$sb.AppendLine((New-MarkdownTable -Rows $pairRows -Columns $cols))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('> 判定：以较小的那个时间戳集合为分母，重合 ≥ ' + [Math]::Round(100.0 * $Ctx.PairMinRatio, 0) + ' % 且样本 ≥ ' + $Ctx.PairMinRows + ' 行。只检查调用量最大的几个接口，没进榜不代表没有成对来源。')
    [void]$sb.AppendLine('')
}

function Write-ConnectionBytes {
    param([Parameter(Mandatory = $true)]$Ctx)
    $byteRows = @(Get-ConnectionByteBreakdown -Export $Ctx.Export -Top $Ctx.TopN)
    if ($byteRows.Count -eq 0) { return }
    $sb = $Ctx.Sb
    $sec = Get-NextSectionNumber -Ctx $Ctx
    [void]$sb.AppendLine("## $sec. 网络连接（按字节，raw/connections.csv）")
    [void]$sb.AppendLine('')
    $byteTable = @()
    foreach ($item in $byteRows) {
        $byteTable += [pscustomobject]@{
            应用     = $item.Package
            上行     = (Format-Bytes $item.Sent)
            下行     = (Format-Bytes $item.Received)
            后台上行 = ((Format-Bytes $item.BackgroundSent) + '（' + (Format-Plain $item.BackgroundPct) + ' %）')
            socket数 = (Format-Number $item.Sockets)
        }
    }
    $cols = [ordered]@{ '应用' = '应用'; '上行' = '上行'; '下行' = '下行'; '其中后台上行' = '后台上行'; '并发 socket 数' = 'socket数' }
    [void]$sb.AppendLine((New-MarkdownTable -Rows $byteTable -Columns $cols))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('> 这些数字是 `connections.csv` 每次快照的累加：同一个长连接会在相邻快照里重复出现，只能看量级和前后对照，不能当流量账单。`后台上行` 是 `sent_in_background_bytes` 的合计，用来区分「连着」和「在后台还往上发」。')
    [void]$sb.AppendLine('')
}

function Write-DnsQueries {
    param([Parameter(Mandatory = $true)]$Ctx)
    $dnsRows = @(Get-DnsBreakdown -Export $Ctx.Export -Top $Ctx.TopN)
    if ($dnsRows.Count -eq 0) { return }
    $sb = $Ctx.Sb
    $sec = Get-NextSectionNumber -Ctx $Ctx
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

function Write-ProcessStarts {
    param([Parameter(Mandatory = $true)]$Ctx)
    $startRows = @(Get-ProcessStartBreakdown -Export $Ctx.Export -Top $Ctx.TopN)
    if ($startRows.Count -eq 0) { return }
    $sb = $Ctx.Sb
    $sec = Get-NextSectionNumber -Ctx $Ctx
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

function Write-MonitorEvents {
    param([Parameter(Mandatory = $true)]$Ctx)
    $eventRows = @()
    if ($Ctx.Export.PSObject.Properties.Name -contains 'MonitorEvents') { $eventRows = @($Ctx.Export.MonitorEvents) }
    if ($eventRows.Count -eq 0) { return }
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
    $sb = $Ctx.Sb
    $sec = Get-NextSectionNumber -Ctx $Ctx
    [void]$sb.AppendLine("## $sec. 监测启停（raw/monitor_events.csv）")
    [void]$sb.AppendLine('')
    $stateTable = @()
    foreach ($k in ($byState.Keys | Sort-Object)) {
        $stateTable += [pscustomobject]@{ 事件 = $k; 次数 = (Format-Number $byState[$k]) }
    }
    $cols = [ordered]@{ '事件' = '事件'; '次数' = '次数' }
    [void]$sb.AppendLine((New-MarkdownTable -Rows $stateTable -Columns $cols))
    [void]$sb.AppendLine('')
    # 并列时按原因名排序：Hashtable 的枚举顺序受进程随机化的字符串哈希影响，不排就不能复现。
    $topReasons = @($byReason.Keys | ForEach-Object { [pscustomobject]@{ Reason = $_; Count = $byReason[$_] } } |
        Sort-Object -Property @{ Expression = 'Count'; Descending = $true }, @{ Expression = 'Reason'; Descending = $false } |
        Select-Object -First 5)
    $reasonTable = @()
    foreach ($entry in $topReasons) {
        $reasonTable += [pscustomobject]@{ 原因 = $entry.Reason; 次数 = (Format-Number $entry.Count) }
    }
    $cols = [ordered]@{ '原因' = '原因'; '次数' = '次数' }
    [void]$sb.AppendLine((New-MarkdownTable -Rows $reasonTable -Columns $cols))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('> 这一节只解释「数据为什么断」，不产生结论：`stop` 前后的样本不可比，做 A/B 时窗口要避开中断点。')
    [void]$sb.AppendLine('')
}

function Write-WatchMethods {
    param([Parameter(Mandatory = $true)]$Ctx)
    $sb = $Ctx.Sb
    $sec = Get-NextSectionNumber -Ctx $Ctx
    [void]$sb.AppendLine("## $sec. 重点关注接口")
    [void]$sb.AppendLine('')
    # 按 interface.method 聚合一次，WatchMethods 里写全名就精确比，只写接口名就合并该接口所有方法。
    $watchStats = @{}
    foreach ($row in $Ctx.Export.Calls) {
        $full = "$($row.interface).$($row.method)"
        if (-not $watchStats.ContainsKey($full)) { $watchStats[$full] = 0 }
        $watchStats[$full] = $watchStats[$full] + [int]$row.count
    }
    $methodRows = @()
    foreach ($watch in $Ctx.Config.Categories.WatchMethods) {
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
            占比   = "$(Format-Rate ([Math]::Round(100.0 * $sum / $Ctx.TotalCalls, 1))) %"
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
}

function Write-KnownPollers {
    param([Parameter(Mandatory = $true)]$Ctx)
    # 按基名全量统计，不受 -TopN 影响。
    $callTotals = Get-ProcessCallTotals -Export $Ctx.Export
    $hits = @()
    foreach ($known in $Ctx.Config.Categories.KnownPollers) {
        $base = "$($known.Process)"
        if (-not $callTotals.ContainsKey($base)) { continue }
        if ($callTotals[$base] -le 0) { continue }
        $hits += [pscustomobject]@{ Process = $base; Calls = $callTotals[$base]; Note = "$($known.Note)" }
    }
    if ($hits.Count -eq 0) { return }
    $sb = $Ctx.Sb
    $sec = Get-NextSectionNumber -Ctx $Ctx
    [void]$sb.AppendLine("## $sec. 已知行为特征")
    [void]$sb.AppendLine('')
    foreach ($hit in @($hits | Sort-Object -Property @{ Expression = 'Calls'; Descending = $true }, @{ Expression = 'Process'; Descending = $false })) {
        [void]$sb.AppendLine('- **' + $hit.Process + '**（基名合计 ' + (Format-Number $hit.Calls) + ' 次）：' + $hit.Note)
    }
    [void]$sb.AppendLine('')
}

function Write-Advice {
    param([Parameter(Mandatory = $true)]$Ctx)
    # 只在明确要求时输出，且只对配置里写死了「已知可动作性」的进程开口。
    if (-not $Ctx.Advise) { return }
    # 与「已知行为特征」同样走基名合计，两处数字不会互相打架。
    $callTotals = Get-ProcessCallTotals -Export $Ctx.Export
    $adviceRows = @()
    foreach ($known in $Ctx.Config.Categories.KnownPollers) {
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
    if ($adviceRows.Count -eq 0) { return }
    $sb = $Ctx.Sb
    $sec = Get-NextSectionNumber -Ctx $Ctx
    [void]$sb.AppendLine("## $sec. 可动作性（只列已知进程）")
    [void]$sb.AppendLine('')
    $cols = [ordered]@{ '进程' = '进程'; '调用次数' = '调用'; '可动作性' = '可动作性' }
    [void]$sb.AppendLine((New-MarkdownTable -Rows $adviceRows -Columns $cols))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('> 只覆盖 `categories.psd1` 的 KnownPollers，不推断未知进程。动作都要回读确认（见 docs/ColorOS-权限边界.md）。')
    [void]$sb.AppendLine('')
}

function Write-ExtraBreakdowns {
    param([Parameter(Mandatory = $true)]$Ctx)
    $sb = $Ctx.Sb
    # 额外维度（-ExtraBy interface / thread / state）
    foreach ($by in @($Ctx.ExtraBy)) {
        if ([string]::IsNullOrWhiteSpace($by)) { continue }
        $extraRows = @()
        foreach ($item in (Get-CallBreakdown -Export $Ctx.Export -By $by -Config $Ctx.Config -Top $Ctx.TopN)) {
            $extraRows += [pscustomobject]@{
                键值   = $item.Label
                调用   = (Format-Number $item.Calls)
                占比   = "$(Format-Rate $item.Share) %"
                行数   = $item.Rows
            }
        }
        if ($extraRows.Count -eq 0) { continue }
        $sec = Get-NextSectionNumber -Ctx $Ctx
        [void]$sb.AppendLine("## $sec. 调用维度：$by")
        [void]$sb.AppendLine('')
        $cols = [ordered]@{ $by = '键值'; '调用次数' = '调用'; '占比' = '占比'; '行数' = '行数' }
        [void]$sb.AppendLine((New-MarkdownTable -Rows $extraRows -Columns $cols))
        [void]$sb.AppendLine('')
    }
}

function New-AnalysisReport {
    <# 生成 Markdown 分析报告：只做编排（上下文 → 各小节 → 写文件）。 #>
    param(
        [Parameter(Mandatory = $true)]$Export,
        [Parameter(Mandatory = $true)]$Config,
        [string]$OutFile,
        [int]$TopN = 15,
        # 0 = 读配置（settings.psd1 的 PairMinRows / PairMinRatio）。
        [int]$PairMinRows = 0,
        [double]$PairMinRatio = 0,
        [string[]]$ExtraBy = @(),
        [ValidateSet('span', 'covered')][string]$RateBasis = 'span',
        [switch]$Advise,
        # 设备指纹（品牌 型号 / Android 版本 / ROM / 应用版本）。调用方有设备就传，
        # 离线分析不传时抬头写「未采集」——报告里没有这个信息，跨包对比就对不上机型。
        $DeviceFingerprint
    )

    $ctx = New-ReportContext -Export $Export -Config $Config -TopN $TopN -PairMinRows $PairMinRows -PairMinRatio $PairMinRatio `
        -ExtraBy $ExtraBy -RateBasis $RateBasis -Advise:$Advise -DeviceFingerprint $DeviceFingerprint

    Write-ReportHeader -Ctx $ctx
    Write-TopProcesses -Ctx $ctx
    Write-AccessByCategory -Ctx $ctx
    Write-ProcessAccess -Ctx $ctx
    Write-FamilyBreakdown -Ctx $ctx
    Write-Polling -Ctx $ctx
    Write-PairedSources -Ctx $ctx
    Write-ConnectionBytes -Ctx $ctx
    Write-DnsQueries -Ctx $ctx
    Write-ProcessStarts -Ctx $ctx
    Write-MonitorEvents -Ctx $ctx
    Write-WatchMethods -Ctx $ctx
    Write-KnownPollers -Ctx $ctx
    Write-Advice -Ctx $ctx
    Write-ExtraBreakdowns -Ctx $ctx

    $text = $ctx.Sb.ToString()
    if ($OutFile) {
        $dir = Split-Path -Parent $OutFile
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $utf8 = New-Object System.Text.UTF8Encoding($true)
        [System.IO.File]::WriteAllText($OutFile, $text, $utf8)
        Write-LabNote ("报告已写入 " + $OutFile)
    }
    return $text
}