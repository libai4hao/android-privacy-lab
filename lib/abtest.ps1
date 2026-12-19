#Requires -Version 5.1
<#
.SYNOPSIS
    A/B 对照：在同一个导出包里切两个等长窗口，按「进程 + 接口方法」比较频率变化。
.DESCRIPTION
    设计约束（照这个来，结论才站得住）：
      1. 两个窗口等长，且尽量相邻 —— 相邻能把日间节奏、电量状态、屏幕亮灭的差异压到最小。
      2. 一次只改一个变量 —— 同时关两个开关，降了也说不清是谁的功劳。
      3. 单窗口不短于 MinWindowMinutes（默认 10 分钟）—— 稳态轮询的频率才稳得住。
      4. 看「频率」不看「总数」—— 窗口长度不同时总数不可比。
#>

Set-StrictMode -Version 2.0

function Get-WindowTotals {
    <#
        统计某窗口内每个来源的次数，并换算成次/分钟。
          Layer=calls       按「进程+接口+方法」，计 count 求和
          Layer=accesses    按「包名+op」，计 count 求和
          Layer=connections 按「uid+协议+地址:端口」，计 sockets 求和
    #>
    param(
        [Parameter(Mandatory = $true)]$Export,
        [Parameter(Mandatory = $true)][string]$Start,
        [Parameter(Mandatory = $true)][string]$End,
        [ValidateSet('calls', 'accesses', 'connections')][string]$Layer = 'calls'
    )

    # 只写时分时按导出包日期补全（不是今天），见 Resolve-TimeWindow。
    $window = Resolve-TimeWindow -Start $Start -End $End -Export $Export
    $startKey = $window.Start
    $endKey = $window.End
    if (-not $startKey -or -not $endKey) { throw '窗口两端都要有值。' }
    $minutes = ((ConvertTo-LabDateTime $endKey) - (ConvertTo-LabDateTime $startKey)).TotalMinutes
    if ($minutes -le 0) { throw "窗口长度无效：$Start → $End（解析为 $startKey → $endKey）" }

    if ($Layer -eq 'accesses') {
        $rows = Select-TimeWindow -Rows $Export.Accesses -Start $startKey -End $endKey
    } elseif ($Layer -eq 'connections') {
        $rows = Select-TimeWindow -Rows $Export.Connections -Start $startKey -End $endKey
    } else {
        $rows = Select-TimeWindow -Rows $Export.Calls -Start $startKey -End $endKey
    }

    $table = @{}
    foreach ($row in $rows) {
        if ($Layer -eq 'accesses') {
            $key = "$($row.package)|$($row.op)"
            $process = "$($row.package)"
            $interface = 'AppOps'
            $method = "$($row.op)"
            $weight = [int]$row.count
        } elseif ($Layer -eq 'connections') {
            $key = "$($row.uid)|$($row.protocol)|$($row.address)|$($row.port)"
            $process = 'uid ' + "$($row.uid)"
            $interface = "$($row.protocol)"
            $method = "$($row.address):$($row.port)"
            # connections.csv 没有 count，连接数是 sockets。
            if ($row.PSObject.Properties.Name -contains 'sockets' -and "$($row.sockets)" -ne '') { $weight = [int]$row.sockets } else { $weight = 1 }
        } else {
            $key = "$($row.process)|$($row.interface)|$($row.method)"
            $process = "$($row.process)"
            $interface = "$($row.interface)"
            $method = "$($row.method)"
            $weight = [int]$row.count
        }
        if (-not $table.ContainsKey($key)) {
            $table[$key] = [pscustomobject]@{
                Process   = $process
                Interface = $interface
                Method    = $method
                Calls     = 0
            }
        }
        $table[$key].Calls += $weight
    }
    return [pscustomobject]@{ Minutes = $minutes; Start = $startKey; End = $endKey; Table = $table }
}

