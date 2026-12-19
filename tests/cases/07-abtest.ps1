#Requires -Version 5.1
# 自检用例：A/B 对照（调用层 / 访问层 / 连接层）
# 由 tests/SelfTest.ps1 按文件名顺序加载；调试时可用 .\tests\SelfTest.ps1 -Filter 07 只跑这一组。

$ab = Compare-LabWindows -Export $export `
    -AStart '2026-12-14T10:00:00' -AEnd '2026-12-14T10:02:00' `
    -BStart '2026-12-14T10:02:00' -BEnd '2026-12-14T10:04:00' -Top 5
Test-Assert -Name 'A 窗口分钟数' -Actual $ab.Summary.MinutesA -Expected 2
Test-Assert -Name 'A 窗口总数' -Actual $ab.Summary.TotalA -Expected 26
Test-Assert -Name 'B 窗口总数' -Actual $ab.Summary.TotalB -Expected 26

$abAcc = Compare-LabWindows -Export $export -Layer accesses `
    -AStart '2026-12-14T10:00:00' -AEnd '2026-12-14T10:02:00' `
    -BStart '2026-12-14T10:02:00' -BEnd '2026-12-14T10:04:00' -Top 5
Test-Assert -Name '访问层 A 窗口总数' -Actual $abAcc.Summary.TotalA -Expected 2
Test-Assert -Name '访问层 B 窗口总数' -Actual $abAcc.Summary.TotalB -Expected 8
$abAccText = Format-AbReport -Result $abAcc -LabelA '改前' -LabelB '改后'
Test-Assert -Name '访问层报告表头用包名' -Actual ($abAccText -like '*| 包名 | op |*') -Expected $true
# 窗口实际落点必须写进报告：只给时分时更容易落错天，肉眼要能一眼发现。
Test-Assert -Name 'AB 报告写出窗口落点' -Actual ((Format-AbReport -Result $ab -LabelA '改前' -LabelB '改后') -like '*2026-12-14 10:00 → 2026-12-14 10:02*') -Expected $true

$abConn = Compare-LabWindows -Export $export -Layer connections `
    -AStart '2026-12-14T10:00:00' -AEnd '2026-12-14T10:02:00' `
    -BStart '2026-12-14T10:02:00' -BEnd '2026-12-14T10:04:00' -Top 5
Test-Assert -Name '连接层 A 窗口 sockets' -Actual $abConn.Summary.TotalA -Expected 2
Test-Assert -Name '连接层 B 窗口 sockets' -Actual $abConn.Summary.TotalB -Expected 1
Test-Assert -Name '连接层报告表头用目标' -Actual ((Format-AbReport -Result $abConn -LabelA '改前' -LabelB '改后') -like '*| uid | 目标 |*') -Expected $true

# 表格单元格必须转义竖线：进程/方法名里带 | 时不能把 Markdown 列切断。
$pipeResult = [pscustomobject]@{
    Layer   = 'calls'
    Summary = [pscustomobject]@{
        MinutesA = 1; MinutesB = 1; TotalA = 1; TotalB = 2
        RateA = 1; RateB = 2
        WindowAStart = '2026-12-14 10:00'; WindowAEnd = '2026-12-14 10:01'
        WindowBStart = '2026-12-14 10:01'; WindowBEnd = '2026-12-14 10:02'
    }
    Rows    = @(
        [pscustomobject]@{ Process = 'proc|a'; Interface = 'I'; Method = 'm|n'; RateA = 1; RateB = 2; Delta = 1; ChangePct = 100 }
    )
}
$pipeText = Format-AbReport -Result $pipeResult -LabelA 'A' -LabelB 'B'
Test-Assert -Name 'AB 表格进程转义竖线' -Actual ($pipeText -like '*proc\|a*') -Expected $true
Test-Assert -Name 'AB 表格接口方法转义竖线' -Actual ($pipeText -like '*I.m\|n*') -Expected $true
Test-Assert -Name 'AB 表格列数不膨胀' -Actual (($pipeText -split "`r?`n" | Where-Object { $_ -like '*proc\|a*' } | Select-Object -First 1) -split '(?<!\\)\|').Count -Expected 8
