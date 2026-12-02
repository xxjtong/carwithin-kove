# CarWithin Android 凯越 800X 移植说明

> 基线：上游 Android `android-v1.0.7`（CarLife 接收端）
> 本仓库：`android/`
> 版本：`1.0.7-kove`（versionCode 4，debug APK）
> APK：`工具/CarWithin/android/CarWithin-Kove-Android-1.0.7-kove-debug.apk`

---

## 1. 重要差异：Android 不是 CarPlay

上游 Android 版接收的是 **系统 CarLife**（首版以 OPPO Car+ 为测试环境），
不是 Apple CarPlay。Android 手机无法接收 iPhone 的 CarPlay 虚拟显示。

因此本移植保留 CarLife 作为画面来源，把 CarLife 画面编码后通过凯越 EY 协议
投到 800X 仪表：

```
Android CarLife 画面 → MediaProjection/编码 → KoveConnection（EY TCP）→ 仪表
```

iOS 的 CarPlay 安全区、CarPlay 夜间模式、CarPlay 虚拟显示参数在 Android
没有对应物；Android 只保留“输出画布/显示区域”这一层。

---

## 2. 已实现

### 2.1 凯越 EY 输出

新增 `KoveConnection.java`：

- TCP `192.168.13.1:11113` 控制，`11111` 视频；
- 帧头：`AA BB CC` + func + seq LE16 + checksum LE16 + len LE32 + payload；
- `0x04 MIRROR_START` → 读取 13 字节 OK → `0x06 WIDTH_HEIGHT`；
- `0x00 VIDEO`：4 字节小端时间戳 + Annex-B H.264；
- 控制通道发送 `time`、`activate`，并支持 `weather`；
- 控制断开后自动重连。

新增 `KoveWeather.java`：

- Android 定位（GPS/网络）取海拔；
- Open-Meteo 取天气/温度/湿度/风/日出日落；
- 每 10 秒通过 11113 发送；需要精确位置权限。

### 2.2 设备/协议

- `StreamProfile.Transport.KOVE_TCP`；
- `StreamProfile.kove800()`：592×800、30fps、2Mbps、H.264、FIT；
- `InstrumentModel.KOVE`，标题“**凯越 800X 硬汉**”；
- `KoveConnection` 接入 `MirrorSession`，复用现有 MediaCodec 编码与 CarLife 帧源。

### 2.3 连接方式

凯越车机是普通 2.4G AP，不是 Wi-Fi Direct：

1. 手机先在系统 Wi-Fi 连接车机热点（本机 IP 应为 `192.168.13.x`）；
2. CarWithin → 输出设置 → 当前输出 → 凯越 800X 硬汉；
3. 点“重新检测凯越车机 Wi-Fi”；
4. 启动本机 CarLife，再点“投送 CarLife”。

`ProjectionService.connectKove()` 会用本机 `192.168.13.x` 地址构造一条手工
`P2pController.Route`，`MirrorSession` 的 Kove 分支直接连接固定网关，不依赖 P2P。

### 2.4 已有能力

- 动态测试图：连接凯越后，“动态测试图”会走同一 Kove 输出；
- 显示区域：输出设置里的“显示区域”可调整画面缩放/裁切；
- 日志：Android 现有日志页。

---

## 3. 未实现/不等价

| iOS 定制 | Android 状态 |
|---|---|
| CarPlay 安全区 592×770 | 不适用；CarLife 用“显示区域” |
| 天气/海拔 10 秒开关 | 已实现发送，但没有独立开关 UI |
| 静态 592×770 测试图 | 用 Android 动态测试图替代 |
| 连车机 Wi-Fi 自动启动 CarPlay | **不能**：CarLife/Car+ 由系统/第三方 App 启动，CarWithin 不能自动拉起 |
| 断开自动停止 | 可后续用 NetworkCallback 做，当前需手动停止 |
| 日志导出 | Android 现有日志查看，未做分享导出 |
| 自定义画布/安全区 | 固定 592×800；显示区域可缩放 |

---

## 4. 构建

本地：

```bash
cd android
./gradlew assembleDebug
# app/build/outputs/apk/debug/app-debug.apk
```

CI：`.github/workflows/android.yml`

- Ubuntu + JDK 21 + Android SDK **37 preview**（`--channel=3`）；
- `assembleDebug`；
- APK 上传 artifact，并强制推送到 `android-artifacts` 分支。

取 APK：

```bash
git fetch origin android-artifacts
git show origin/android-artifacts:CarWithin-Kove-Android-debug.apk > CarWithin-Kove-Android-debug.apk
```

当前调试包使用 Android debug 签名，可直接安装；正式分发请用自己的 release keystore。

---

## 5. 测试限制

- 当前只在源码/CI 层验证编译通过；尚未在凯越车机上实测 Android 出画。
- 上游 CarLife 首版以 OPPO Car+ 为测试环境；小米/其他系统如果没有兼容 CarLife 组件，
  无法产生画面源。
- 凯越 800X 需要手机先连车机热点，Android 无法像 iOS 那样通过 CarPlay 虚拟显示直接接管。
- H.264 Baseline 592×800 是否被车机接受需实测；如黑屏，先看 Android 日志中的
  `凯越：收到 OK` / `11111/11113 已连接`，再考虑改 Main profile 或关键帧策略。

---

## 6. 下一步

1. 在 OPPO/一加（Car+ 可用）或带 CarLife 的手机上实测；
2. 根据日志调整 H.264 profile/关键帧；
3. 增加 Kove 专用设置页（天气开关、显示区域预设、自动重连）；
4. 如需要，增加 Wi-Fi NetworkCallback 自动重连/断开；
5. 重新打 release APK。
