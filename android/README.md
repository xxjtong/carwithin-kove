# CarWithin Android

**简体中文** · [English](README.en.md) · [CarWithin 项目首页](../README.md)

CarWithin 在同一台 Android 手机上接收系统 CarLife 画面，支持手机预览、触控回传和 Wi-Fi Direct 仪表投屏。

## 下载与安装

从 [GitHub Releases](https://github.com/xmz28/CarWithin/releases) 下载带有 Android APK 附件的版本，在手机上打开 APK 并按系统提示安装。最低安装目标为 Android 8.0（API 26）。同机 CarLife 还需要手机自带兼容的车联组件，首版以 OPPO Car+ 为测试环境。其他手机、系统版本和 Car+ 版本需要独立验证。

## 开始使用

1. 打开手机 Wi-Fi，让仪表进入其投屏或导航互联模式。
2. 在 CarWithin 首页打开「当前输出」，选择仪表类型，扫描并连接自己的仪表。首次扫描按系统提示授予附近设备或位置权限。
3. 回首页点「启动本机 CarLife」。进入 Car+ 后可回 CarWithin 查看界面或切换全屏。应用会向已连接的仪表发送画面，后续启动也会尝试重连上次成功连接的仪表。
4. 无画面时，从「当前输出」先测试动态测试图。使用结束后，在首页停止 CarLife。

「设置 → 画面帧率」可选 20、25 或 30 FPS，用于本机 CarLife 和九号 5 寸。实际帧率取决于手机和仪表。其他仪表沿用各自的投屏预设。

### 九号车辆配对与自动导航

1. 在「连接设置 → 输出设置」选中对应的九号仪表类型，在「九号车辆配对」中点「扫描九号车辆」，按系统提示授予蓝牙权限并选择自己的车辆。
2. 等到界面显示「车机已就绪」再短按一次 P 键。配对成功后，启动本机 CarLife 会先通过 BLE 唤醒仪表导航。
3. 首次使用时，导航开启后请扫描并选择本车的 Wi-Fi 仪表。后续启动会自动使用已关联的仪表。若仪表已经连接，可在停止 CarLife 后点「将已连接仪表关联到此车辆」。
4. 切回九号出行后，如果车辆密钥失效，可点「重新配对（按 P 键）」。当前版本保留一辆车的 BLE 配对记录。

九号 4.3 寸在收到当前会话的有效 RTCP 心跳回应后开始发送 JPEG，已建立的会话连续 4 秒没有有效回应时结束仪表输出。

## 凯越 800X 定制（1.0.7-kove9）

本分支额外支持凯越 800X“硬汉”仪表（EY 协议，TCP 11111/11113，默认 592×770 H.264）。
使用前请先在系统 Wi-Fi 连接车机热点（本机 IP 为 192.168.13.x），然后在
「输出设置 → 当前输出」选择「凯越 800X 硬汉」，点「重新检测凯越车机 Wi-Fi」。

凯越专用设置：

- **编码画布**：默认 592×770，可改 320–1200（非推荐尺寸可能黑屏）；
- **显示区域**：一键「完整画布」或「安全区 592×770」，也可四边自定义；
- **天气 / 海拔**：每 10 秒下发，可关闭；需要精确定位权限；图标码与 iOS 一致（TWC）；
- **连车机 Wi-Fi 自动启动** / **断开 Wi-Fi 自动停止**：默认关闭；
- **恢复凯越默认设置**；
- **画面来源**：CarLife（小米 CarWith 4.1 / OPPO Car+ 4.0）；
- **诊断与实验 → 连接日志 → 导出日志**：系统分享为文本。

debug 包额外提供「车机地址（调试）」：改为 `127.0.0.1` 并用
`adb reverse tcp:11111 tcp:21111`、`adb reverse tcp:11113 tcp:21113`，
可连接电脑上的假车机做端到端联调。release 包不显示该入口。

构建（JDK 21 + Android SDK 37 / build-tools 36.0.0）：

```bash
cd android && ./gradlew assembleDebug
# 或 ./gradlew assembleRelease（本地 keystore 签名）
```

详见 [docs/kove/android-port.md](../docs/kove/android-port.md)（含验证记录与版本历史）。

## 兼容性

| 设备或功能 | 验证范围 |
|---|---|
| OPPO PHB110，Android 16 | 已验证本机 CarLife 出画与触控 |
| 九号 KZ110 5 寸 | 已验证 OPPO 同机 CarLife 到仪表出画 |
| 九号 4.3 寸 | Redmi K30 5G（Android 13）已验证 BLE 配对、自动唤醒导航和 CarLife 投屏 |
| 九号 7 寸 | 实验模式，待对应仪表验证 |
| 台铃 4.3 寸、极核 6.2 寸 | 已接入协议预设，待 CarWithin 真机验证 |

实车日志和故障定位见 [九号 4.3 寸实车验证记录](九号4.3寸实车验证.md)。

## 从源码构建

用 Android Studio 打开本目录。需要 JDK 21 和 Android SDK 37。首次构建由 Gradle Wrapper 下载对应版本和依赖。

```powershell
.\gradlew.bat testDebugUnitTest lintDebug assembleDebug
```

Linux 或 macOS 使用 ./gradlew，参数相同。Debug APK 位于 app/build/outputs/apk/debug/。正式发行包使用发布者自己的发行签名；应用版本和构建号定义在 app/build.gradle.kts。

Android 的「关于 → 检查更新」从仓库 Latest 读取 update.json。独立发布且不标记 Latest 的 Android 包请从 Releases 手动下载。

代码按仓库的 [AGPL-3.0](../LICENSE) 发布。复用模块和第三方文本见 [Android 第三方声明](THIRD_PARTY_NOTICES.md)。
