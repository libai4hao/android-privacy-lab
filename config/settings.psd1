@{
    # ── 设备与工具 ───────────────────────────────────────────────
    # adb 可执行文件。留空则依次尝试 PATH、$env:ANDROID_HOME、常见 SDK 安装位置。
    AdbPath      = ''

    # 目标设备序列号。留空则使用 adb 当前唯一在线的设备，多台在线时直接报错要求指定。
    DeviceSerial = ''

    # 手机侧导出包所在目录（明迹 / 旧版揪咪「全部文件」默认落到内部存储根目录）。
    DeviceExportDir = '/sdcard'

    # adb 单条命令超时（秒）。超时会被终止并报错，避免设备掉线/daemon 异常时脚本挂死。
    AdbTimeoutSec = 30

    # adb pull 大包的超时（秒）。7 天全量包可能几百 MB、USB 慢，单独给更宽的上限。
    AdbPullTimeoutSec = 300

    # ── 数据源应用 ───────────────────────────────────────────────
    # 数据源应用的包名，按顺序探测，第一个装了的生效；用于设备指纹里的应用版本。
    # 新包名（明迹 com.libai4hao.mingji）在前，旧包名（揪咪 com.ybblab.jiumi）兜底。
    AppPackageNames = @('com.libai4hao.mingji', 'com.ybblab.jiumi')

    # 手机侧导出包文件名通配（只匹配文件名，不含目录）。明迹新包是 mingji-*.zip，旧版揪咪是 jiumi-*.zip。
    ExportFilePatterns = @('mingji-*.zip', 'jiumi-*.zip')

    # ── 本地工作区 ───────────────────────────────────────────────
    # 导出包拉回后的解压目录。留空则用 %TEMP%\privacy-lab。
    WorkDir      = ''

    # 分析完成后是否保留解压目录（$false 表示生成报告后自动删除）。
    KeepWorkDir  = $false

    # ── 分析口径 ─────────────────────────────────────────────────
    # 判定「稳态轮询」的最小频率（次/分钟）。低于此值的来源不进入轮询榜。
    PollingMinRatePerMin = 1.0

    # 报告默认列出的条目数。
    TopN = 15

    # 成对取样判定的默认阈值：最少比对行数、时间戳重合比例（0~1）。
    # Invoke-Analyze 的 -PairMinRows / -PairMinRatio 显式传值时优先用传值。
    PairMinRows = 20
    PairMinRatio = 0.9

    # 归属家族判定失败时的兜底名称。
    DefaultFamily = '其他'

    # 单次 A/B 对照建议的最短窗口（分钟），仅用于提示，不做强制校验。
    MinWindowMinutes = 10
}