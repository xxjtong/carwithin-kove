# CarWithin 凯越 800X 定制说明（相对上游）

> 上游：<https://github.com/xmz28/CarWithin>  
> 本仓库：<https://github.com/xxjtong/carwithin-kove>（公开分支，AGPL-3.0-only）  
> 基线：本仓库首个提交 `ea7103d`（上游 iOS 版快照）  
> 当前：iOS `1.0.9.15`（已合并上游 `v1.0.9`）；Android 仍为 `1.0.7-kove9`（上游 Android 1.0.9 待合并，见 `docs/kove/android-port.md`）

本文档把本仓库相对上游 iOS 版的**全部定制**整理成可审计清单。

> 1.0.7 合并说明：BMS 骑行记录（`ANTBMSRideRecords`、`ANTBMSSessionStatistics` 及 `ANTBMSController` 接入）
> 已进入上游主线，本仓库直接使用上游实现；凯越 EY 输出、安全区、天气与自动启停仍为本地定制。协议细节见
[`docs/kove/protocol.md`](kove/protocol.md)，使用说明见
[`docs/KOVE-800X.md`](KOVE-800X.md)，构建/签名/安装见
[`docs/TOOLING.md`](TOOLING.md)。

---

## 1. 定制目标

让 CarWithin 在不使用凯越官方 App 的情况下，把 iPhone 的 CarPlay 直接投到
凯越 800X“硬汉”仪表：

- 车机 AP：`192.168.13.1`，2.4GHz，单客户端；
- 视频：TCP `11111`，EY 帧头 + H.264；
- 控制：TCP `11113`，EY 帧头 + JSON；
- 画面：592×800 @30fps H.264，CarPlay 可视区 592×770；
- 天气/海拔：每 10 秒通过 11113 发送；
- 本机 CarPlay 由 CarWithin 的虚拟显示接收，再转发到车机。

---

## 2. 功能总览

| 功能 | 状态 | 入口 |
|---|---|---|
| 凯越 800X 输出 | 已完成 | 输出方式 → 凯越 800X 硬汉 |
| EY 11111/11113 协议 | 已完成 | `KoveOutput` |
| 592×800 画布 / 592×770 安全区 | 已完成 | 输出设置 |
| 自定义安全区预设 | 已完成 | 完整 800 / 770 / 自定义 |
| 天气/海拔 10 秒刷新 | 已完成 | 输出设置开关 |
| 11113 断线重连 | 已完成 | 自动 |
| 静态测试图 | 已完成 | 显示测试图 |
| 日志查看/导出 | 已完成 | 输出设置 → 工具 |
| Wi-Fi 自动启动/停止 | 已完成 | 输出设置 → 自动化 |
| GitHub Actions 未签名 IPA | 已完成 | `.github/workflows/build.yml` |
| 轨迹点导出 | 工具 | `Tools/kove/fetch_kove_track.py` |
| Android 凯越输出 | 已完成 | 输出设置 → 凯越 800X 硬汉 |
| 油耗/续航计算 | 文档 | `docs/kove/reference/10-track-data-analysis.md` |

### 2.1 Android 对应实现（1.0.7-kove9）

| iOS 定制 | Android 实现 | 状态 |
|---|---|---|
| 凯越 EY 输出 | `KoveConnection.java`，11111/11113、MIRROR_START/OK/心跳、30 帧补 0x06 | 已完成 |
| 592×770 画布 | 编码画布设置（默认 592×770，可改 320–1200） | 已完成 |
| 592×770 安全区 | 显示区域预设「安全区 592×770」（底部 30px） | 已完成 |
| 天气/海拔 10 秒 | `KoveWeather.java`，字段对齐 iOS，55 秒刷新，开关可关 | 已完成 |
| 11113 断线重连 | 下次天气更新自动重连并补发 activate | 已完成 |
| 连车机 Wi-Fi 自动启动 | NetworkCallback + 192.168.13.x 检测，失败补查 3 次 | 已完成 |
| 断开自动停止 | 同上，Wi-Fi 断开自动停止投送 | 已完成 |
| 日志查看/导出 | 诊断 → 连接日志，200 条 + 系统分享导出 | 已完成 |
| 静态测试图 | 沿用 Android 动态测试图（按当前画布编码） | 等价实现 |
| 自定义安全区 | 显示区域四边可调 + 凯越预设 | 已完成 |
| 恢复默认 | 恢复凯越默认设置（画布/天气/自动/显示区域） | 已完成 |
| CarWith 4.1 竖屏 | 592×800 车机 UI 出画（需 CarLife+ 组件） | 已完成 |

