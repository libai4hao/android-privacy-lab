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
Remove-Item -LiteralPath $expanded -Recurse -Force -ErrorAction SilentlyContinue
if ($zipExport.Directory -ne $expanded) { Remove-Item -LiteralPath $zipExport.Directory -Recurse -Force -ErrorAction SilentlyContinue }
Remove-Item -LiteralPath $keepDir -Recurse -Force -ErrorAction SilentlyContinue
