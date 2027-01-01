# CarWithin Android · 凯越 800X 移植说明

> 基线：上游 Android `android-v1.0.7`（CarLife 接收端）
> 本仓库：`android/`
> 当前版本：`1.0.7-kove9`（versionCode 12）
> 产物：`工具/CarWithin/android/CarWithin-Kove-Android-1.0.7-kove9-release.apk`（本地构建，不入库）
> **与 iOS 的差距**：iOS 已到 `1.0.9.15`，Android 仍是 `1.0.7-kove9`（详见第 9 节）

---

## 1. 与 iOS 的本质差异

上游 Android 版接收的是 **系统 CarLife**（首版以 OPPO Car+ 为测试环境），不是 Apple CarPlay。
Android 手机无法接收 iPhone 的 CarPlay 虚拟显示。

因此本移植保留 CarLife 作为画面来源，把 CarLife 画面编码后通过凯越 EY 协议投到 800X 仪表：

```
Android CarLife 画面 → MediaCodec H.264 → KoveConnection（EY TCP）→ 仪表
```

| 能力 | iOS | Android |
|---|---|---|
| 画面来源 | 本机 CarPlay（私有接口） | 系统 CarLife（CarWith / Car+） |
| 编码 | H.264，592×800 | H.264，默认 592×770，可调 320–1200 |
| 安全区 | CarPlay safeArea（592×770） | 「显示区域」四边留白，语义等价 |
| 夜间模式 | CarPlay 外观 | 不适用 |
| 天气/海拔 | Open-Meteo + TWC 码 + AQI | Open-Meteo + TWC 码（无 AQI） |
| 自动启停 | `192.168.13.x` + 11113 探测 | 同逻辑 + 网关检测 + 5 秒巡检 |
| 触控 | iPhone 本机操作 | 手机预览转发（车机无触控） |

---

## 2. 已实现

### 2.1 凯越 EY 输出（`KoveConnection.java`）

- TCP `192.168.13.1:11113` 控制、`11111` 视频；debug 包可改地址；
- 帧格式：`AA BB CC` + func + seq LE16 + checksum LE16 + len LE32 + payload；
- 连上 11111 后先发 `0x04 MIRROR_START`（宽、高各 LE16），等待车机裸 13 字节 `OK`；
- 解析 `0x0F` 心跳；**收到 OK 前不推流**；
- `0x00 VIDEO`：4 字节小端时间戳 + Annex-B H.264；
- 每 30 帧补 `0x06 WIDTH_HEIGHT`（高在前，与真机一致）；
- 收到 OK 后请求关键帧；
- 控制通道发送 `time`、`activate`、`weather`；断开后下次天气更新自动重连并补发 `activate` + 最近天气；
- 停止时关闭 socket 唤醒读线程，避免会话残留。

### 2.2 画布与显示区域

- 默认 **592×770**、30fps、2000kbps、H.264；
- 「编码画布」可改 320–1200（偶数；非 592×770 会提示风险）；
- 「显示区域」预设：
  - 完整画布 → `0,0,0,0`；
  - 画布高于 770 时一键「安全区 592×770」（底部留白）；
  - 自定义四边留白；
- 修改画布/显示区域后需重新投送。

### 2.3 天气 / 海拔（`KoveWeather.java`）

- Android 定位取海拔；Open-Meteo 取温度/湿度/天气/风/紫外线/日出日落/7 天预报；
- 每 10 秒通过 11113 发送，55 秒刷新一次数据；
- 字段与 iOS 对齐：`currentTemp`、`humidity`、`code`、`weather`、`wind`、
  `highTemp`、`lowTemp`、`sunrise`、`sunset`、`uv`、`pressure`、`visibility`、
  `altitude`、`pubDate{date,time,week}`、`forecastList`；
- **`code` 使用 Weather.com/TWC 图标码**（晴 32/31、少云 34、多云 30、阴 26、
  雨 11/12/40、雪 14/16/42、雷雨 4），与 iOS 一致；
- 与 iOS 的差异：Android 暂未下发 `aqi`；
- 拿不到天气时回退 `20℃ / 晴`；
- 精确定位未授权时写日志并跳过天气，不影响投屏。

