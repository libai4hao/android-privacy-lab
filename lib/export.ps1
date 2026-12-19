#Requires -Version 5.1
<#
.SYNOPSIS
    导出包：工作目录、文件名通配、解压、表头校验、读取（明迹 / 旧版揪咪导出包）。
.NOTES
    兼容 PowerShell 5.1 与 7.x。不依赖任何第三方模块。
#>

Set-StrictMode -Version 2.0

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

function Expand-ExportPackage {
    <# 把导出目录或 zip 解到工作目录，返回含 raw/*.csv 的目录。 #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$Config
    )

    $resolved = (Resolve-Path -LiteralPath $Path).Path
    if (Test-Path -LiteralPath $resolved -PathType Container) {
        if (Test-Path -LiteralPath (Join-Path (Join-Path $resolved 'raw') 'calls.csv')) { return $resolved }
        throw "目录里没有 raw/calls.csv，不像明迹导出包：$resolved"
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
        # 解压前先校验 zip 条目路径：拒绝 ../ 或绝对路径（Zip Slip）。.NET Framework（5.1）的
        # ExtractToDirectory 各版本对路径穿越的防护不一致，自己判一遍最稳。
        $archive = [System.IO.Compression.ZipFile]::OpenRead($resolved)
        try {
            $rootFull = [System.IO.Path]::GetFullPath($target).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
            foreach ($entry in $archive.Entries) {
                if ([string]::IsNullOrEmpty($entry.FullName)) { continue }
                $destFull = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($target, $entry.FullName))
                if (-not $destFull.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
                    throw ("zip 内含越界路径（拒绝解压）：" + $entry.FullName)
                }
            }
        } finally {
            $archive.Dispose()
        }
        [System.IO.Compression.ZipFile]::ExtractToDirectory($resolved, $target)
    } catch {
        # 只有「文件不是有效 zip」才能怪到截断头上；目录已存在、磁盘满、权限不足要说清是别的原因，
        # 否则用户会去重拉一个本来没问题的包。
        # PowerShell 把 .NET 异常包成 MethodInvocationException，真正的 InvalidDataException 在 InnerException 里；
        # 消息随系统语言变（中文 5.1 是「找不到中央目录结尾记录」），类型判断 + 中英文关键词都要看。
        $inner = $_.Exception.InnerException
        $reason = "$($_.Exception.Message)"
        $innerMsg = if ($inner) { "$($inner.Message)" } else { '' }
        if (($reason + ' ' + $innerMsg) -match '越界路径') {
            Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue
            throw ("解压失败：" + $resolved + "`n" + $reason + "`n" + '包内条目指向解压目录之外（../ 或绝对路径），已拒绝解压。')
        }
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
        断言 CSV 表头包含统计逻辑要用的列。明迹改格式（改列名/删列）时，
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
        throw ("明迹导出格式可能变了：$Path 缺少列 " + ($missing -join ', ') + "。本工具按 0.16.x 的表头解析，先确认明迹有没有升级，再到 README 记的版本对照看处理办法。")
    }
}

function Read-ExportPackage {
    <# 读取导出包，返回各类记录数组与基本信息。 #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$Config
    )

    # 只有传 .zip 时才是本次自己解压出来的目录，才允许调用方在分析结束后清理；
    # 传目录说明那是别人（Invoke-Export）准备好的工作区，删了就把"下一步"打断。
    $extracted = ("$Path".Trim() -imatch '\.zip$')
    $dir = Expand-ExportPackage -Path $Path -Config $Config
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

# 旧名兼容（旧文档 / 外部脚本可能还在用）；新代码请用 Expand-ExportPackage / Read-ExportPackage。
Set-Alias -Name Expand-JiumiExport -Value Expand-ExportPackage
Set-Alias -Name Import-JiumiExport -Value Read-ExportPackage
