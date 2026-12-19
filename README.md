# Android Privacy Lab

把安卓上「谁在后台偷偷读什么、读得多频繁、哪个开关真能关掉它」变成可复现的分析流程。

数据源是 [明迹 Mingji（原揪咪 Jiumi）](https://github.com/ybblab/Jiumi) 的导出日志（调用追踪 + AppOps 访问 + 网络连接 + 域名查询），分析脚本负责归属、频率、配对与 A/B 对照，设备脚本负责在 ColorOS 上**回读确认改动是否真的落地**——这一点比分析本身更容易出错。

**适用范围**：只做观测，不 hook、不注入、不改包；数据全部来自系统已记录的 AppOps / 网络统计和你自己导出的日志。实测结论来自 **Android 15 + ColorOS（OnePlus PKG110）**，换机型或 ROM 请按《ColorOS 权限边界》的判定方法自行复验，不要直接套用这里的百分比。

**已测试版本**：明迹 0.16.2（versionCode 41，`com.libai4hao.mingji`，导出 `mingji-*.zip`）；旧版揪咪 0.15.6（versionCode 35，`com.ybblab.jiumi`，`jiumi-*.zip`）仍兼容——`settings.psd1` 的 `AppPackageNames` / `ExportFilePatterns` 新名在前、旧名兜底。导入时校验各 CSV 表头，缺列直接报「哪张表缺哪列」，不会跑到一半才炸。

四个数据层、四种计数、两套频率口径等术语统一见 [docs/术语表.md](docs/术语表.md)。

## 目录结构

```
android-privacy-lab/
├─ config/            settings.psd1（阈值/包名/通配）、categories.psd1（家族/op/已知行为）、local.psd1（本机覆盖，gitignore）
├─ lib/               bootstrap.ps1 统一加载；config/adb/timewin/maps/format/export.ps1 基础模块；
│                     stats.ps1 四层归属+轮询+配对；report.ps1 渲染（Write-* 小节）；abtest.ps1；device.ps1
├─ scripts/           Invoke-Export / Invoke-Analyze / Invoke-AbTest / Invoke-DeviceCheck / Invoke-UiTap
├─ docs/              方法论.md、术语表.md、ColorOS-权限边界.md、设备操作手册.md、分享-方法论底稿.md
├─ samples/           mini-export/（脱敏最小样例）、multi-day-export/（多天/跨零点/断档/成对/监测启停）
├─ tests/             SelfTest.ps1 总入口（-Filter 04 单跑一组）、lib/TestHarness.ps1、cases/01..16、fixtures/report-golden.md
├─ PSScriptAnalyzerSettings.psd1   静态检查基线（CI 与本地共用）
├─ .github/workflows/ CI：5.1 / 7 × 默认时区 / UTC 四遍自检 + 静态分析
└─ out/               报告输出目录（已 gitignore）
```

## 快速开始

```powershell
# 0. 首次使用：把本机的 adb 路径和（可选）设备序列号写进 config/local.psd1
Copy-Item .\config\local.psd1.example .\config\local.psd1

# 1. 手机上导出日志（明迹 › 设置 › 日志 › 导出日志 › 全部记录 › 导出 › 保存到「全部文件」）
.\scripts\Invoke-Export.ps1

# 2. 来源分析（默认整包；加 -Start/-End 只统计某段时间）
.\scripts\Invoke-Analyze.ps1 -Export <上一步打印的目录> -Out .\out\report.md
.\scripts\Invoke-Analyze.ps1 -Export <同上> -Out .\out\report-today.md -Start 2026-12-14

# 3. 改一个开关 → 等 15 分钟 → 再导出 → 对照（-Layer accesses / connections 换视角）
.\scripts\Invoke-AbTest.ps1 -Export <新导出> -WindowAStart 21:45 -WindowAEnd 22:02 -LabelA "改前" `
    -WindowBStart 22:02 -WindowBEnd 22:19 -LabelB "改后" -Layer calls

# 4. 回读确认改动真的生效（ColorOS 上这步不能省）
.\scripts\Invoke-DeviceCheck.ps1 -Package com.tencent.mm -ProcessPattern tencent.mm

# 离线自检（不需要手机）
.\tests\SelfTest.ps1
```

窗口写法（`-Start` / `-End`，Analyze 与 AbTest 通用）：完整 ISO、`2026-12-14 21:45`、只写 `21:45` 都可以。只写时分按**导出包自己的日期**补全，不是"今天"；只写日期的 `-End` 含当天整天（右开边界落到次日 00:00）；两端都只写时分且结束早于开始按跨零点处理；裁完为空直接报错并回显导出包实际范围。`Invoke-Analyze` 只清理**自己**解压的临时目录，`Invoke-Export` 解出的目录保留给 A/B 用。

每次分析成功会在报告同目录的 `index.csv` **追加一行**（时间、导出包、跨度、调用次数、Top 轮询者与频率、频率口径、设备、明迹版本）；文件带 UTF-8 BOM，Excel 直接打开不乱码。旧版本写出的 `index.csv` 列更少时，再次分析会按列名把旧行迁移到最新表头后整表重写并追加新行；未采集到设备/明迹版本时该列写「未采集」。分析失败不写行，索引写入失败只告警不拦。

> 分享报告前先看一眼「域名查询」小节：域名列表约等于浏览与通信痕迹。`out/` 已 gitignore，但导出的报告文件本身不会脱敏。

## 分析输出长什么样

固定小节：调用量 Top 进程、按 op 类别的权限访问（含"被拒"拆分）、进程 × 权限访问（按 uid 对齐，带 `proxied=1` 代理标签）、家族维度、稳态轮询榜（频率 + 间隔中位数 + 后台占比）、成对取样、网络连接（按字节：上行/下行/后台上行/socket）、域名查询、进程拉起、监测启停（中断原因列前 5）、重点关注接口、已知行为特征。数据不支持的小节不输出，编号跟着实际输出走。

三个开关改变输出：`-ExtraBreakdown interface,thread,state` 追加调用层维度；`-RateBasis covered` 改用监测覆盖分钟当频率分母；`-Advise` 追加「可动作性」（只覆盖 `categories.psd1` 的 `KnownPollers`，不推断未知进程）。「已知行为特征」与「可动作性」都按包名基名**全量**合计，不受 `-TopN` 影响。报告抬头写明跨度、`sessions.csv` 覆盖分钟、设备与明迹版本（有 adb 自动采集，离线标「未采集」；`-NoDevice` 可跳过探测，自动化/离线测试用）。

两条判读规矩写在报告里，也写在 [方法论](docs/方法论.md)：

- **被拒 ≠ 没发生**：`result=3` 是"反复尝试但被挡住"，算开销、不算泄露。
- **成对 ≠ 两份**：同一方法下两组记录时间戳重合 ≥ 90% 且 ≥ 20 行（小集合为分母）判为同一事件的重复记账，整改收益只有一份；阈值在 `settings.psd1`，`-PairMinRatio` / `-PairMinRows` 可临时调，脚注会写当前值。

## 一个已跑通的案例

实测机型：OnePlus PKG110 / Android 15 / ColorOS。四天数据 214,359 次 Wi-Fi 状态查询：

| 来源 | 占比 | 处理结果 |
| --- | --- | --- |
| 设备快连 `com.heytap.accessory` | 45.6% | 停用；进程约 3 小时后才退出（停用只挡新启动） |
| SystemUI `SysUiNetwork` | 22.9% | 关「显示实时网速」后与下一行一起减半（−48%） |
| Play 服务 `GoogleLocationS` | 22.9% | 与 SystemUI 时间戳完全同步，属同一事件的重复记账 |
| `com.oplus.cosa` | 6.4% | 未找到开关 |

对照组证伪了一个直觉：关「Wi-Fi 扫描始终可用」对这批查询没有影响（6.1 → 6.0 次/分），不必为它牺牲定位精度。

## 配置约定

- `config/settings.psd1` 是默认值，`config/local.psd1` 覆盖它，**本机路径只写在 local 里**，不进版本库。
- `AdbPath` 留空时按 PATH → `ANDROID_HOME` → `ANDROID_SDK_ROOT` → `%LOCALAPPDATA%\Android\Sdk\platform-tools` → `C:\Android\platform-tools` 查找。
- `AdbTimeoutSec`（默认 30）与 `AdbPullTimeoutSec`（默认 300）控制 adb 子进程超时：单条命令/`pull` 超时会终止进程并报错，不会挂死；设备掉线或 daemon 异常时尤其有用。
- 新增厂商 / op 类别 / 已知行为只改 `categories.psd1`，不改代码；阈值（`PairMinRows` / `PairMinRatio` / `PollingMinRatePerMin` / `TopN`）在 `settings.psd1`。
- 多值参数可用空格或逗号分隔（`-Package a,b,c`、`-ExtraBreakdown state,thread`），脚本统一摊平后再校验。

## 环境要求

- PowerShell 5.1 或 7.x（脚本统一 UTF-8 带 BOM；报告格式化固定 `InvariantCulture` + `AwayFromZero`，两版输出逐字节一致）
- 一台开了 USB/无线调试的安卓机 + platform-tools
- 手机上装好明迹（导出用；分析本身不需要应用在线）
- 静态检查用 `PSScriptAnalyzerSettings.psd1`（应为 0 条）；CI 在 GitHub Actions 跑 5.1 / 7 × 默认时区 / UTC 自检 + 该基线

## 许可

MIT，见 [LICENSE](LICENSE)。