Android 侧不适用 CarPlay 虚拟显示、CarPlay 夜间模式与静态 592×800 H.264 测试图，
用「编码画布 + 显示区域 + 动态测试图」等价替代。调试包额外提供「车机地址（调试）」，
可用 `127.0.0.1` + `adb reverse` 连接电脑假车机。

### 2.2 优化记录

| 端 | 优化 | 版本 |
|---|---|---|
| iOS | 合并上游 1.0.7（1.0.6+1.0.7），保留 EY 输出；骑行记录改用上游实现 | 1.0.7.1 |
| iOS | 「凯越 800X 硬汉」移到「凯越」分组第一位，减少选错 | 1.0.7.2 |
| iOS | 天气图标改用官方 TWC 码并补齐 forecastList/aqi/visibility/pressure | 1.0.7.3 |
| iOS | 天气去掉 7 天 forecastList，只推当前位置实时天气 | 1.0.7.4 |
| iOS | 合并上游 v1.0.9；`.kove` 持久化值 12→100；EY 输出类改名 `KoveEYOutput` | 1.0.9.1 |
| iOS | 自动启停：192.168.13.x + 11113 探测；断线立即重试 | 1.0.5.17 / .18 |
| iOS | 天气 10 秒下发；11113 断线自动重连 | 1.0.5.14 |
| Android | EY 握手对齐真机：先 MIRROR_START 等 OK、心跳、30 帧补 WIDTH_HEIGHT | kove |
| Android | 天气 TWC 码 + 7 天预报、定位权限重试、失败回退 | kove2~kove9 |
| Android | 自动启停：网关检测 + 运行中 5 秒复查、连续 2 次失败停止 | kove4/kove9 |
| Android | CarWith 4.1 七通道 + 加密 + 竖屏画布；移除 MediaProjection | kove6/kove8 |
| Android | release 签名包、日志导出、debug 车机地址 | kove5/kove9 |
| 构建 | iOS 用 macos-15 runner；Android 用 SDK 37 + build-tools 36.0.0 | CI |

---

## 3. iOS 代码改动

### 3.1 `App/NativeReceiver.swift`（主要新增）

新增 `KoveOutput`：

- `NWConnection` 连接 `192.168.13.1:11113`（控制）和 `11111`（视频）；
- 11111 帧：`AA BB CC` + func + seq u16 LE + checksum u16 LE + len u32 LE + payload；
  - func `0x00` VIDEO：4 字节小端时间戳 + Annex-B H.264；
  - func `0x04` MIRROR_START；
  - func `0x05` MIRROR_STOP；
  - func `0x06` WIDTH_HEIGHT；
  - func `0x0F` ACK/心跳；
- 发送顺序：MIRROR_START → 读取 13 字节 OK → 发送 592×800 参数 → H.264；
- 解析 OK：`OK 50 02 20 03 50 02 20 03 1e d0 07`（592×800、30fps、2000kbps）；
- 视频断线/关键帧请求：`requestKeyframe`；
- 控制通道：
  - `activate`、`weather`、`funSwitch`；
  - 控制断开后下次天气更新自动重连；
  - 控制超时/错误日志；
- 画布尺寸不再硬编码，`start(width:height:)` 接收设置值；
- 静态测试图：内置 592×800 H.264，10 秒循环，期间丢弃 CarPlay 帧，结束后请求关键帧；
- 所有 `Data.removeFirst` 改为 `Data(buffer.dropFirst())`，避免 `startIndex` 导致崩溃。

