# 变更记录（CHANGELOG）

汇总 iOS 与 Android 两条实现的功能、优化与构建变更。版本规则见 [docs/README.md](docs/README.md#维护约定)。

- iOS：`1.0.7.x`，`CFBundleShortVersionString` / `CFBundleVersion` 同步递增。
- Android：`1.0.7-koveN`，`versionCode` 同步递增。

---

## 2026-12-03

### 结论记录（2026-12-03，无代码变更）

- **仪表切页无远程指令**：Mac 直连车机对 `11113` 发送 75 组命令（mirror/page/screen/switch/
  display/navi/show/open… 及 ESC 按键模拟）全部静默，仪表停在主界面；`11112` 拒绝连接；
- 官方 App 的「投屏导航界面打开成功」实为 uni-app 插件回调，指向手机端 `NaviActivity`/
  `RouteActivity`，与仪表页无关；
- 因此 1.0.7.5/1.0.7.6 的「切页测试」入口保留为诊断工具，结论是否定的：镜像页需手动长按 ESC。
  详见 `docs/kove/protocol.md` §10.2。

### iOS 1.0.7.6（Build 25）

- 切页测试补充两条新路径（1.0.7.5 实测 `mirror type=1/2/3` 推流后发送无效）：
  - **推流前先发**：新增「推流前先发 type」，在 11113 连上后、连 11111 之前发 `{"fun":"mirror","type":N}`，再延迟 1.5 秒起流；
  - **一键扫描**：按序尝试 `fun ∈ {mirror,page,screen,switch,display,navi,show,open} × type ∈ {1,2}` 共 16 组，间隔 1.2 秒，日志带序号，仪表跳页即可定位组合。
- 依据：官方 App dex 中存在中文字符串「投屏导航界面打开成功」，说明存在打开投屏页的成功路径，只是命令名或时机与已试的不同。

### iOS 1.0.7.5（Build 24）

- 新增「切页测试（实验）」：输出设置里可直接发送 `{"fun":"mirror","type":1/2/3/0}`，
  用于验证车机是否存在“自动进镜像页”指令；探测端口可选 11113（复用控制通道）或 11112（临时连接）。
- 新增「连接后自动发送 type」：填了数字则在收到车机 `OK` 后自动发一次，便于骑行前无人值守测试。
- 回包会写入连接日志（EY 帧按 JSON 解析，非 JSON 则打印原始前 120 字节）。
- 仅用于验证，不改变现有投屏行为；不影响 592×800 / 安全区 770。
- 背景：官方 App 1.1.7 里没有独立切页指令，`{"fun":"mirror","type":"0"}` 只在停止时出现；
  `type` 的其它取值是否触发进页需实车确认（见 `docs/kove/protocol.md` §10）。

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

