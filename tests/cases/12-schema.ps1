#Requires -Version 5.1
# 自检用例：CSV 表头校验
# 由 tests/SelfTest.ps1 按文件名顺序加载；调试时可用 .\tests\SelfTest.ps1 -Filter 12 只跑这一组。

# 明迹改表头（改列名/删列）时要在导入处报"哪张表缺哪列"，而不是 StrictMode 在统计深处抛找不到属性。
$missingColMsg = ''
try {
    Read-ExportPackage -Path $sample -Config $config | Out-Null
    # 直接构造一个缺列的对象走 Test-CsvColumns，不真去改样例文件。
    $fakeRow = [pscustomobject]@{ time = '2026-12-14T10:00:00+08:00'; op = 'android:camera'; uid = '1'; package = 'a' }
    Test-CsvColumns -Path 'accesses.csv' -Required @('count', 'result') -FirstRow $fakeRow -ErrorAction Stop
} catch { $missingColMsg = "$($_.Exception.Message)" }
Test-Assert -Name '缺列报错指明表与列' -Actual ($missingColMsg -like '*accesses.csv 缺少列 count, result*') -Expected $true
Test-Assert -Name '缺列报错提版本对照' -Actual ($missingColMsg -like '*版本对照*') -Expected $true
# 多出来的列无害：样例表头 + 一个假列也要能过。
$extraOk = ''
try {
    $extraRow = [pscustomobject]@{ time = 't'; op = 'o'; uid = '1'; package = 'p'; count = '1'; result = '0'; future_column = 'x' }
    Test-CsvColumns -Path 'accesses.csv' -Required @('count', 'result') -FirstRow $extraRow -ErrorAction Stop
    $extraOk = 'ok'
} catch { $extraOk = "$($_.Exception.Message)" }
Test-Assert -Name '多列不报错' -Actual $extraOk -Expected 'ok'
# 空表不校验（走各统计函数自己的判空）。
Test-Assert -Name '空行对象不校验' -Actual (Test-CsvColumns -Path 'x.csv' -Required @('a') -FirstRow $null) -Expected ''

# 防回归：Read-ExportPackage 的 schema 路径必须真实命中文件。
# 写错过层级时（raw/ 前缀丢掉）Test-Path 永远 False，校验静默全跳过——比没有校验更危险。
# 用 tamper 过表头的临时拷贝验证：缺列必须在导入处炸出来。两张表各自独立拷贝，
# 否则第一处 tamper 让 Import 先炸在 calls 上，sessions 的断言会被 calls 的报错误导。
$tamperRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('lab-tamper-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tamperRoot -Force | Out-Null
$callTamperDir = Join-Path $tamperRoot 'calls'
Copy-Item -Recurse $sample (Join-Path $callTamperDir 'pkg')
$callsCsv = Join-Path $callTamperDir 'pkg\raw\calls.csv'
(Get-Content -LiteralPath $callsCsv -Raw) -replace 'interface', 'interface_x' | Set-Content -LiteralPath $callsCsv -Encoding UTF8 -NoNewline
$tamperMsg = ''
try { Read-ExportPackage -Path (Join-Path $callTamperDir 'pkg') -Config $config -ErrorAction Stop | Out-Null } catch { $tamperMsg = "$($_.Exception.Message)" }
Test-Assert -Name '篡改 calls 表头在导入处被拦' -Actual ($tamperMsg -like '*raw/calls.csv 缺少列 interface*') -Expected $true
# sessions.csv 与 raw/ 同级，也要被同一条路径覆盖（../sessions.csv 写法会指向父目录，永远查无此文件）。
$sessTamperDir = Join-Path $tamperRoot 'sessions'
Copy-Item -Recurse $sample (Join-Path $sessTamperDir 'pkg')
$sessCsv = Join-Path $sessTamperDir 'pkg\sessions.csv'
(Get-Content -LiteralPath $sessCsv -Raw) -replace 'covered_minutes', 'covered_minutes_x' | Set-Content -LiteralPath $sessCsv -Encoding UTF8 -NoNewline
$tamperSessMsg = ''
try { Read-ExportPackage -Path (Join-Path $sessTamperDir 'pkg') -Config $config -ErrorAction Stop | Out-Null } catch { $tamperSessMsg = "$($_.Exception.Message)" }
Test-Assert -Name '篡改 sessions 表头在导入处被拦' -Actual ($tamperSessMsg -like '*sessions.csv 缺少列 covered_minutes*') -Expected $true
Remove-Item -LiteralPath $tamperRoot -Recurse -Force -ErrorAction SilentlyContinue

# 可选列（schema 不强制）：老导出包缺 reason / proxied / attribution / end 时统计不能抛 StrictMode 的 PropertyNotFound。
$startsNoReason = [pscustomobject]@{ ProcessStarts = @([pscustomobject]@{ time = '2026-12-14T10:00:00+08:00'; process = 'com.x' }) }
$startRows = @(Get-ProcessStartBreakdown -Export $startsNoReason)
Test-Assert -Name 'process_starts 缺 reason 列可统计' -Actual ($startRows.Count -eq 1 -and $startRows[0].Starts -eq 1 -and $startRows[0].TopReason -eq '') -Expected $true

$accessNoProxied = [pscustomobject]@{
    Calls    = @()
    Accesses = @([pscustomobject]@{ time = '2026-12-14T10:00:00+08:00'; op = 'android:camera'; uid = '1'; package = 'com.x'; count = '2'; result = '0' })
}
$accessRowsNoProxied = @(Get-ProcessAccessBreakdown -Export $accessNoProxied -Config $config)
Test-Assert -Name 'accesses 缺 proxied/attribution 列可统计' -Actual ($accessRowsNoProxied.Count -eq 1 -and $accessRowsNoProxied[0].Total -eq 2 -and $accessRowsNoProxied[0].Proxied -eq 0) -Expected $true

$sessionsNoEnd = [pscustomobject]@{
    FirstTime   = '2026-12-14T10:00:00+08:00'; LastTime = '2026-12-14T10:10:00+08:00'
    WindowStart = '2026-12-14T10:00:00'; WindowEnd = '2026-12-14T10:02:00'
    Sessions    = @([pscustomobject]@{ start = '2026-12-14T10:00:00+08:00'; covered_minutes = '6'; interruptions = '0' })
}
$rangeNoEnd = Get-ObservationRange -Export $sessionsNoEnd
Test-Assert -Name 'sessions 缺 end 列可折算覆盖分钟' -Actual ($rangeNoEnd.SessionCount -eq 1 -and $rangeNoEnd.CoveredMinutes -eq 6) -Expected $true

# calls 缺 thread（非强制列）时 -ExtraBreakdown thread 要明确报错，而不是静默产出一行空键。
$noThread = [pscustomobject]@{ Calls = @([pscustomobject]@{ time = '2026-12-14T10:00:00+08:00'; uid = '1'; process = 'p'; interface = 'I'; method = 'm'; count = '1'; state = 'bg' }) }
$threadErr = ''
try { Get-CallBreakdown -Export $noThread -By thread -Config $config -ErrorAction Stop | Out-Null } catch { $threadErr = "$($_.Exception.Message)" }
Test-Assert -Name 'calls 缺 thread 列时按 thread 统计明确报错' -Actual ($threadErr -like '*缺少列 thread*') -Expected $true