新增 `KoveWeatherProvider`：

- `CLLocationManager` 获取海拔；
- Open-Meteo 获取温度/湿度/天气/风/紫外线/日出日落；
- 每 10 秒发送一次天气/海拔（有缓存，API 约 60 秒拉一次）；
- 组装官方同款字段：`pubDate`、`code`（**TWC 图标码**，晴 32/31、多云 30/29、阴 26）、
  `weather`、`wind`（中文风向+风级）、`uv`、`visibility`、`pressure`、`aqi`（1.0.7.4 起不再下发 7 天 `forecastList`）；
- 天气/海拔开关关闭时不启动 Provider。

新增 `NativeReceiver` 入口：

- `kove` / `koveWeather` 实例；
- 启动时根据 `configuration.koveEnabled` / `koveWeatherEnabled` 启停；
- `showKoveTestPattern()` 供设置页调用。

### 3.2 `App/ReceiverViewController.swift`

- `HeadUnitOutput` 增加 `.kove`，菜单标题“凯越 800X 硬汉”；
- 输出设置页 `.kove` 分支从空数组改为 `koveOutputSections()`；
- 新增设置项：
  - 编码画布宽/高（默认 592×800，非 592×800 警告）；
  - CarPlay 安全区预设（完整 800 / 770 / 自定义）；
  - 安全区高（默认 770，顶部固定 0，底部 = 画布高 − 安全区高）；
  - 天气/海拔 10 秒刷新开关；
  - 连接车机 Wi-Fi 自动启动；
  - 断开后自动停止；
  - 查看日志 / 导出日志；
  - 显示测试图（固定 592×770，10 秒）；
  - 恢复默认（592×800 / 770 / 天气开 / 自动化关）。
- `planDisplay` 的 `.kove` 使用 `koveCanvasSize()`；
- `configureDisplay` 写入 `koveCanvasWidth/Height/SafeHeight/WeatherEnabled`；
- 自动化：
  - `NWPathMonitor` 监听 Wi-Fi；
  - 本机 IP `192.168.13.x` + TCP `11113` 探测；
  - App 前台/回到前台自动启动（延迟 2 秒等 DHCP）；
  - Wi-Fi 断开 / IP 离开网段（连续 2 次）自动停止；
  - 手动停止后抑制自动重启，Wi-Fi 重连后恢复；
  - 日志记录自动启动/停止原因。
- 日志：复用现有 `logPage()`，新增 `exportLog()` 分享。

### 3.3 `App/ReceiverConfiguration.swift`

新增：

```swift
var koveEnabled = false
var koveCanvasWidth = 592
var koveCanvasHeight = 800
var koveSafeHeight = 770
var koveWeatherEnabled = true
```

### 3.4 `App/CarPlayInfo.swift`

- `.kove` 安全区不再硬编码 `top=0,bottom=30`；
- 改为 `originY=0`、`height=config.koveSafeHeight`、`width=config.width`；
- 默认 592×800 画布 / 592×770 可视区。

### 3.5 `App/Info.plist`

- `CFBundleShortVersionString`：`1.0.9.15`
- `CFBundleVersion`：`41`
- 定位权限说明加入“读取 Wi-Fi 名称、海拔和本地天气”。

### 3.6 `.github/workflows/build.yml` / `android.yml`

- macOS 15 + Xcode；`xcodebuild` 未签名 Release IPA；打包 `Payload/TDSCarKit.app`；
- 安卓侧 Ubuntu + JDK 21 + SDK 37，`assembleDebug`；
- 产物统一命名并落 `dist/ios/`、`dist/android/`（版本号从 `Info.plist` / `versionName` 读取，
  规则见 `docs/TOOLING.md` §4.1）；
- 上传 artifact，并强制推送到 `artifacts` / `android-artifacts` 分支（根目录平铺单文件）；
- `permissions: contents: write`；这样可绕过 Azure artifact 下载重置。

### 3.7 `.gitignore`

排除：

