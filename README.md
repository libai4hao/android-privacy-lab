# Android Privacy Lab

把安卓上「谁在后台偷偷读什么、读得多频繁、哪个开关真能关掉它」变成可复现的分析流程。

数据源是 [揪咪 Jiumi](https://github.com/ybblab/Jiumi) 的导出日志（调用追踪 + AppOps 访问 + 网络连接），分析脚本负责归属、频率、配对与 A/B 对照，设备脚本负责在 ColorOS 上**回读确认改动是否真的落地**——这一点比分析本身更容易出错。

典型产出：一份能指着具体进程和具体开关说话的来源报告，而不是"感觉后台很吵"。

**适用范围**：只做观测，不 hook、不注入、不改包；数据全部来自系统已经记录的 AppOps / 网络统计和你自己导出的日志。文中所有实测结论都来自 **Android 15 + ColorOS（OnePlus PKG110）**，换机型或换 ROM 请按《ColorOS 权限边界》里的判定方法自己复验，不要直接套用这里的百分比。

**已测试的明迹（Mingji，原揪咪）版本**：0.16.2（versionCode 41，包名 `com.libai4hao.mingji`）；旧版揪咪 0.15.6（versionCode 35，`com.ybblab.jiumi`）仍兼容（包名与导出文件名 `jiumi-*.zip` 走回退）。导入时会校验各 CSV 的表头（只查统计用到的列，多列无害），明迹升级改了格式会在导入处报「哪张表缺哪列」，不会跑到一半才炸。

## 目录结构

```
android-privacy-lab/
├─ config/
│  ├─ settings.psd1          adb 路径、设备序列号、工作目录、判定阈值
│  ├─ categories.psd1        家族归属、op 分类、已知行为特征
│  └─ local.psd1             本机覆盖（已 gitignore，见 local.psd1.example）
├─ lib/
│  ├─ bootstrap.ps1          统一加载入口（按固定顺序 dot-source 下面各模块）
│  ├─ config.ps1             配置加载（settings/categories/local 合并）、命令行列表摊平
│  ├─ adb.ps1                定位 adb / 挑在线设备 / 执行命令 / 远端参数转义
│  ├─ timewin.ps1            时间戳解析、时分键归一、时间窗口落点与裁剪
│  ├─ maps.ps1               家族归属、op 分类、state/result 口径与图例
│  ├─ format.ps1             Markdown 表格、数字/速率/字节格式化、中位数
│  ├─ export.ps1             导出包：工作目录、文件名通配、解压、表头校验、读取
│  ├─ stats.ps1              调用/访问/连接/域名四层归属 + 轮询榜 + 成对识别 + 字节量/代理标签
│  ├─ report.ps1             报告渲染（Write-* 小节函数，只拼 Markdown，不做统计）
│  ├─ abtest.ps1             等长窗口 A/B 对照
│  └─ device.ps1             设备体检（停用/进程/分组/白名单/开关）
├─ scripts/
│  ├─ Invoke-Export.ps1      拉取并解压手机上的最新导出包
│  ├─ Invoke-Analyze.ps1     生成来源分析报告
│  ├─ Invoke-AbTest.ps1      两窗口频率对比
│  ├─ Invoke-DeviceCheck.ps1 设备侧回读确认
│  └─ Invoke-UiTap.ps1       adb 驱动的 UI 操作（dump/点击/输入）
├─ docs/
│  ├─ 方法论.md              三层模型、四口径、归因规则、A/B 约束
│  ├─ ColorOS-权限边界.md    哪些写操作会被静默拒绝
│  ├─ 设备操作手册.md        UI 自动化与导出日志的踩坑清单
│  └─ 分享-方法论底稿.md     对外文章底稿（素材取自实测记录）
├─ PSScriptAnalyzerSettings.psd1  静态检查基线（CI 与本地共用）
├─ samples/
│  ├─ mini-export/           脱敏的最小导出样例（默认自检夹具）
│  └─ multi-day-export/      合成样例：多天 / 跨零点 / 监测断档 / monitor_events / 成对来源
├─ tests/
│  ├─ SelfTest.ps1           离线自检总入口（-Filter 04 可只跑一组）
│  ├─ lib/TestHarness.ps1    Test-Assert 与 New-AdbStub
│  ├─ cases/                 按主题拆分的用例（01..16）
│  └─ fixtures/report-golden.md  报告逐字节基线
├─ .github/workflows/        CI：5.1 / 7 × 默认时区 / UTC 自检 + 静态分析
└─ out/                      报告输出目录（已 gitignore）
```

## 快速开始

```powershell
# 0. 首次使用：把本机的 adb 路径和（可选）设备序列号写进 config/local.psd1
Copy-Item .\config\local.psd1.example .\config\local.psd1

# 1. 手机上导出日志（揪咪 › 设置 › 日志 › 导出日志 › 全部记录 › 导出 › 保存到「全部文件」）
.\scripts\Invoke-Export.ps1

# 2. 来源分析（默认分析整包；加 -Start/-End 可只统计某段时间）
.\scripts\Invoke-Analyze.ps1 -Export <上一步打印的目录> -Out .\out\report.md
.\scripts\Invoke-Analyze.ps1 -Export <同上> -Out .\out\report-today.md -Start 2026-12-14

# 3. 改一个开关 → 等 15 分钟 → 再导出 → 对照
#    -Layer accesses 看权限访问，-Layer connections 看连接（uid × 目标）
.\scripts\Invoke-AbTest.ps1 -Export <新导出> `
    -WindowAStart 21:45 -WindowAEnd 22:02 -LabelA "改前" `
    -WindowBStart 22:02 -WindowBEnd 22:19 -LabelB "改后" -Layer calls

# 4. 回读确认改动真的生效（ColorOS 上这步不能省）
.\scripts\Invoke-DeviceCheck.ps1 `
    -Package com.tencent.mm -ProcessPattern tencent.mm

# 离线自检（不需要手机）
.\tests\SelfTest.ps1
```

窗口写法（`-Start` / `-End`，Analyze 与 AbTest 通用）：完整 ISO、`2026-12-14 21:45`、只写 `21:45` 都可以。

- 只写时分时按**导出包自己的日期**补全，不是"今天"——隔天复盘昨天的数据不会落空。
- 只写日期的 `-End` 含当天整天（右开边界落到次日 00:00）。
- 两端都只写时分且结束早于开始，按跨零点处理。
- 裁完为空直接报错并回显导出包实际范围，不会给一份只有表头的"全零报告"。

`Invoke-Analyze` 只清理**自己**解压出来的临时目录；`Invoke-Export` 解出来的目录会保留，可以接着拿去做 A/B。

每次分析成功后会在报告同目录的 `index.csv` 里**追加一行**（时间、导出包、跨度、调用次数、Top 轮询者与频率、口径、设备、揪咪版本）：跨包对比时先看这张表，不用翻历史报告。文件带 UTF-8 BOM，Excel 直接打开不乱码；分析失败不会写行，报告成功但索引写入失败只告警不拦。

> 分享报告前先看一眼「域名查询」小节：里面的域名列表约等于浏览与通信痕迹，`out/` 已被 gitignore，但导出的报告文件本身不会脱敏。

## 分析输出长什么样

`Invoke-Analyze.ps1` 的固定小节：调用量 Top 进程、按 op 类别的权限访问（含"被拒"拆分）、进程 × 权限访问（按 uid 把访问层挂到调用层，带 `proxied=1` 的代理标签）、家族维度对照、稳态轮询榜（频率 + 间隔中位数 + 后台占比）、成对取样（同一事件的重复记账）、网络连接（按字节：上行/下行/后台上行/socket）、域名查询（`raw/dns.csv`）、进程拉起（`raw/process_starts.csv`）、监测启停（`raw/monitor_events.csv`，中断原因只列次数最多的前 5 个）、重点关注接口、已知行为特征。三个开关会改变输出：`-ExtraBreakdown interface,thread,state` 追加调用层维度、`-RateBasis covered` 用监测覆盖分钟当频率分母、`-Advise` 追加「可动作性」：只覆盖 `categories.psd1` 的 `KnownPollers`，没写 `Action` 的会标「暂无已验证的动作」，不推断未知进程。「已知行为特征」与「可动作性」都按包名基名做**全量**合计（`com.tencent.mm:push` 归到 `com.tencent.mm`），不受 `-TopN` 影响。数据不支持的小节不出（编号跟着实际输出走，不会跳号），报告抬头会写清记录跨度、`sessions.csv` 的监测覆盖分钟数，以及**设备与揪咪版本**（有 adb 连接时自动采集 `getprop` + `dumpsys`，离线分析标「未采集」）。

两条判读规矩写在报告里，也写在 [方法论](docs/方法论.md)：

- **被拒 ≠ 没发生**：`result=3` 是"反复尝试但被挡住"，算开销、不算泄露。
- **成对 ≠ 两份**：同一方法下两组记录的时间戳有 90% 以上重合（以小集合为分母，且至少 20 行），判为同一事件的重复记账，整改收益只有一份。阈值用 `Invoke-Analyze.ps1 -PairMinRatio` / `-PairMinRows` 调，成对小节出现时脚注会把当前阈值写出来。

## 一个已跑通的案例

实测机型：OnePlus PKG110 / Android 15 / ColorOS。四天数据 214,359 次 Wi-Fi 状态查询，来源拆解：

| 来源 | 占比 | 处理结果 |
| --- | --- | --- |
| 设备快连 `com.heytap.accessory` | 45.6% | 停用；但进程存活了约 3 小时才退出（停用只挡新启动） |
| SystemUI `SysUiNetwork` | 22.9% | 关「显示实时网速」后与下一行一起减半（−48%） |
| Play 服务 `GoogleLocationS` | 22.9% | 与 SystemUI 时间戳完全同步，属同一事件的重复记账 |
| `com.oplus.cosa` | 6.4% | 未找到开关 |

对照组证伪了一个直觉：关「Wi-Fi 扫描始终可用」对这批查询没有任何影响（6.1 → 6.0 次/分），不必为它牺牲定位精度。

## 配置约定

- `config/settings.psd1` 是默认值，`config/local.psd1` 覆盖它，**本机路径只写在 local 里**，不进版本库。
- `settings.psd1` 的 `AdbPath` 留空时按 PATH → `ANDROID_HOME` → `ANDROID_SDK_ROOT` → `%LOCALAPPDATA%\Android\Sdk\platform-tools` → `C:\Android\platform-tools` 的顺序查找，找不到才报错。
- 新增厂商/新 op 类别只改 `categories.psd1`，不改代码。
- 多值参数既可以用空格分隔，也可以逗号连写（`-Package a,b,c`、`-ExtraBreakdown state,thread`）——`pwsh -File` 会把逗号列表当成一个参数，脚本里统一摊平后再校验。

## 环境要求

- PowerShell 5.1 或 7.x（脚本统一 UTF-8 带 BOM，两种版本都能直接跑）
- 一台开了 USB/无线调试的安卓机 + platform-tools
- 手机上装好揪咪（导出用；分析本身不需要应用在线）
- 静态检查用 `PSScriptAnalyzerSettings.psd1`（`Invoke-ScriptAnalyzer -Path . -Recurse -Settings ./PSScriptAnalyzerSettings.psd1` 应为 0 条）；CI 在 GitHub Actions 上跑 5.1 / 7 两遍自检 + 这份基线

## 许可

MIT，见 [LICENSE](LICENSE)。