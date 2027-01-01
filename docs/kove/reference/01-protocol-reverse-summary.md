# 参考 1：凯越 App 投屏协议逆向摘要（静态分析）

> 来源：`base.apk.1`（`com.kove.motor` v1.1.7，367MB）静态逆向，未运行、未实机验证。
> APK SHA-256：`07b36bdf8d8825828ec78ae8a1a5e477d828a665e3f8488cc6566b791712e020`
> 用途：如果方案 A 不通、要评估方案 B（给 CarWithin 加 `KoveOutput`）时作为接口参考。

## 1. 总体结构

- App 是 **UniApp 壳**（DCloud `io.dcloud`）+ 原生 **易连 Eryanet SDK**（`com.eryanet.ite`，云端 `cloud.eryanet.com`）。
- 投屏 UI **不在 Vue 页面**里，通过原生插件调起：
  - `js_sdk/projection.js`：`uni.requireNativePlugin("Erya")` → `Erya.init()` / `Erya.startConnect()`
  - 原生入口：`com.eryanet.ite.Main2Activity` / `com.eryanet.ite.fragment.link.main.LinkFragment`
- 手机角色：**BLE 中心（Central）**、Wi-Fi 客户端/热点提供者、**TCP 客户端**；车机侧跑接收端与 TCP Server。

## 2. 链路一：BLE 配网与能力协商

GATT 服务：`0000aaa0-0000-1000-8000-00805f9b34fb`

| 特征 | 用途 | 方向 |
|---|---|---|
| aaa1 | 车机 IP（手机轮询读取，赋给 `Constants.SERVER_IP`） | 车机 → 手机 |
| aaa2 | 手机热点/组网 SSID | 手机 → 车机 |
| aaa3 | 密码 | 手机 → 车机 |
| aaa4 | OK/连接类型（写 `"1"`；读回 `-1`/`-3`/`-4`/IP） | 双向 |
| aaa5 | MAC（含激活码） | 车机 → 手机 |
| aaa6 / aaa7 | 车机信息 / 车辆信息 | 车机 → 手机 |
| aaa8 | OTA | 双向 |
| aaa9 | 存在 = 支持 11113 JSON 控制通道 | 能力位 |
| aaaa | 存在 = 支持 11111 TCP 视频，否则 UDP | 能力位 |

- 连接后 `requestMtu(512)` → `discoverServices()`。
- 连接类型（读 aaa4）：`-1` 手机开热点、`-4` Wi-Fi Direct（5G）、`-3` 仅 BLE；其它值按 IP 处理。

## 3. 链路二：Wi-Fi 建链的三种形态

1. **手机热点**：`WifiManager.startLocalOnlyHotspot()`，SSID/密码经 aaa2/aaa3 写给车机；
2. **Wi-Fi Direct**：`WiFiDirect.createGroup()`，把 `WifiP2pGroup` 的 NetworkName/Passphrase 写给车机；
3. **车机 AP + 二维码**：QR 内容为 `ssid/pwd/device/key/mac/ip/port1/port2/port3`（`com.scan.JPEGBean`），手机连车机 AP。

之后车机通过 aaa1 报回自己的 IP；默认回退 `192.168.43.1`。

## 4. 端口

| 端口 | 用途 |
|---|---|
| **11111** | 视频通道（TCP 或 UDP），`AA BB CC` 帧 |
| **11113** | JSON 控制通道（`EY` 帧），可选（aaa9 存在才有） |
| 11112 | 车机 OTA 升级通道 |
| 11115 | 测试 socket |

> 这些数字在代码里被混淆成 `R2.id.bd_im_listView = 11111`、`bd_im_listview_header_hint_textview = 11113`、`bd_im_listview_header_time = 11115`。

## 5. 控制通道 TCP 11113（JSON）

```
偏移  长度  内容
0     2     "EY" (0x45 0x59)
2     4     JSON 长度（大端 u32）
6     4     二进制长度（大端 u32）
10    N     JSON（UTF-8）
10+N  M     二进制负载
```

JSON 指令：`mirrorControl`(type=1/0)、`closeHeart`、`heart`、`timestamp`、`light`、`weather`、`phone`、`resetWifi`、`funSwitch`、`teamVoice`。

车机还会在 11111 上先发 `"OK"` + 若干小端 u16，作为 `RecordParams(portraitW, portraitH, landscapeW, landscapeH, frameRateMode, bitRate)`：**分辨率/帧率/码率由车机决定**。`frameRateMode > 100` 表示 30fps 且 JPEG 质量 = frameRateMode-100。