### 2.4 定位权限

- 首次选择凯越或打开天气开关时申请 `ACCESS_FINE_LOCATION`；
- 「定位权限」行显示状态，可手动再次申请；
- 授权后即使 Provider 曾因未授权启动失败，也会重新创建并开始上报；
- 天气请求 12 秒超时，失败后 10 秒重试；海拔只接受非零值并优先 GPS，
  网络定位的 0 不覆盖 GPS 海拔。

### 2.5 Wi-Fi 自动启停

- `ConnectivityManager.NetworkCallback` 监听 Wi-Fi；
- 同时检查本机地址与默认网关 `192.168.13.1`（兼容 IP 不在同前缀）；
- 开关默认打开；网段出现时自动连接、拉起 CarWith、启动 CarLife 源并投送；
- 运行中每 5 秒复查本机是否仍在 `192.168.13.x`，连续 2 次失败即停止投送与 CarLife 源；
- Wi-Fi 断开自动停止并清空连接；
- 手动停止后抑制自动重启，Wi-Fi 重新出现后恢复。

### 2.6 CarLife 画面来源（CarWith / Car+）

首页点「启动本机 CarLife」后自动执行：

- 检测到 `com.miui.carlink`：拉起 `com.miui.carlink/.castfwk.usb.CarlifeAdbActivity`；
- 按 **CarLife 4.1** 方言握手（版本 4.1 + `CONTENT_ENCRYPTION` / `VOICE_MIC` /
  `DISABLE_RESOLUTION_OPTION`），请求 **592×770 竖屏**画布；
- 未检测到 CarWith：按 OPPO Car+ 4.0 方言握手；
- CarWith 需要百度 CarLife+ 组件（`com.baidu.carlife.xiaomi`）；缺失时跳小米商店；
- 800X 无触控：CarWith 交互在 CarWithin 首页预览上完成（预览转发触摸）。

> 1.0.7-kove6 起移除 MediaProjection 屏幕镜像，仅保留 CarLife 来源。

### 2.7 测试图 / 日志 / 调试地址

- 「动态测试图」按当前画布输出 H.264；
- 日志保留最近 200 条；「诊断与实验 → 连接日志」支持导出（系统分享文本）与清空；
- debug 包「输出设置 → 车机地址（调试）」可改车机地址（如 `127.0.0.1`），
  配合 `adb reverse tcp:11111 tcp:21111`、`tcp:11113 tcp:21113` 连接电脑假车机；
  release 包隐藏该入口。

---

## 3. 设置键（SharedPreferences：`projection`）

| Key | 默认 | 说明 |
|---|---|---|
| `model` | `NINEBOT_FIVE` | 当前输出；凯越为 `KOVE` |
| `kove_canvas_w` / `kove_canvas_h` | 592 / 770 | 编码画布 |
| `kove_weather` | true | 天气/海拔 10 秒下发 |
| `kove_auto_start` | false | 连接车机 Wi-Fi 自动投送 |
| `kove_auto_stop` | false | 断开 Wi-Fi 自动停止 |
| `kove_host` | `192.168.13.1` | 车机地址（debug UI 可改） |
| `output_area_KOVE` | `0,0,0,0` | 显示区域（左,右,上,下） |
| `fps` | 20 | 本机 CarLife / 九号 5 寸帧率 |

「恢复凯越默认设置」清除画布、天气、自动启停、显示区域，保留车机地址。

---

## 4. 构建、签名与安装

本机（macOS，无 Android Studio）：

```bash
# 依赖：JDK 21、Android SDK platform 37.0、build-tools 36.0.0
cd android
./gradlew assembleDebug        # app/build/outputs/apk/debug/app-debug.apk
./gradlew assembleRelease      # 使用本地 release 签名
```

- debug 包为 debug 签名，可直接 `adb install -r`；
- release 包 keystore：`工具/CarWithin/android/keys/carwithin-release.jks`
  （alias `carwithin`，口令见同目录 `README.txt`，不入库）；
- debug 与 release 签名不同，debug 升 release 需先卸载；
- release 包 `debuggable=false`，不显示「车机地址（调试）」。

安装与联调：