- `build/`、`Payload/`、`dist/`、`out/`、`*.ipa`、`*.apk`；
- 身份文件 `certificate.p7b`、`leaf.cer`、`private.x963`；
- pcap/H.264 证据；
- `.DS_Store`。

---

## 4. 设置与持久化

| UserDefaults key | 默认 | 说明 |
|---|---|---|
| `headUnitOutputV2` | 浏览器 | 输出方式，Kove 为对应枚举值 |
| `koveCanvasWidth` | 592 | 编码画布宽 |
| `koveCanvasHeight` | 800 | 编码画布高 |
| `koveSafeHeight` | 770 | CarPlay 安全区高 |
| `koveWeatherEnabled` | true | 10 秒天气/海拔 |
| `koveAutoStart` | false | 连车机 Wi-Fi 自动启动 |
| `koveAutoStop` | false | 断开自动停止 |
| `carPlayAppearance` | 0 | 跟随系统/白天/夜间 |

### 4.1 Android SharedPreferences（`projection`）

| Key | 默认 | 说明 |
|---|---|---|
| `kove_canvas_w` / `kove_canvas_h` | 592 / 770 | 编码画布 |
| `kove_weather` | true | 天气/海拔 10 秒下发 |
| `kove_auto_start` | false | 连车机 Wi-Fi 自动连接并投送 |
| `kove_auto_stop` | false | Wi-Fi 断开自动停止 |
| `kove_host` | `192.168.13.1` | 车机地址（仅 debug UI 可改） |
| `output_area_KOVE` | `0,0,0,0` | 显示区域（左,右,上,下） |

修改画布/安全区/天气/自动化后，重启 CarPlay 生效；自动启停为运行时逻辑。

---

## 5. 工具与文档

| 路径 | 内容 |
|---|---|
| `docs/README.md` | 文档索引与维护约定 |
| `CHANGELOG.md` | iOS / Android 统一变更记录 |
| `docs/KOVE-800X.md` | 使用手册：iOS / Android、构建/签名、限制 |
| `docs/TOOLING.md` | 构建、CI、签名、安装、上游合并完整命令（§4.1 产物命名与目录） |
| `dist/ios/` `dist/android/` | 本地产物目录（不入库）：IPA、APK |
| `docs/kove/android-port.md` | Android 移植说明与验证记录 |
| `docs/kove/protocol.md` | EY 协议详细参考 |
| `docs/kove/protocol.docx` | Word 版协议 |
| `docs/kove/reference/01–10` | 逆向摘要、方案 A、固件、OS、二维码、抓包、发送端、轨迹/油耗 |
| `docs/kove/reference/index.md` | 资料索引 |
| `Tools/kove/kove_sender.py` | EY H.264 发送端原型 |
| `Tools/kove/probe_gauge.py` | 11111/11113 被动读取 |
| `Tools/kove/ble_scan.swift` | macOS BLE 扫描 |
| `Tools/kove/make_qr.swift` | 测试二维码生成 |
| `Tools/kove/fetch_kove_track.py` | 轨迹点导出（账号 API） |
| `Tools/kove/mac_headunit/` | 假车机 TCP/BLE 源码 |

---

## 6. 与上游的差异/边界

- 本仓库已合并上游 `v1.0.7`：其他车型、BMS、CFMOTO、ThinkerRide BLE 等改动全部保留；
- 凯越路径是独立 EY H.264 30fps，不是上游的 JPEG 10fps/ThinkerRide BLE；
- 上游 Android 版是 **CarLife 接收**，不是 CarPlay；Android 凯越输出已实现
  EY 直连、画布/安全区、天气、自动启停、日志导出，见
  [`docs/kove/android-port.md`](kove/android-port.md)；
- 定制 IPA 依赖私有 CarPlay/MFi 能力，不能上 App Store；
- 签名后的 IPA 绑定签名者 Apple ID/UDID，分享请用未签名 IPA。

---

## 7. 安全与隐私

