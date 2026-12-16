#Requires -Version 5.1
# 自检用例：坏包、解压与 WaitSeconds 提示
# 由 tests/SelfTest.ps1 按文件名顺序加载；调试时可用 .\tests\SelfTest.ps1 -Filter 11 只跑这一组。

$zipDir = Join-Path ([System.IO.Path]::GetTempPath()) ('lab-zip-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $zipDir -Force | Out-Null
$badZip = Join-Path $zipDir 'broken.zip'
$bytes = New-Object byte[] 2048
(New-Object System.Random 7).NextBytes($bytes)
[System.IO.File]::WriteAllBytes($badZip, $bytes)
$badMsg = ''
$workDirCountBefore = @(Get-ChildItem (Get-WorkDirectory -Config $config) -Directory -ErrorAction SilentlyContinue).Count
try { Expand-ExportPackage -Path $badZip -Config $config -ErrorAction Stop | Out-Null } catch { $badMsg = "$($_.Exception.Message)" }
$workDirCountAfter = @(Get-ChildItem (Get-WorkDirectory -Config $config) -Directory -ErrorAction SilentlyContinue).Count
Test-Assert -Name '坏包指向截断原因' -Actual ($badMsg -like '*缺了结尾*') -Expected $true
Test-Assert -Name '坏包不再一概断言截断' -Actual ($badMsg -like '*这不是包损坏导致的*') -Expected $false
Test-Assert -Name '坏包不留下空目录' -Actual ($workDirCountAfter -eq $workDirCountBefore) -Expected $true

$goodZip = Join-Path $zipDir 'good.zip'
Compress-Archive -Path (Join-Path (Join-Path (Join-Path $root 'samples') 'mini-export') '*') -DestinationPath $goodZip -Force
$goodDir = Expand-ExportPackage -Path $goodZip -Config $config
Test-Assert -Name '正常包解压成功' -Actual (Test-Path -LiteralPath (Join-Path (Join-Path $goodDir 'raw') 'calls.csv')) -Expected $true
$errWait = ''
try { & (Join-Path (Join-Path $root 'scripts') 'Invoke-Export.ps1') -WaitSeconds 1 -ErrorAction Stop } catch { $errWait = "$($_.Exception.Message)" }
Test-Assert -Name 'WaitSeconds 低于 2 被拒' -Actual ($errWait -like '*至少 2*') -Expected $true
Remove-Item -LiteralPath $zipDir -Recurse -Force -ErrorAction SilentlyContinue
if ($goodDir -and (Test-Path -LiteralPath $goodDir)) { Remove-Item -LiteralPath $goodDir -Recurse -Force -ErrorAction SilentlyContinue }