function Compare-LabWindows {
    <#
        比较两个窗口。返回每个来源在两个窗口的次/分钟与变化率，以及整体合计。
        -Top 控制返回条数（按两窗口平均值降序）。
    #>
    param(
        [Parameter(Mandatory = $true)]$Export,
        [Parameter(Mandatory = $true)][string]$AStart,
        [Parameter(Mandatory = $true)][string]$AEnd,
        [Parameter(Mandatory = $true)][string]$BStart,
        [Parameter(Mandatory = $true)][string]$BEnd,
        [int]$Top = 20,
        [ValidateSet('calls', 'accesses', 'connections')][string]$Layer = 'calls'
    )

    $winA = Get-WindowTotals -Export $Export -Start $AStart -End $AEnd -Layer $Layer
    $winB = Get-WindowTotals -Export $Export -Start $BStart -End $BEnd -Layer $Layer

    $keys = @{}
    foreach ($key in $winA.Table.Keys) { $keys[$key] = $true }
    foreach ($key in $winB.Table.Keys) { $keys[$key] = $true }

    $rows = @()
    foreach ($key in $keys.Keys) {
        $a = 0
        $b = 0
        $process = ''
        $interface = ''
        $method = ''
        if ($winA.Table.ContainsKey($key)) {
            $a = $winA.Table[$key].Calls
            $process = $winA.Table[$key].Process
            $interface = $winA.Table[$key].Interface
            $method = $winA.Table[$key].Method
        }
        if ($winB.Table.ContainsKey($key)) {
            $b = $winB.Table[$key].Calls
            if (-not $process) {
                $process = $winB.Table[$key].Process
                $interface = $winB.Table[$key].Interface
                $method = $winB.Table[$key].Method
            }
        }
        $rateA = $a / $winA.Minutes
        $rateB = $b / $winB.Minutes
        $delta = $rateB - $rateA
        $pct = if ($rateA -gt 0) { [Math]::Round(100.0 * $delta / $rateA, 1) } else { $null }

        $rows += [pscustomobject]@{
            Process  = $process
            Interface = $interface
            Method   = $method
            CallsA   = $a
            CallsB   = $b
            RateA    = [Math]::Round($rateA, 2)
            RateB    = [Math]::Round($rateB, 2)
            Delta    = [Math]::Round($delta, 2)
            ChangePct = $pct
            Weight   = ($rateA + $rateB) / 2.0
        }
    }

    $totalA = 0
    foreach ($item in $winA.Table.Values) { $totalA += $item.Calls }
    $totalB = 0
    foreach ($item in $winB.Table.Values) { $totalB += $item.Calls }

    $summary = [pscustomobject]@{
        MinutesA    = [Math]::Round($winA.Minutes, 1)
        MinutesB    = [Math]::Round($winB.Minutes, 1)
        TotalA      = $totalA
        TotalB      = $totalB
        RateA       = [Math]::Round($totalA / $winA.Minutes, 1)
        RateB       = [Math]::Round($totalB / $winB.Minutes, 1)
        WindowAStart = $winA.Start
        WindowAEnd   = $winA.End
        WindowBStart = $winB.Start
        WindowBEnd   = $winB.End
    }

    return [pscustomobject]@{
        Summary = $summary
        Layer   = $Layer
        Rows    = @($rows | Sort-Object -Property @{ Expression = 'Weight'; Descending = $true }, @{ Expression = 'Process'; Descending = $false }, @{ Expression = 'Interface'; Descending = $false }, @{ Expression = 'Method'; Descending = $false } | Select-Object -First $Top)
    }
}

function Format-AbReport {
    <# 把 Compare-LabWindows 的结果渲染成 Markdown。 #>
    param(
        [Parameter(Mandatory = $true)]$Result,
        [Parameter(Mandatory = $true)][string]$LabelA,
        [Parameter(Mandatory = $true)][string]$LabelB,
        [string]$OutFile
    )

    $sb = New-Object System.Text.StringBuilder
    $layerName = if ($Result.Layer -eq 'accesses') { '访问层（包名 × op）' } elseif ($Result.Layer -eq 'connections') { '连接层（uid × 目标）' } else { '调用层（进程 × 接口方法）' }
    [void]$sb.AppendLine('# A/B 对照结果')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('- 口径：' + $layerName)
    [void]$sb.AppendLine('- 窗口 A（' + $LabelA + '）：' + (Format-WindowSpan -Start $Result.Summary.WindowAStart -End $Result.Summary.WindowAEnd) + '，' + (Format-Plain $Result.Summary.MinutesA) + ' 分钟，合计 ' + (Format-Number $Result.Summary.TotalA) + ' 次，' + (Format-Rate $Result.Summary.RateA) + ' 次/分')
    [void]$sb.AppendLine('- 窗口 B（' + $LabelB + '）：' + (Format-WindowSpan -Start $Result.Summary.WindowBStart -End $Result.Summary.WindowBEnd) + '，' + (Format-Plain $Result.Summary.MinutesB) + ' 分钟，合计 ' + (Format-Number $Result.Summary.TotalB) + ' 次，' + (Format-Rate $Result.Summary.RateB) + ' 次/分')
    $overall = if ($Result.Summary.RateA -gt 0) { [Math]::Round(100.0 * ($Result.Summary.RateB - $Result.Summary.RateA) / $Result.Summary.RateA, 1) } else { 0 }
    [void]$sb.AppendLine('- 总体变化：' + (Format-Plain $overall) + ' %')
    [void]$sb.AppendLine('')
    $colA = if ($Result.Layer -eq 'accesses') { '包名' } elseif ($Result.Layer -eq 'connections') { 'uid' } else { '进程' }
    $colB = if ($Result.Layer -eq 'accesses') { 'op' } elseif ($Result.Layer -eq 'connections') { '目标' } else { '接口方法' }
    [void]$sb.AppendLine('| ' + $colA + ' | ' + $colB + ' | A 次/分 | B 次/分 | 变化 | 变化率 |')
    [void]$sb.AppendLine('| --- | --- | --- | --- | --- | --- |')
    foreach ($row in $Result.Rows) {
        $pct = if ($null -eq $row.ChangePct) { '新增' } else { (Format-Plain $row.ChangePct) + ' %' }
        if ($Result.Layer -eq 'accesses') { $what = $row.Method }
        elseif ($Result.Layer -eq 'connections') { $what = $row.Interface + ' ' + $row.Method }
        else { $what = $row.Interface + '.' + $row.Method }
        [void]$sb.AppendLine('| ' + (ConvertTo-MarkdownCell -Value $row.Process) + ' | ' + (ConvertTo-MarkdownCell -Value $what) + ' | ' + (Format-Rate $row.RateA) + ' | ' + (Format-Rate $row.RateB) + ' | ' + (Format-Rate $row.Delta) + ' | ' + $pct + ' |')
    }
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('> 变化率的分母是 A 窗口频率。绝对值很小的条目（< 1 次/分）容易受噪声影响，别单独拿它下结论。')

    $text = $sb.ToString()
    if ($OutFile) {
        $dir = Split-Path -Parent $OutFile
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $utf8 = New-Object System.Text.UTF8Encoding($true)
        [System.IO.File]::WriteAllText($OutFile, $text, $utf8)
        Write-LabNote ("对照结果已写入 " + $OutFile)
    }
    return $text
}