```bash
adb install -r 工具/CarWithin/android/CarWithin-Kove-Android-1.0.7-kove9-release.apk

# 假车机（Mac）
python3 Tools/kove/mac_headunit/fake_headunit.py
adb reverse tcp:11111 tcp:21111
adb reverse tcp:11113 tcp:21113
# App 内把「车机地址（调试）」改为 127.0.0.1
```

CI：`.github/workflows/android.yml`

- Ubuntu + JDK 21 + Android SDK 37（`--channel=3`）+ build-tools 36.0.0；
- `./gradlew assembleDebug`；
- APK 上传 artifact，并强制推送到 `android-artifacts` 分支。

> AGP 9.2.1 默认要求 build-tools **36.0.0**；只装 37.0.0 会报
> `Failed to find Build Tools revision 36.0.0`，workflow 已同时安装 36.0.0。

---

## 5. 验证记录（2026-12-02）

环境：Pixel 8 API 36（arm64）模拟器 + Redmi `25104RADAC`（Android 16 / SDK 36 / arm64）真机；
Mac 侧 `Tools/kove/mac_headunit/fake_headunit.py` 监听 21111/21113，通过 `adb reverse` 映射。

| 项目 | 结果 |
|---|---|
| 安装/启动 | 模拟器与 Redmi 真机安装成功，首页/输出设置正常 |
| 真机编码 | `c2.qti.avc.encoder` 硬件编码，592×800 Baseline L3.1，30fps |
| 真机推流 | 假车机收到 302 帧 / 476 KiB |
| 控制握手 | 收到 `time`、`activate`，ACK 正常 |
| 视频握手 | `MIRROR_START 592×800` → `OK 4f4b50022003500220031ed007` |
| 推流 | 30fps；`0x00` 持续到达；`0x06` 每 30 帧一次 |
| 码流 | ffprobe：H.264 Constrained Baseline，592×800，L3.1 |
| 自定义画布 | 改 592×770 后 `MIRROR_START 592×770`，码流一致 |
| 安全区预设 | `output_area_KOVE` 写入 `0,0,0,30`，再恢复 `0,0,0,0` |
| 日志导出 | 系统分享面板出现，含版本/机型/输出/日志 |
| CarWith 4.1 | 七通道 + 加密 + 竖屏车机 UI 出画（592×800 与 592×770 均验证） |
| 定位/天气 | 授权后 TWC `code=32` / 14℃ / 海拔 402m / 7 天预报，每 10 秒 |
| 自动启停 | 初始化自动拉起 CarWith + CarLife + 投送；离开网段连续 2 次停止 |
| 帧率 | CarWith 源实际约 21 FPS（请求 30，源端限制） |

证据（未入库）：`证据/安卓验证-20261202/`（`kove-final.h264`、`fake-final.log`、
`shot-kove-final.png`、`shot-logs.png`、`logcat-carwithin.txt`）。

---

## 6. 限制 / 验证状态

- **800X 实车已出画**（画面源为 CarWith/Car+ 的 CarLife）；长时间运行、反复断连重连、
  其他手机型号与固件批次仍待验证；
- 592×770 以外的自定义画布可在实车继续试，车机是否接受取决于其 `OK` 回参；
- 上游 CarLife 首版以 OPPO Car+ 为测试环境；小米/其他系统若没有兼容车联组件，无法产生画面源；
- 显示区域只作用于 CarLife 画面源，动态测试图仍按整块画布绘制；
- 镜像期间旋转屏幕需停止后重新开始；
- 天气需要精确定位权限；未授权时跳过天气，不影响投屏。

---

## 7. 真机测试步骤

1. 安装 APK，系统 Wi-Fi 连接车机热点（本机应为 `192.168.13.x`）；
2. CarWithin → 输出设置 → 当前输出 → 「凯越 800X 硬汉」；
3. 点「重新检测凯越车机 Wi-Fi」，确认显示 `已连接 凯越 800X（192.168.13.1）`；
4. 仪表进入投屏/导航页（必要时按 ESC）；
5. 先点「动态测试图」确认出画，再启动本机 CarLife →「投送 CarLife」；
6. 黑屏时查看「诊断与实验 → 连接日志」中的 `车机 OK`、`11111/11113 已连接`、`心跳`。

