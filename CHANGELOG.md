# 变更记录（CHANGELOG）

汇总 iOS 与 Android 两条实现的功能、优化与构建变更。版本规则见 [docs/README.md](docs/README.md#维护约定)。

- iOS：`1.0.7.x`，`CFBundleShortVersionString` / `CFBundleVersion` 同步递增。
- Android：`1.0.7-koveN`，`versionCode` 同步递增。

---

## 2026-12-03

### iOS 1.0.9.7（Build 33）— 按最终规格收敛天气逻辑

- **固定 10 秒刷新 + 10 秒推送**：`refreshInterval` 由 30 秒改为 10 秒，与推送同节奏
  （Open-Meteo 约 8640 次/天 + AQI 288 次/天，仍在免费额度内）。
- **删除网络可用性检测**（`NWPathMonitor`）：iPhone 可同时用 Wi-Fi 与蜂窝，无需自己判断。
- **删除位移检测**：不再按移动距离触发重取，完全由 10 秒定时驱动。
- **删除海拔垂直精度过滤**：直接采用 CoreLocation 的 `altitude`。
- **天气日志限频**：同一状态（成功且温度未变 / 失败）60 秒内只打一条，避免每 10 秒刷日志。
- 保留：失败 0.8 秒重试一次、失败继续重发上次成功值、取整四舍五入、文本与图标同源。

### iOS 1.0.9.6（Build 32）— 天气/海拔调度第二次校准

- **温度预取改为 30 秒一次**（推送仍是 10 秒）：温度是分钟级变量，10 秒重拉只打额度不提升准确度；
  海拔继续每帧从 GPS 实时取。请求量从约 8640 次/天降到约 2880 次/天。
- **网络恢复立即补取**：新增 `NWPathMonitor`，回到家 Wi-Fi 或蜂窝恢复时立刻取一次，
  不再傻等下一个周期。
- **海拔加垂直精度过滤**：`verticalAccuracy <= 30m` 才采纳，骑行中 GPS 垂直抖动不再拖累海拔读数。
  位移触发重取的阈值从 500m 放宽到 2km（对齐温度的空间尺度）。
- **日志可观测**：取数成功打 `天气：取数成功 8℃ 海拔 420m（时间）`，两次失败打
  `天气：取数失败，继续重发上次成功值 18℃` / `天气：取数失败（无历史值…）`，
  方便直接从连接日志判断当前显示的是新数据还是上次成功值。

### iOS 1.0.9.5（Build 31）— 修复天气回归（回到 v1.0.7.x 的行为）

- **回归原因**：1.0.9.3 引入的「数据超过 25 秒未更新即判失效」是错的。车机热点没有外网，
  上车后请求必然失败；旧版 v1.0.7.x 的 `tick()` 是无条件重发 `latest`（最后一次成功的真实值），
  所以车上一直显示出发前取到的正确温度。加入过期判定后 25 秒就中断，表现为 0℃/不变。
- **恢复**：只有"从来没取到过"（`latest == nil` 且无缓存）才省略温度字段；其余情况继续重发
  最后一次成功的真实值。温度本身十几分钟才变，重发旧值不等于造假。
- 保留 1.0.9.3/1.0.9.4 的正确部分：每 10 秒推送、推送前 1.5 秒预取、失败重试一次、
  取整四舍五入、文本与图标同源（`twcChinese`）。
- 移除 `staleLimit` 常量。

### iOS 1.0.9.4（Build 30）— 修 0℃ 与「两页天气不一致」

- **不再发 `"?"`**：实测车机把 `currentTemp` 当整数 `atoi` 解析，`"?"` 被显示成 **0℃**。
  失效时改为**整个温度/天气字段都不下发**（只保留 `altitude`、`pubDate` 与 `code:"44"` 未知图标），
  让车机保留上一次的真实值，而不是被 0 覆盖。
- **文本与图标同源**：`weather` 原来由 WMO 码查表（能出「阵雨」），`code` 由 TWC 码查表，
  两套表并存导致「主界面晴转、投屏界面阵雨」自相矛盾。现在文本改为 `twcChinese(code)`，
  与图标码同源，必然一致。
- 缓存载入时若缺少时间戳，按"刚取到"处理，避免有缓存仍被判过期而显示为空。

### iOS 1.0.9.3（Build 29）— 天气改为「预取 + 重试 + 问号」

- **每 10 秒推送，推送前 1.5 秒预取**：定时器改为每秒驱动，周期结束前 1.5 秒发起本周期取数，
  保证 10 秒那一帧发出去的是刚取到的数据，而不是上一周期的旧值。
- **失败重试一次**：请求失败后 0.8 秒重试；两次都失败本周期标记为失败。
- **失败投递问号，不再静默/不再造假**：数据缺失或超过 25 秒未更新时，下发
  `currentTemp/weather/highTemp/lowTemp/humidity/pressure/visibility/wind/aqi/uv = "?"`、
  `code = "44"`（TWC 未知图标）；海拔照常实时更新。
- 位置移动超过 500 米立即重取，不等下个周期。
- AQI 单独按 5 分钟缓存，避免每 10 秒翻倍请求。
- 取数频率约 8640 次/天，在 Open-Meteo 免费额度（10k/天）内。

### iOS 1.0.9.2（Build 28）— 天气温度修正

- **不再下发伪造的 20℃/晴**：连车机热点时手机没有外网，首次请求必然失败，旧逻辑会用
  `buildPlaceholder()` 造一个 20℃ 晴并每 10 秒重复下发——这是"温度不对"的直接原因。现在失败就保持静默。
- **新增天气缓存**：成功取到后存 `UserDefaults`（`koveWeatherCache`），下次启动先载入缓存再尝试刷新，
  离线时显示上一次的真实天气，而不是 20℃。
- **取整改四舍五入**：`currentTemp` / `highTemp` / `lowTemp` / `humidity` / `pressure` 原用 `intValue`
  截断（23.9→23、-0.6→0），改为 `rounded()`。
- 删除 `buildPlaceholder()`。

### iOS 1.0.9.1（Build 27）— 基线升级到上游 1.0.9

- **合并上游 `v1.0.9`**：九号自动启动与回连、浏览器回连、仪表自动启动（极核/春风/九号/台铃/首驱）、
  新增 kove650 / kove450RR / 800X 旅行版(23/24) / 首驱 5 寸与 6.2 寸等车型。
- **上游已收编我们的 EY 实现**（`Kove800XEYOutput` + `.kove800XHard`，592×800，提示按 ESC 进投屏页）。
  本分支仍以自研 `.kove` 输出为主入口（含天气/海拔、自动启停、安全区 770），
  上游那份同功能入口在菜单里隐藏，避免两条同名。
- `HeadUnitOutput.kove` 的持久化值从 12 改为 **100**（上游 0–49 已占满）；升级后首次打开
  **需要重新选一次「凯越 800X 硬汉」**（旧值 12 会落到「春风 700MT」）。
- 输出设置页改用上游的 `headUnitConnectionSections()` 组合方式，`.kove` 分支接回其 switch。
- 我们的 EY 输出类改名为 `KoveEYOutput`（上游 `Kove24Output.swift` 里也有个 `KoveOutput`）。
- README 系列采用上游 1.0.9 版本；本分支文档仍在 `docs/`。

### 结论记录（2026-12-03）

- **多客户端限制实测定论**：车机热点不接受第二个 Wi-Fi 客户端（AP 层拒绝，非 TCP 会互斥）；
  官方 App 内无任何「客户端数量」文案或常量，判定为仪表固件限制。

- **仪表切页无远程指令**：Mac 直连车机对 `11113` 发送 75 组命令（mirror/page/screen/switch/
  display/navi/show/open… 及 ESC 按键模拟）全部静默，仪表停在主界面；`11112` 拒绝连接；
- 官方 App 的「投屏导航界面打开成功」实为 uni-app 插件回调，指向手机端 `NaviActivity`/
  `RouteActivity`，与仪表页无关；
- 因此「切页测试」入口已从 App 移除（见 1.0.7.7），镜像页只能手动长按 ESC。
  详见 `docs/kove/protocol.md` §10.2。

### iOS 1.0.7.7（Build 26）

- **移除 1.0.7.5 / 1.0.7.6 的「切页测试」入口**：按钮（mirror type 1/2/3/0）、端口选择（11113/11112）、
  「连接后自动发送 type」「推流前先发 type」两个字段，以及背后的扫描/临时连接代码全部删除；
- 投屏行为回到 1.0.7.4：592×800、安全区 770、天气只推当前位置（每 10 秒）；
- 触发推流前的 1.5 秒延迟一并去掉，恢复"连上控制通道即起流"；
- 结论见 `docs/kove/protocol.md` §10.2：车机无切页指令，镜像页需手动长按 ESC。

### iOS 1.0.7.4（Build 23）

- **天气改为只推当前位置的实时天气**：不再下发 7 天 `forecastList`，`forecast_days` 由 7 改为 1。
  仪表主界面展示温度/天气/湿度/风/气压/能见度/AQI/海拔与当日高低温，不受影响。
- 删除随之失效的 `forecastList(daily:)`、`twcText(_:)`、`weekday(_:)` 与兜底报文中的预报字段。
- Android 侧沿用原报文，本次不改。
- **验证状态更新**：iOS 与 Android 均已在 800X 实车出画（Android 画面源为 CarWith/Car+ 的 CarLife）。
- 详细变更说明（行为对比、验证、回滚）：[docs/releases/1.0.7.4.md](docs/releases/1.0.7.4.md)。

### 构建与产物（iOS / Android）

- **统一产物命名**，版本号由 CI 从构件读取，不再手写文件名：
  - iOS：`CarWithin-<CFBundleShortVersionString>-unsigned.ipa`（如 `CarWithin-1.0.7.3-unsigned.ipa`）；
    注入配件认证后为 `CarWithin-<版本>-identity.ipa`。
  - Android：`CarWithin-Android-<versionName>-debug.apk`（如 `CarWithin-Android-1.0.7-kove9-debug.apk`）；
    本地 release 为 `CarWithin-Android-<版本>.apk`。
- **统一输出目录**：两端产物先落本地 `dist/ios/`、`dist/android/`（已进 `.gitignore`），
  再上传 artifact 并强推到 `artifacts` / `android-artifacts` 分支；分支根目录保持平铺单文件。
- artifact 名称同步带版本号（`CarWithin-<版本>-unsigned`、`CarWithin-Android-<版本>-debug`），
  下载时不再出现同名覆盖。
- 工作区根目录整理出 `dist/`（产物）与 `archive/`（历史与厂商原件），根目录只留仓库与资料。
- 文档：`docs/TOOLING.md` 新增 §4.1「产物命名与目录」；`docs/KOVE-800X.md` §3 构建命令同步新路径。
- **基线标签**：`v1.0.7.3` 已打（首个 iOS/Android 双端齐备且通过 800X 实车回归的版本），
  后续如出现回归问题可直接回退到此 tag。

---

## 2026-12-02

### iOS 1.0.7.3（Build 22）

- **修复车机天气图标**：天气 `code` 改为官方 App 同款 Weather.com/TWC 图标码
  （晴 32/31、少云 34、多云 30、阴 26、雨 11/12/40、雪 14/16/42、雷雨 4）。
  此前直接发送 Open-Meteo 的 WMO 码，车机按 TWC 表解释导致图标错位（一直显示雨天）。
- 按官方报文补齐字段：`forecastList`（7 天）、`aqi`、`visibility`、`pressure`、
  `wind`（中文风向 + 风级）、`uv`（弱/中等/强…）；AQI 来自 Open-Meteo 空气质量接口。
- 请求失败时保留上一份天气，不再发送缺字段的兜底报文。
- **实车回归通过**：iPhone + 凯越 800X，按验收清单验证握手/出画/30fps/声音、592×770 安全区、
  天气/海拔、Wi-Fi 自动启停、测试图、日志导出、画中画，暂未发现问题；
  长时间连续运行、反复断连重连与其他固件批次仍未覆盖。

### iOS 1.0.7.2（Build 21）

- 「凯越 800X 硬汉」移到输出方式「凯越」分组下第一位。
- 文档补充构建/签名/安装工具手册。

### iOS 1.0.7.1（Build 20）

- **合并上游 CarWithin v1.0.7**（含 1.0.6）：保留全部上游车型、BMS、九号蓝牙、
  CarPlay 显示区域、画中画修复等改动。
- 凯越 EY 输出（11111/11113、MIRROR_START、H.264 592×800）保持不变；
  `.kove` 的持久化 rawValue 保持 12。
- 上游吸收了我们此前提交的 BMS 骑行记录（`ANTBMSRideRecords` / `ANTBMSSessionStatistics`），
  本分支改用上游实现。
- 合并上游 `CarPlay 显示区域` 与凯越安全区逻辑；Android 树保持 fork 版本。

### Android 1.0.7-kove9（versionCode 12）

- EY 输出对齐真机：`MIRROR_START` → 裸 13 字节 `OK` → 视频；解析 `0x0F` 心跳；
  收到 OK 前不推流；每 30 帧补 `0x06 WIDTH_HEIGHT`（高在前）；断线重连并补发 `activate`。
- 默认编码画布 592×770、30fps、H.264；画布 320–1200 可调，支持显示区域预设与自定义四边留白。
- 天气/海拔：Open-Meteo，TWC 图标码 + 7 天预报，每 10 秒下发（55 秒刷新）；定位权限引导与失败重试。
- 自动启停：`NetworkCallback` + 本机/网关 `192.168.13.x` 检测，运行中每 5 秒复查，连续 2 次失败停止。
- CarLife 来源：小米 CarWith 4.1（七通道 + 加密 + 竖屏画布）与 OPPO Car+ 4.0 方言。
- 调试包支持自定义车机地址，配合 `adb reverse` 连接电脑假车机；release 包隐藏该入口。
- 日志 200 条 + 系统分享导出；MediaProjection 屏幕镜像自 kove6 起移除，仅保留 CarLife 来源。
- 构建：AGP 9.2.1 / compileSdk 37 / targetSdk 36 / JDK 21；
  CI `android.yml` 产物发布到 `android-artifacts` 分支。

#### 同日迭代

| 版本 | 内容 |
|---|---|
| `1.0.7-kove` | 基于上游 `android-v1.0.7` 增加凯越 EY 输出（11111/11113） |
| `1.0.7-kove2` | 天气/海拔、界面提示、画布设置 |
| `1.0.7-kove3` | 新增 MediaProjection 屏幕镜像 → EY |
| `1.0.7-kove4` | 画面来源选择；CarLife 模式拉起 CarWith 并按 4.1 握手 |
| `1.0.7-kove5` | CarWith 4.1 出画；592×800 竖屏；release 签名包 |
| `1.0.7-kove6` | 移除 MediaProjection，仅保留 CarLife 来源 |
| `1.0.7-kove7` | 取消「开始投屏」，启动 CarLife 自动投送；默认画布 592×770 |
| `1.0.7-kove8` | 定位权限/天气重试/GPS 海拔；自动启停；CarWith 30fps |
| `1.0.7-kove9` | 当前版本：TWC 天气码 + 7 天预报、5 秒停止巡检、日志导出 |

---

## 2026-11-30

### iOS 1.0.5.18（Build 18）

- Wi-Fi 重连后允许立即重试自动启动，不再等待冷却时间。

### iOS 1.0.5.17（Build 17）

- 新增「连接车机 Wi-Fi 自动启动 / 断开后自动停止」：通过 `192.168.13.x` 网段 + TCP 11113 探测，
  不依赖 SSID；手动停止后抑制自动重启。

---

## 2026-11-29

### iOS 1.0.5.16（Build 16）

- 修复自定义安全区预设切换后高度不生效。

### iOS 1.0.5.15（Build 15）

- 输出设置新增：编码画布宽/高、安全区预设（完整 800 / 770 / 自定义）、天气开关、
  连接日志（查看/导出）、显示测试图、恢复默认。

---

## 2026-11-28

### iOS 1.0.5.14（Build 14）

- 天气/海拔改为每 10 秒下发（Open-Meteo 约 60 秒拉取并缓存）。
- 11113 控制通道断开后，下次天气更新自动重连并补发 `activate`。

### 文档与工具

- 新增 `docs/kove/` 协议与逆向资料、假车机 `Tools/kove/mac_headunit/`、
  轨迹导出 `Tools/kove/fetch_kove_track.py`。

---

## 2026-11-27

### iOS 1.0.5.13（Build 13）及更早

- 新增凯越 EY 输出 `KoveOutput`（H.264 592×800@30、`MIRROR_START`、11111/11113）。
- CarPlay 安全区调至 592×770（底部 30），输出菜单改名「凯越 800X 硬汉」。
- 天气/海拔先按每分钟刷新；修复 `Data.removeFirst` 导致的崩溃。
- GitHub Actions 构建未签名 IPA 并发布到 `artifacts` 分支。

---

