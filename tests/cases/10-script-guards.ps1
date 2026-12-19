#Requires -Version 5.1
# 自检用例：脚本层参数守卫与窗口报错
# 由 tests/SelfTest.ps1 按文件名顺序加载；调试时可用 .\tests\SelfTest.ps1 -Filter 10 只跑这一组。

# 单值参数多给一个值时要直接报错，不能静默取第一个；且报错发生在读导出包之前。
$analyzeScript = Join-Path (Join-Path $root 'scripts') 'Invoke-Analyze.ps1'
$abScript = Join-Path (Join-Path $root 'scripts') 'Invoke-AbTest.ps1'
$errBasis = ''
try { & $analyzeScript -Export 'not-a-real-export' -RateBasis 'span,covered' -ErrorAction Stop } catch { $errBasis = "$($_.Exception.Message)" }
Test-Assert -Name 'RateBasis 多值被拒' -Actual ($errBasis -like '*只接受一个值*') -Expected $true
$errLayer = ''
try { & $abScript -Export 'not-a-real-export' -WindowAStart '10:00' -WindowAEnd '10:17' -WindowBStart '10:17' -WindowBEnd '10:34' -Layer 'calls,accesses' -ErrorAction Stop } catch { $errLayer = "$($_.Exception.Message)" }
Test-Assert -Name 'Layer 多值被拒' -Actual ($errLayer -like '*只接受一个值*') -Expected $true
$errBad = ''
try { & $abScript -Export 'not-a-real-export' -WindowAStart '10:00' -WindowAEnd '10:17' -WindowBStart '10:17' -WindowBEnd '10:34' -Layer 'nope' -ErrorAction Stop } catch { $errBad = "$($_.Exception.Message)" }
Test-Assert -Name 'Layer 非法值被拒' -Actual ($errBad -like '*只支持*') -Expected $true
Test-Assert -Name '报错早于读包' -Actual ($errBad -like '*not-a-real-export*') -Expected $false
$spanReport = New-AnalysisReport -Export $export -Config $config
Test-Assert -Name '频率口径写进抬头（span）' -Actual ($spanReport -like '*默认按上面的记录跨度算*') -Expected $true
$covered = New-AnalysisReport -Export $export -Config $config -RateBasis covered
Test-Assert -Name '频率口径写进抬头（covered）' -Actual ($covered -like '*频率按覆盖分钟算*') -Expected $true
Test-Assert -Name 'covered 不再声称按跨度' -Actual ($covered -like '*默认按上面的记录跨度算*') -Expected $false
$loose = New-AnalysisReport -Export $export -Config $config -PairMinRows 5 -PairMinRatio 0.8
Test-Assert -Name '成对阈值可改且写进脚注' -Actual ($loose -like '*80 %*' -and $loose -like '*5 行*') -Expected $true
$errTap = ''
try { & (Join-Path (Join-Path $root 'scripts') 'Invoke-UiTap.ps1') -TapX 540 -ErrorAction Stop } catch { $errTap = "$($_.Exception.Message)" }
Test-Assert -Name '缺 -TapY 时拒绝执行' -Actual ($errTap -like '*必须同时给*') -Expected $true

# keyevent 一旦是自由文本，就等于把手机 shell 交给调用方：只允许编号或全大写名称。
$errKey = ''
try { & (Join-Path (Join-Path $root 'scripts') 'Invoke-UiTap.ps1') -Key '4; reboot' -ErrorAction Stop } catch { $errKey = "$($_.Exception.Message)" }
Test-Assert -Name 'Key 注入被拒' -Actual ($errKey -like '*只接受*') -Expected $true
Test-Assert -Name '远端参数单引号转义' -Actual (ConvertTo-RemoteArg "a b&c'd") -Expected "'a b&c'\''d'"