---

## 8. 版本记录

| 版本 | 内容 |
|---|---|
| `1.0.7-kove` | 基于 `android-v1.0.7` 增加凯越 EY 输出 |
| `1.0.7-kove2` | 天气/海拔、界面提示、画布设置 |
| `1.0.7-kove3` | 新增 MediaProjection 屏幕镜像 → EY（不依赖 CarLife/CarWith） |
| `1.0.7-kove4` | 新增画面来源选择；CarLife 模式拉起 CarWith 入口并按 4.1 方言握手 |
| `1.0.7-kove5` | CarWith 4.1 出画；按 800X 请求 592×800 竖屏；提供 release 签名包 |
| `1.0.7-kove6` | 移除 MediaProjection 屏幕镜像及入口，仅保留 CarLife 来源 |
| `1.0.7-kove7` | 取消「开始投屏」，首页启动 CarLife 自动投送；默认画布 592×770 |
| `1.0.7-kove8` | 定位权限/天气重试/GPS 海拔；自动启停全流程；CarWith 30fps 请求 |
| `1.0.7-kove9` | TWC 天气码 + 7 天预报；5 秒断网巡检连续 2 次停止 CarLife；当前版本 |

## 9. 与 iOS 1.0.9.15 的差距（2026-12-05 核对）

Android 侧天气实现集中在 `KoveWeather.java`，与 iOS 的 `KoveWeatherProvider` 已产生代差。

### 9.1 图标码映射仍是旧表（6 处错误）

`twcCode()` 与 iOS `1.0.9.11` 及更早版本完全一致，尚未跟进 `1.0.9.12` 的官方表修正：

| 行 | 当前 | 应为（IBM/TWC 官方） |
|---|---|---|
| `case 61` | `11` | **`12`**（11 是 Showers，小雨是 Rain） |
| `case 80` | `39` | **`isDay ? 39 : 45`** |
| `case 81` | `12` | **`isDay ? 39 : 45`**（81 是阵雨，不是连续性雨） |
| `case 71` | `14` | **`16`**（14 是 Snow Showers） |
| `case 85` | `41` | **`isDay ? 41 : 46`** |
| `case 45/46/47` | 缺文本 | `twcText()` 应补夜间阵雨/阵雪/雷阵雨 |

`twcText()` 中 `11 → "Light Rain"`、`14 → "Light Snow"` 同样与官方名称不符
（官方 11 = Showers、14 = Snow Showers）。车机不显示文本，暂无可见影响。

### 9.2 仍保留伪造兜底（iOS 已于 1.0.9.2 删除）

```java
if (!data.has("currentTemp")) data.put("currentTemp", "20");
if (!data.has("weather"))     data.put("weather", "晴");
if (!data.has("code"))        data.put("code", "32");
```

取不到数据时仪表会显示 **20℃ / 晴 / 太阳图标**。iOS 侧已改为
「继续重发上次成功值；从未成功则只发海拔 + 未知图标（44），绝不发假数据」，
理由见 `docs/releases/1.0.9-series.md` §3.2。

### 9.3 其他差异

| 项 | iOS 1.0.9.12 | Android 1.0.7-kove9 |
|---|---|---|
| 失败重试 | 0.8 秒重试一次 | 无 |
| 查询/推送节奏 | 查 60 秒 / 推 10 秒 | 待核对 |
| `forecastList` | 不发 | 发 7 天占位预报 |
| 打开 App 预热 | `KoveWeatherProvider.init()` | 待核对 |
| 断联自动停止 | 180 秒无帧即停 | 未知 |
| 日志 | `天气：取数成功 5℃ code=4 海拔 420m` | `凯越：天气 5℃ 晴 code=4 海拔 420m` |

### 9.4 对齐方案（未执行，待决定）

| 方案 | 内容 | 风险 |
|---|---|---|
| A | 只同步 `twcCode()` 映射 | 最小 |
| B | A + 删除伪造兜底 | 小，行为与 iOS 一致 |
| C | 全量对齐（重试、节奏、预热、断联停止） | 大，等于在 Android 重做 11 次迭代 |