## 6. 视频通道 11111（`AA BB CC` 帧）

```
偏移  长度  内容
0     3     0xAA 0xBB 0xCC
3     1     func
4     2     序号 seq（小端 u16，0..65535 循环）
6     2     校验和（小端 u16，对“负载去掉前 4 字节”计算）
8     4     负载长度（小端 u32）
12    L     负载
```

| func | 含义 | 负载 |
|---|---|---|
| 0x00 | VIDEO_DATA | 4 字节时间戳(ms, LE) + H.264 Annex-B NAL |
| 0x01 | AUDIO_DATA | 音频（本 App 未发现发送方） |
| 0x02 | WIFI_SSID | SSID |
| 0x03 | WIFI_PASSWORD | 密码 |
| 0x04 | MIRROR_START | w(u16 LE) + h(u16 LE) |
| 0x05 | MIRROR_STOP | 空 |
| 0x06 | WIDTH_HEIGHT | w + h（每 2 秒一次） |
| 0x07 | JPEG | 4 字节时间戳 + JPEG |
| 0x0F | ACK | JSON：`version`/`ack`/`timestamp` 心跳 |

- `MIRROR_START/STOP/WIDTH_HEIGHT` 用 `makePackage2`：**seq 和 checksum 填 0**；只有视频/JPEG 帧带序号与校验。
- 校验算法 `ChecksumUtils.calculateChecksum16Fast`：按 32 位小端字累加、再折叠成 16 位（非 CRC）。
- 关键帧检测：Annex-B `00 00 00 01` 后 nal_type & 0x1F == 5；丢帧后等下一个 IDR；`setParameters({request-sync:0})` 强制 I 帧。

## 7. 采集与编码（手机侧）

`ScreenRecorder.prepareEncode()`：

- `MediaFormat.createVideoFormat("video/avc", w, h)`，`color-format=0x7F000789`（Surface）；
- `bitrate = bitRate × 1000`，`frame-rate` 来自车机，`i-frame-interval=2s`，多数 CBR；
- `MediaCodec` 编码 + `MediaProjection.createVirtualDisplay(..., surface, ...)` 采集；
- OpenGL（`MyEglHelper`）缩放/旋转，单边最大 **2560**；
- 输出格式里取 SPS/PPS（HEVC 为 VPS/SPS/PPS）**先单独发送**；
- 队列 >30 帧丢帧，只保留关键帧；检测到车机时钟偏差 >2s 时丢弃到下一个 IDR；
- `bitRate == 420/422` 切换 **JPEG 模式**（`libjpeg_turbo`），队列只留 2 帧。

## 8. 握手时序（静态推断）

1. BLE 连接 → 配网 → 读 aaa1 得 IP；
2. 连 11113（可选）与 11111；
3. 车机发 `"OK"+参数` → 手机配置编码器；
4. 手机每 500ms 发 `MIRROR_START(w,h)`，最多 15 次，直到收到 `0x0F ACK`；
5. 发 `VIDEO_DATA`；每 2s 发 `WIDTH_HEIGHT`；ACK 心跳 12s 超时断连重连；
6. 退出：`MIRROR_STOP` 或 JSON `mirrorControl type=0`。

## 9. 安全观察

- 视频流**无加密、无认证**，只有 16 位校验和；
- BLE 明文写 SSID/密码；端口固定；
- 调试开关 `NaviConfig.isSaveH264` 可把原始 H.264 落盘；
- 车机端“谁连上都收”，同网设备可注入/抓取画面。

## 10. 关键类（复盘用）

`com.eryanet.ite.fragment.link.main.LinkFragment`（BLE/Wi-Fi/端口）、`com.eryanet.ite.recorder.ScreenRecorder`（采集编码）、`com.eryanet.ite.socket.ClientSocket`（传输/分帧）、`com.eryanet.ite.socket.Parser`（帧类型）、`com.eryanet.ite.wifi.WifiServer`（LocalOnlyHotspot）、`com.eryanet.ite.util.ByteUtil`、`com.eryanet.ite.recorder.ChecksumUtils`、`com.eryanet.ite.constants.Constants`。

> 以上为静态结论；`"OK"` 包字段序、`-1/-3/-4` 语义、音频是否实际传输，需实机验证。