# 两窗口全零 = 窗口落错天，必须报错而不是给 0 → 0 的报告。
$errAbZero = ''
try {
    & $abScript -Export $sample -WindowAStart '2027-01-01T00:00:00' -WindowAEnd '2027-01-01T00:10:00' `
        -WindowBStart '2027-01-01T00:10:00' -WindowBEnd '2027-01-01T00:20:00' -ErrorAction Stop 6>$null | Out-Null
} catch { $errAbZero = "$($_.Exception.Message)" }
Test-Assert -Name '两窗口全零报错' -Actual ($errAbZero -like '*两个窗口都没有记录*') -Expected $true

$errEmpty = ''
try {
    & $analyzeScript -Export $sample -Start '2027-01-01T00:00:00' -End '2027-01-02T00:00:00' -ErrorAction Stop 6>$null | Out-Null
} catch { $errEmpty = "$($_.Exception.Message)" }
Test-Assert -Name '空窗口直接报错' -Actual ($errEmpty -like '*窗口内没有任何记录*') -Expected $true

# 回归：分析别人（Invoke-Export）解好的目录时，收尾不许删它，否则下一步 AbTest 找不到数据。
$keepDir = Join-Path ([System.IO.Path]::GetTempPath()) ('lab-keep-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $keepDir -Force | Out-Null
$keepZip = Join-Path $keepDir 'jiumi-keep.zip'
Compress-Archive -Path (Join-Path (Join-Path (Join-Path $root 'samples') 'mini-export') '*') -DestinationPath $keepZip -Force
$expanded = Expand-ExportPackage -Path $keepZip -Config $config
$zipExport = Read-ExportPackage -Path $keepZip -Config $config
Test-Assert -Name 'zip 导入标记 Extracted' -Actual $zipExport.Extracted -Expected $true
$keepReport = Join-Path $keepDir 'report.md'
& $analyzeScript -Export $expanded -Out $keepReport -NoDevice -ErrorAction Stop 6>$null | Out-Null
Test-Assert -Name '分析外部目录后不删除' -Actual (Test-Path -LiteralPath $expanded) -Expected $true
Test-Assert -Name '外部目录照样出报告' -Actual (Test-Path -LiteralPath $keepReport) -Expected $true

# -NoDevice：不碰 adb，报告照样出，抬头设备标「未采集」。
$noDevReport = Join-Path $keepDir 'report-nodevice.md'
& $analyzeScript -Export $expanded -Out $noDevReport -NoDevice -ErrorAction Stop 6>$null | Out-Null
Test-Assert -Name '-NoDevice 也能出报告' -Actual ((Test-Path -LiteralPath $noDevReport) -and ([System.IO.File]::ReadAllText($noDevReport) -like '*设备：未采集*')) -Expected $true

# index.csv 跨版本兼容：旧表头（列更少）要升级为最新列并保留旧行；无设备时明迹版本写「未采集」。
$indexDir = Join-Path ([System.IO.Path]::GetTempPath()) ('lab-index-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $indexDir -Force | Out-Null
$legacyIndex = Join-Path $indexDir 'index.csv'
$utf8Bom = New-Object System.Text.UTF8Encoding($true)
[System.IO.File]::WriteAllText($legacyIndex, ("时间,导出包,调用次数,设备`r`n" + "2026-01-01 00:00:00,old.zip,123,旧设备`r`n"), $utf8Bom)
$idxReport1 = Join-Path $indexDir 'r1.md'
& $analyzeScript -Export $expanded -Out $idxReport1 -NoDevice -ExtraBreakdown 'state,state' -ErrorAction Stop 6>$null | Out-Null
$idxReport2 = Join-Path $indexDir 'r2.md'
& $analyzeScript -Export $expanded -Out $idxReport2 -NoDevice -ErrorAction Stop 6>$null | Out-Null
$idxText = [System.IO.File]::ReadAllText($legacyIndex, [System.Text.Encoding]::UTF8)
$idxLines = @($idxText -split "`r?`n" | Where-Object { $_ -ne '' })
Test-Assert -Name '旧表头升级为 10 列' -Actual ($idxLines[0] -eq '时间,导出包,起始,结束,调用次数,Top轮询者,次每分,频率口径,设备,明迹版本') -Expected $true
Test-Assert -Name '旧行按列名迁移保留' -Actual ($idxLines[1] -eq '2026-01-01 00:00:00,old.zip,,,123,,,,旧设备,') -Expected $true
Test-Assert -Name '升级后新行继续追加' -Actual ($idxLines.Count -eq 4) -Expected $true
Test-Assert -Name '无设备时明迹版本标未采集' -Actual ($idxLines[2] -like '*,未采集,未采集') -Expected $true
Test-Assert -Name 'ExtraBreakdown 重复值只出一次小节' -Actual (([regex]::Matches([System.IO.File]::ReadAllText($idxReport1), '调用维度：state')).Count) -Expected 1
Remove-Item -LiteralPath $indexDir -Recurse -Force -ErrorAction SilentlyContinue

# 旧索引里带未知额外列时：保留该列，且升级后再次运行直接追加、不再整表重写。
$indexDirExtra = Join-Path ([System.IO.Path]::GetTempPath()) ('lab-index2-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $indexDirExtra -Force | Out-Null
$extraIndex = Join-Path $indexDirExtra 'index.csv'
[System.IO.File]::WriteAllText($extraIndex, ("时间,导出包,调用次数,设备,备注`r`n" + "2026-01-02 00:00:00,old2.zip,7,旧设备2,旧备注`r`n"), $utf8Bom)
& $analyzeScript -Export $expanded -Out (Join-Path $indexDirExtra 'r1.md') -NoDevice -ErrorAction Stop 6>$null | Out-Null
& $analyzeScript -Export $expanded -Out (Join-Path $indexDirExtra 'r2.md') -NoDevice -ErrorAction Stop 6>$null | Out-Null
$extraLines = @(([System.IO.File]::ReadAllText($extraIndex, [System.Text.Encoding]::UTF8)) -split "`r?`n" | Where-Object { $_ -ne '' })
Test-Assert -Name '额外列保留在表头末尾' -Actual ($extraLines[0] -eq '时间,导出包,起始,结束,调用次数,Top轮询者,次每分,频率口径,设备,明迹版本,备注') -Expected $true
Test-Assert -Name '额外列旧值保留' -Actual ($extraLines[1] -eq '2026-01-02 00:00:00,old2.zip,,,7,,,,旧设备2,,旧备注') -Expected $true
Test-Assert -Name '升级后再次运行继续追加' -Actual ($extraLines.Count -eq 4) -Expected $true
Remove-Item -LiteralPath $indexDirExtra -Recurse -Force -ErrorAction SilentlyContinue

# adb / 子进程统一超时与参数转义。
$psExe = (Get-Process -Id $PID).Path
Test-Assert -Name '子进程参数含空格加引号' -Actual (ConvertTo-ProcessArgument 'a b') -Expected '"a b"'
Test-Assert -Name '子进程参数空串加引号' -Actual (ConvertTo-ProcessArgument '') -Expected '""'
Test-Assert -Name '子进程参数引号转义' -Actual (ConvertTo-ProcessArgument 'a"b') -Expected '"a\"b"'
$capEcho = Invoke-ProcessCapture -FilePath $env:ComSpec -ArgumentList @('/c', 'echo', 'hi-there') -TimeoutSec 15 -Label 'echo-test'
Test-Assert -Name '子进程输出与退出码捕获' -Actual (($capEcho.ExitCode -eq 0) -and (@($capEcho.Lines | Where-Object { $_.Trim() -eq 'hi-there' }).Count -eq 1)) -Expected $true
$capFail = Invoke-ProcessCapture -FilePath $env:ComSpec -ArgumentList @('/c', 'exit', '3') -TimeoutSec 15 -Label 'exit-test'
Test-Assert -Name '子进程非零退出码捕获' -Actual $capFail.ExitCode -Expected 3
$fakeTimeoutCfg = [pscustomobject]@{ Settings = [pscustomobject]@{ AdbTimeoutSec = 45; AdbPullTimeoutSec = 600 } }
Test-Assert -Name '配置超时读取（命令/pull）' -Actual ("$(Get-AdbTimeoutSeconds -Config $fakeTimeoutCfg)/$(Get-AdbTimeoutSeconds -Config $fakeTimeoutCfg -Kind Pull)") -Expected '45/600'
$fakeBadTimeoutCfg = [pscustomobject]@{ Settings = [pscustomobject]@{ AdbTimeoutSec = 'abc'; AdbPullTimeoutSec = 0 } }
Test-Assert -Name '非法超时回退默认' -Actual ("$(Get-AdbTimeoutSeconds -Config $fakeBadTimeoutCfg)/$(Get-AdbTimeoutSeconds -Config $fakeBadTimeoutCfg -Kind Pull)") -Expected '30/300'
$fakeEmptyTimeoutCfg = [pscustomobject]@{ Settings = [pscustomobject]@{} }
Test-Assert -Name '缺省超时回退默认' -Actual ("$(Get-AdbTimeoutSeconds -Config $fakeEmptyTimeoutCfg)/$(Get-AdbTimeoutSeconds -Config $fakeEmptyTimeoutCfg -Kind Pull)") -Expected '30/300'
# Get-LabConfig 返回的 Settings 是 Hashtable（不是 PSCustomObject），两条路径都要能读到配置值。
$fakeHashTimeoutCfg = [pscustomobject]@{ Settings = @{ AdbTimeoutSec = 51; AdbPullTimeoutSec = 700 } }
Test-Assert -Name 'Hashtable 配置超时读取' -Actual ("$(Get-AdbTimeoutSeconds -Config $fakeHashTimeoutCfg)/$(Get-AdbTimeoutSeconds -Config $fakeHashTimeoutCfg -Kind Pull)") -Expected '51/700'
$slowMsg = ''
try {
    Invoke-ProcessCapture -FilePath $psExe -ArgumentList @('-NoProfile', '-Command', 'Start-Sleep -Seconds 5') -TimeoutSec 1 -Label 'sleep-test' | Out-Null
} catch { $slowMsg = "$($_.Exception.Message)" }
Test-Assert -Name '子进程超时被终止并报错' -Actual ($slowMsg -like '*sleep-test 超时*') -Expected $true

# A/B 窗口提醒：不等长 / 偏短 / 重叠 / 不紧邻。
$abWarnDir = Join-Path ([System.IO.Path]::GetTempPath()) ('lab-abwarn-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $abWarnDir -Force | Out-Null
$warnEqual = @()
& $abScript -Export $sample -WindowAStart '10:00' -WindowAEnd '10:02' -WindowBStart '10:02' -WindowBEnd '10:04' -Out (Join-Path $abWarnDir 'eq.md') -WarningVariable warnEqual -WarningAction SilentlyContinue 6>$null | Out-Null
$equalWarnText = ($warnEqual | ForEach-Object { "$_" }) -join ' | '
Test-Assert -Name 'AB 等长紧邻不报长度/重叠告警' -Actual (($equalWarnText -notlike '*长度不一致*') -and ($equalWarnText -notlike '*重叠*') -and ($equalWarnText -notlike '*不紧邻*')) -Expected $true
$warnUnequal = @()
& $abScript -Export $sample -WindowAStart '10:00' -WindowAEnd '10:02' -WindowBStart '10:02' -WindowBEnd '10:03' -Out (Join-Path $abWarnDir 'unequal.md') -WarningVariable warnUnequal -WarningAction SilentlyContinue 6>$null | Out-Null
$unequalWarnText = ($warnUnequal | ForEach-Object { "$_" }) -join ' | '
Test-Assert -Name 'AB 不等长告警' -Actual ($unequalWarnText -like '*长度不一致*') -Expected $true
Test-Assert -Name 'AB 窗口偏短告警' -Actual ($unequalWarnText -like '*偏短*') -Expected $true
$warnOverlap = @()
& $abScript -Export $sample -WindowAStart '10:00' -WindowAEnd '10:02' -WindowBStart '10:01' -WindowBEnd '10:03' -Out (Join-Path $abWarnDir 'overlap.md') -WarningVariable warnOverlap -WarningAction SilentlyContinue 6>$null | Out-Null
$overlapWarnText = ($warnOverlap | ForEach-Object { "$_" }) -join ' | '
Test-Assert -Name 'AB 窗口重叠告警' -Actual ($overlapWarnText -like '*重叠*') -Expected $true
$warnGap = @()
& $abScript -Export $sample -WindowAStart '10:00' -WindowAEnd '10:02' -WindowBStart '10:03' -WindowBEnd '10:05' -Out (Join-Path $abWarnDir 'gap.md') -WarningVariable warnGap -WarningAction SilentlyContinue 6>$null | Out-Null
$gapWarnText = ($warnGap | ForEach-Object { "$_" }) -join ' | '
Test-Assert -Name 'AB 窗口不紧邻告警' -Actual ($gapWarnText -like '*不紧邻*') -Expected $true
Test-Assert -Name 'AB 不紧邻报出间隔分钟' -Actual ($gapWarnText -like '*隔了 1 分钟*') -Expected $true
Remove-Item -LiteralPath $abWarnDir -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $expanded -Recurse -Force -ErrorAction SilentlyContinue
if ($zipExport.Directory -ne $expanded) { Remove-Item -LiteralPath $zipExport.Directory -Recurse -Force -ErrorAction SilentlyContinue }
Remove-Item -LiteralPath $keepDir -Recurse -Force -ErrorAction SilentlyContinue