- 仓库不含 Wi-Fi 密码、仪表 MAC、activeKey、pcap/H.264、签名身份；
- 文档中的二维码/凭证字段已脱敏；
- 轨迹/油耗接口使用账号登录，密码/Token 不应写入仓库；
- 生产 API 为 HTTP 明文，注意网络环境。

---

## 8. 版本历史

| 版本 | 内容 |
|---|---|
| 1.0.9.1 | 基线升级到上游 1.0.9；上游已收编我们的 EY 实现（`.kove800XHard`），本分支仍用 `.kove`（rawValue 100） |
| 1.0.9.2–9.5 | 天气/海拔链路重做：去除伪造兜底、加缓存、预取重试、恢复"重发上次成功值" |
| 1.0.9.6–9.8 | 调度收敛：固定推送 10 秒 / 查询 60 秒；删除网络与位移启发式 |
| 1.0.9.9–9.10 | 打开 App 即预热；逻辑收进 `KoveWeatherProvider`，上游文件零改动 |
| 1.0.9.11 | 断联 180 秒自动停止 + 视频失败日志去重 |
| 1.0.9.12 | WMO→TWC 映射按 IBM 官方表修正（6 处） |
| 1.0.9.13 | 节奏：定位 60 秒 / 天气 900 秒 / 推送 60 秒；修 `detach()` 导致二次投屏不推送 |
| 1.0.9.14 | 视频通道断线自愈（1 秒重连，最多 6 次）；`handleOK` 幂等；缓冲上限 256KB |
| 1.0.9.15 | 设置页天气节奏文案与实际一致（无逻辑改动） |
| 1.0.7.4 | 天气只推当前位置实时天气，去掉 7 天 forecastList |
| 1.0.7.3 | 天气按官方 TWC 图标码映射，补齐 forecastList/aqi/visibility/pressure |
| 1.0.7.2 | 凯越输出入口移到「凯越」分组首位 |
| 1.0.7.1 | 合并上游 1.0.7（保留 EY 输出；BMS 骑行记录改用上游） |
| 1.0.5.13 | 凯越输出、592×770 安全区、天气/海拔 |
| 1.0.5.14 | 天气 10 秒、11113 断线重连 |
| 1.0.5.15 | 画布/安全区设置、天气开关、日志、测试图 |
| 1.0.5.16 | 自定义安全区预设修复 |
| 1.0.5.17 | Wi-Fi 自动启动/停止 |
| 1.0.5.18 | Wi-Fi 重连立即重试 |
| Android 1.0.7-kove | 基于上游 android-v1.0.7 的 EY 输出 |
| Android 1.0.7-kove2 | 天气/海拔、界面提示、画布设置 |
| Android 1.0.7-kove3 | 新增 MediaProjection 屏幕镜像 → EY（不依赖 CarLife/CarWith） |
| Android 1.0.7-kove4 | 新增画面来源选择；CarLife 模式拉起 CarWith 入口并按 4.1 方言握手 |
| Android 1.0.7-kove5 | CarWith 4.1 出画；按 800X 请求 592×800 竖屏；提供 release 签名包 |
| Android 1.0.7-kove6 | 移除 MediaProjection 屏幕镜像及入口，仅保留 CarLife（CarWith/Car+）来源 |
| Android 1.0.7-kove7 | 取消输出设置「开始投屏」，首页启动 CarLife 自动投屏；默认画布 592×770 |
| Android 1.0.7-kove8 | 定位权限申请/天气重试/GPS 海拔；自动启停全流程；CarWith 30fps 请求 |
| Android 1.0.7-kove9 | 天气图标改 TWC 码 + 7 天预报；5 秒断网巡检连续 2 次自动停止 CarLife |

---

## 9. 代码审计入口

```bash
# 全部定制 diff（相对基线）
git diff ea7103d..HEAD --stat
git diff ea7103d..HEAD -- App/NativeReceiver.swift App/ReceiverViewController.swift \
  App/ReceiverConfiguration.swift App/CarPlayInfo.swift App/Info.plist

# Kove 协议/工具
git show HEAD:docs/kove/protocol.md
git show HEAD:Tools/kove/kove_sender.py
```
