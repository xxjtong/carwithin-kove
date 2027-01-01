# CarWithin · 凯越 800X 定制版（Kove 800X fork）

本仓库是 [CarWithin](https://github.com/xmz28/CarWithin) 的**单车型定制分支**，面向凯越 800X 仪表的 EY（易连/Eryanet）Wi-Fi 投屏协议。

> 上游 CarWithin 的通用功能、其他车型支持、BMS 等请参考上游 README。
> 本分支只维护“凯越 800X + EY H.264”这一条路径，**已合并上游 1.0.7**；
> 上游的「凯越 800X（ThinkerRide）」是另一套协议，与本分支的「凯越 800X 硬汉」并存；
> 菜单顺序为「凯越」分组下第一位。构建/签名/安装的完整命令见 [TOOLING.md](TOOLING.md)，
> 文档索引见 [docs/README.md](README.md)，版本与优化记录见 [CHANGELOG.md](../CHANGELOG.md)。

---

## 1. 当前版本

| 项目 | 值 |
|---|---|
| iOS 显示版本 | **1.0.9.15** |
| iOS Build | 41 |
| Android 版本 | **1.0.7-kove9**（versionCode 12） |
| 基线 | CarWithin 1.0.7（已合并上游 `v1.0.7`） |
| 输出菜单名 | **凯越 800X 硬汉** |
| iOS 编码 | H.264 Main，**592×800 @30fps**，约 2000kbps |
| Android 编码 | H.264，默认 **592×770**，可调 320–1200 |
| 车机协议 | EY：TCP **11111**（视频）+ **11113**（控制） |
| CarPlay 安全区 | **592×770**（顶部 0，底部 30） |
| 天气/海拔 | **每 10 秒**刷新 |
| 实车验收 | 1.0.7.3 已回归通过（2026-12-03）；1.0.9.12 起已在车机验证出画、天气帧、图标随 code 变化；1.0.9.13–1.0.9.15 的节奏调整与断线自愈待实车验证 |
| 基线标签 | `v1.0.7.4`（最近一次双端实车验过的基线，回退用）；`v1.0.9.1`–`v1.0.9.15` 尚未打标签 |

版本规则：跟随上游主版本 + 本分支补丁号（上游 1.0.9 → 本分支 1.0.9.1、1.0.9.2……），`CFBundleVersion` 同步 +1。

---

## 2. 相对上游 1.0.7 的定制

### 代码

| 文件 | 改动 |
|---|---|
| `App/NativeReceiver.swift` | 新增 `KoveOutput`（EY 会话/推流）、`KoveWeatherProvider`（天气/海拔）；在 `NativeReceiver` 启动/停止/`media.onVideo` 中接入 |
| `App/ReceiverViewController.swift` | `HeadUnitOutput` 增加 `.kove`，菜单名「凯越 800X 硬汉」；`planDisplay` 固定 592×800/30/H.264；`configureDisplay` 设置 `koveEnabled` |
| `App/ReceiverConfiguration.swift` | 新增 `koveEnabled` |
| `App/CarPlayInfo.swift` | 凯越输出时 CarPlay 安全区 592×770（顶 0/底 30），Dock 不被仪表底栏完全遮住 |
| `App/Info.plist` | 定位说明改为“读取 Wi-Fi 名称、海拔和本地天气” |
| `App/Info.plist` | 版本 1.0.9.15 / Build 41 |

### 协议行为

`KoveOutput` 按实测车机行为实现：

1. 连接 `11113`，发 `{"fun":"activate","type":"1"}`；
2. 连接 `11111`，**先发 `MIRROR_START`**（592×800），车机回**裸 13 字节 OK**；
3. 按 592×800/30fps 发送 `VIDEO_DATA`（4 字节时间戳 + Annex-B H.264）；
4. 每 30 帧补 `WIDTH_HEIGHT`；
5. 处理车机心跳 `{"ver":"2.0"}`；
6. 控制通道保持打开，用于天气/海拔每 10 秒下发。

> 关键：必须先发 `MIRROR_START` 再等 OK；先等 OK 会死锁。OK 不是 `AA BB CC` 帧。

### 天气/海拔

- `CLLocationManager` 读取 GPS 海拔与经纬度；
- Open-Meteo 获取温度、湿度、天气、高低温；
- 每 10 秒通过 11113 发 `{"fun":"weather","data":{...}}`（Open-Meteo 约 60 秒拉一次，缓存后重复下发）；
- 网络失败时保留上次天气，海拔仍更新；
- 仪表主界面显示天气/海拔；CarPlay 镜像页看不到；
- 图标码使用官方 App 同款 Weather.com/TWC 码（晴 32、多云 26、雨 11/12、雪 16 等），不再直接透传 Open-Meteo 的 WMO 码。

---

## 3. 构建、签名与安装

完整命令、排错和 headless 签名流程见 [TOOLING.md](TOOLING.md)（iOS §4–§6，Android §7）。
最简路径（iOS）：

```bash
REPO=xxjtong/carwithin-kove

# 1) 触发并等待 CI（或直接 push main）
gh workflow run build.yml -R "$REPO" --ref main
gh run watch <run-id> -R "$REPO" --exit-status

# 2) 下载未签名 IPA 到本地产物目录（artifact 名与文件名都带版本号）
VER=1.0.9.15
gh run download <run-id> -R "$REPO" -n "CarWithin-${VER}-unsigned" -D dist/ios

# 3) 注入配件认证（取自官方或上一版 IPA），生成可侧载的 identity 包
unzip -q "dist/ios/CarWithin-${VER}-unsigned.ipa" -d /tmp/ipa/root
APP=/tmp/ipa/root/Payload/TDSCarKit.app
/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" -c "Print :CFBundleVersion" \
  "$APP/Info.plist"
cp identity/certificate.p7b identity/leaf.cer identity/private.x963 "$APP/"
(cd /tmp/ipa/root && zip -qry "/tmp/CarWithin-${VER}-identity.ipa" Payload)
mv "/tmp/CarWithin-${VER}-identity.ipa" dist/ios/

# 4) 用 Sideloadly 签名安装（GUI 或 headless 队列，见 TOOLING §6）
open -a /Applications/Sideloadly.app "dist/ios/CarWithin-${VER}-identity.ipa"

# 5) 设备侧核对
ideviceinstaller list --user -b <bundle-id>
```

> 产物命名与目录规范见 [TOOLING.md §4.1](TOOLING.md)：`dist/ios/CarWithin-<版本>-unsigned.ipa`（CI 原始）、
> `dist/ios/CarWithin-<版本>-identity.ipa`（已注身份）、`dist/android/CarWithin-Android-<版本>-debug.apk`。

> CI 产物**不含** `certificate.p7b` / `leaf.cer` / `private.x963`，不注入时 CarPlay 无法通过配件认证。
> 身份文件、IPA、pcap、H.264 证据不要提交仓库（`.gitignore` 已覆盖）。

签名有效期：免费 Apple ID 约 7 天，付费账号约 1 年；装完在“设置 → 通用 → VPN 与设备管理”信任证书。

---

## 4. 使用

### 4.1 iOS（CarPlay → 仪表）

1. iPhone Wi-Fi 连接车机热点（`DIRECT-KOVE-*`）；
2. 打开 CarWithin → 当前输出 → **凯越** → 选第一项 **「凯越 800X 硬汉」**；
3. 点「启动本机 CarPlay」；
4. 看日志出现：
   - `凯越：11113 控制通道已连接`
   - `凯越：11111 视频通道已连接，发送 MIRROR_START`
   - `凯越：车机 OK 592×800 @30fps 2000kbps，开始推流`
5. 在仪表按 **ESC** 切到导航/镜像页，CarPlay 画面出现；
6. 天气/海拔在仪表主界面显示（按 ESC 切回）。

### 4.2 Android（CarLife → 仪表）

1. 安装 APK（debug 或 release，release 需与 debug 不同签名，升级前先卸载）；
2. 手机 Wi-Fi 连接车机热点（本机 IP 应为 `192.168.13.x`）；
3. CarWithin → 输出设置 → 当前输出 → **「凯越 800X 硬汉」**；
4. 点「重新检测凯越车机 Wi-Fi」，确认显示 `已连接 凯越 800X（192.168.13.1）`；
5. 仪表进入投屏/导航页（必要时按 ESC）；
6. 首页点「启动本机 CarLife」→「投送 CarLife」；
7. 黑屏时查看「诊断与实验 → 连接日志」中的 `车机 OK`、`11111/11113 已连接`、`心跳`。

Android 的编码画布默认 592×770（可在输出设置改为 592×800 并用显示区域留出底部）；
画面来源为系统 CarLife（小米 CarWith 4.1 / OPPO Car+ 4.0），详见
[docs/kove/android-port.md](kove/android-port.md)。

### 已知限制

- 车机热点**只允许 1 个 Wi-Fi 客户端**；Mac/iPhone 不能同时连；
- 车机**不支持触摸**；CarPlay 操作在 iPhone 上进行；
- 车机**无喇叭**，音频走 iPhone/蓝牙；
- CarPlay 的 Dock 仍占底部，当前安全区 770 保证 Dock 可见；
- **Android 版天气落后于 iOS**：Android `1.0.7-kove9` 的图标码映射未跟进 1.0.9.12 的官方表修正，
  且保留 20℃/晴 假兜底；对照与方案见 `docs/kove/android-port.md` §9；
- **车机热点只允许 1 个 Wi-Fi 客户端**：第二台设备无法加入（2026-12-03 实测，AP 层拒绝）；
  App 内无相关开关或提示，属仪表固件限制，改不动；
- **进入镜像/投屏页必须手动**：仪表上长按 **ESC**。2026-12-03 用 Mac 直连实测 75 组控制命令
  （含 mirror/page/screen/switch/display/navi… 与 ESC 按键模拟）全部无反应，`11112` 未开放，
  官方 App 的「投屏导航界面打开成功」指的是手机端 Activity；结论见 `docs/kove/protocol.md` §10.2；
- 车机物理按键走**经典蓝牙 HFP**，App 拿不到原始按键，无法映射到 CarPlay；但**来电可按键处理**：
  **ENT 接听、ESC 挂断**（2026-12-03 实车确认，CarPlay 会跟随通话状态，不必掏手机）。
  固件侧另有 Ctrl/AOA HID/BLE `AAA5` 三条通道，但 Wi-Fi（EY）路径未启用，见 `docs/kove/protocol.md` §10.4；
- CarPlay 本地显示使用 iOS 私有接口，**无法上架 App Store**；
- 本项目基于 AGPL-3.0 的 CarWithin，分发需遵守 AGPL；
- Android 侧**已在 800X 实车出画**（画面源为 CarWith/Car+ 的 CarLife）；长时间运行、其他手机型号
  与固件批次仍待验证，且手机需有兼容的 CarLife 车联组件才能产生画面源。

---

## 5. 协议文档

全部逆向/方案资料索引见 [docs/kove/reference/index.md](kove/reference/index.md)（已脱敏）。

完整协议（帧格式、11111/11113、OK 参数、时序、H.264 参数、Python 发送端）见：

- [docs/kove/protocol.md](kove/protocol.md)

工具与平台文档：

- [docs/kove/android-port.md](kove/android-port.md) — Android 移植、构建与验证
- [docs/TOOLING.md](TOOLING.md) — iOS/Android 构建、签名、安装
- [tools/kove/kove_sender.py](../Tools/kove/kove_sender.py) — EY 发送端原型（Mac/Linux）
- [tools/kove/probe_gauge.py](../Tools/kove/probe_gauge.py) — 被动读取 11111/11113
- [tools/kove/ble_scan.swift](../Tools/kove/ble_scan.swift) — macOS BLE 扫描
- [tools/kove/make_qr.swift](../Tools/kove/make_qr.swift) — 生成测试二维码

---

## 6. 版本记录

| 版本 | 变更 |
|---|---|
| Android 1.0.7-kove9 | 当前 Android 版本；TWC 天气码、5 秒停止巡检、release APK |
| 1.0.9.15 | 设置页天气节奏文案与实际一致 |
| 1.0.9.14 | 视频通道断线自愈、`handleOK` 幂等、缓冲上限 |
| 1.0.9.13 | 定位 60 秒 / 天气 900 秒 / 推送 60 秒；修复二次投屏不推送 |
| 1.0.9.12 | 天气图标码按 IBM/TWC 官方表修正（小雨/阵雨/小雪/夜间变体共 6 处） |
| 1.0.9.11 | 断联 180 秒自动停止；视频失败日志去重；连接后 +1s/+3s 补发天气 |
| 1.0.9.10 | 预热逻辑从上游 `viewDidLoad` 收进 `KoveWeatherProvider.init()` |
| 1.0.9.9 | 打开 App 即预热定位与天气，写入缓存 |
| 1.0.9.8 | 天气查询 60 秒 / 推送 10 秒 |
| 1.0.9.7 | 固定 10 秒刷新；删除网络检测、位移检测、垂直精度过滤；日志限频 |
| 1.0.9.6 | 网络恢复补取、海拔精度过滤、取数日志 |
| 1.0.9.5 | 恢复 v1.0.7.x 的"重发上次成功值"行为（修复注册回归） |
| 1.0.9.4 | 不再发 "?"；文本与图标同源 |
| 1.0.9.3 | 预取 + 重试 + 失效标记 |
| 1.0.9.2 | 去掉伪造的 20℃/晴 兜底；加天气缓存；取整改四舍五入 |
| 1.0.9.1 | 基线升级到上游 1.0.9；`.kove` 持久化值改 100，升级后需重选输出 |
| 1.0.7.7 | 移除 1.0.7.5/1.0.7.6 的「切页测试」入口，投屏行为回到 1.0.7.4 |
| 1.0.7.4 | 天气只推当前位置实时天气：去掉 7 天 `forecastList`，`forecast_days` 改 1，删除相关死代码 |
| 1.0.7.3 | 天气图标改用官方 TWC 图标码，补齐预报/AQI/能见度等字段；**800X 实车回归通过** |
| 1.0.7.2 | 「凯越 800X 硬汉」移到「凯越」分组首位 |
| 1.0.7.1 | 合并上游 1.0.7；保留 EY 输出，BMS 骑行记录改用上游实现 |
| 1.0.5.13 | 版本号规则；包含 EY H.264、天气/海拔、安全区 592×770、菜单改名 |
| 1.0.5.12 | 每分钟天气/海拔 |
| 1.0.5.11 | 菜单名改为「凯越 800X 硬汉」 |
| 1.0.5.10 | 安全区 592×770（底部 30） |
| 1.0.5.9 | 安全区 592×776 / 592×780 试验 |
| 1.0.5.8 | 编码 592×780 试验后回退 592×800 |
| 1.0.5.7 | 安全区 592×760/770 调整 |
| 1.0.5.6 | 修复 `Data.removeFirst` 索引导致的 KoveOutput 崩溃 |
| 1.0.5.5 | 新增 KoveOutput（EY H.264） |
| 1.0.5.4 | GitHub Actions 构建流水线 + artifacts 分支 |

---

## 7. 安全与合规

- 不要提交：Wi-Fi 密码、MAC、activeKey、`certificate.p7b`/`leaf.cer`/`private.x963`、pcap/H.264 证据；
- 本定制版使用 CarPlay 私有接口，仅供个人设备研究/自用，不能上架 App Store；
- 车机协议为厂商私有协议，分发/商用需获得授权；
- AGPL-3.0：修改版分发需提供对应源码。
