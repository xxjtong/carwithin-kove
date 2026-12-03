# 凯越（KOVE）车机投屏协议 · 详细文档

> 适用对象：凯越机车仪表（实测车型 `KOVE-XXXXXX`，固件 `update.bin`，版本信息见仪表）
> 协议代号：EY / Eryanet（易连），非 Miracast / CarPlay / CarLife / HiCar / ICCOA
> 文档版本：v1.0（2026-11-27）
> 实测平台：iPhone（iOS 27.2.1）+ 凯越 App；Mac 自定义发送端验证

---

## 0. 结论速查

| 项目 | 结论 |
|---|---|
| 投屏方式 | 手机作为 TCP 客户端，连车机热点内的 11111（视频）和 11113（控制） |
| 车机地址 | `192.168.13.1`（热点网关），手机 `192.168.13.x` |
| 视频端口 | `11111`，帧头 `AA BB CC` |
| 控制端口 | `11113`，帧头 `"EY"` + JSON |
| 视频编码 | H.264 Main Profile，Level 3.1 |
| 实测分辨率 | **592×800**（竖屏），30fps，2000kbps |
| 音频 | 该链路**没有音频帧**；车机无喇叭，声音走手机/蓝牙 |
| 激活 | 实测自定义客户端**不需要云端激活**即可出画；`activate` JSON 主要更新状态 |
| 切页 | **没有自动切页指令**；连接后需要在仪表上按 **ESC** 切到导航/镜像页 |
| 热点客户端数 | 实测同时只允许 **1 个** Wi-Fi 客户端 |
| 协议版本 | 车机心跳 `{"ver":"2.0"}` |

---

## 1. 总体架构

```
┌────────────────────┐        Wi-Fi (车机热点)         ┌────────────────────┐
│ 手机 / 自定义发送端 │  192.168.13.x  ───────────────► │ 凯越仪表            │
│                    │                                 │ 192.168.13.1       │
│  TCP 客户端        │  11111  视频（AA BB CC 帧）      │ FreeRTOS + AWTK    │
│                    │  11113  控制（EY + JSON）        │ AMT630HV100        │
└────────────────────┘                                 └────────────────────┘
```

- 车机是 **Wi-Fi AP + TCP 服务端**；手机是客户端。
- 手机先连热点，再分别连 11113（控制）和 11111（视频）。
- 车机不主动连手机；没有 mDNS/HTTP 投屏发现。
- 仪表硬件：ArkMicro/开阳 **AMT630HV100**（Cortex-A5，约 600MHz），系统为 **FreeRTOS + FreeRTOS-Plus + AWTK**，**不是 Android**，不能安装 APK、不能用 ADB。

---

## 2. 设备发现与配网

### 2.1 仪表二维码

仪表「APP扫码连接WIFI」页面显示二维码，解码后：

```
http://125.122.33.184:8081/kove
  ?device=KOVE-XXXXXX
  &ssid=DIRECT-KOVE-XXXXXX
  &pwd=<热点密码>
  &name=KOVE-XXXXXX
  &mac=<仪表MAC>
  &IP=192.168.13.1
  &port1=11111
  &port2=11113
  &key=<activeKey>
  &w=592
  &h=800
```

| 字段 | 含义 | 说明 |
|---|---|---|
| `device` / `name` | 设备名 | `KOVE-XXXXXX` |
| `ssid` | 热点 SSID | 仪表屏幕可能省略 `DIRECT-` 前缀 |
| `pwd` | 热点密码 | 设备默认密码（已脱敏） |
| `mac` | 仪表 MAC | 设备标识（文档已脱敏，完整值见参考7） |
| `IP` | 仪表地址 | 热点网关 |
| `port1` | 视频端口 | 11111 |
| `port2` | 控制端口 | 11113 |
| `key` | activeKey | 32 位 hex，激活/OTA 用；**不是 Wi-Fi 密码**（文档已脱敏） |
| `w` / `h` | 仪表分辨率 | 592×800 |

> `key`/`mac` 是设备凭证；本文档已脱敏，完整值见 `参考7-仪表二维码解析.md`，不要公开分享。

### 2.2 连接方式

| 方式 | 说明 |
|---|---|
| 扫码/手动连热点 | iPhone/Android 都可；连上后直接 TCP，不依赖 BLE |
| BLE 配网 | App 的另一种路径；App 用 BLE 发现设备、下发 Wi-Fi 信息，再走同样的 TCP |
| Wi-Fi Direct/P2P | Android App 的 `name!=AP` 路径可能使用；iPhone 一般走手动连热点 |

### 2.3 热点客户端数量

实测：

- iPhone 已连车机热点时，Mac 用 `networksetup -setairportnetwork` 加入返回 `-3913`；
- Mac 已连时，iPhone 无法加入/投屏。

→ 车机热点**同时只接受 1 个客户端**。抓包/调试时要么手机独占，要么用路由器中继。

---

## 3. 端口与帧格式

### 3.1 端口

| 端口 | 方向 | 用途 | 实测 |
|---|---|---|---|
| 11111 | 手机 → 车机 | 视频/镜像数据；车机回 OK、心跳 | 开放 |
| 11113 | 手机 → 车机 | JSON 控制（天气/激活/停止） | 开放 |
| 11112 | — | App 内定义 OTA/升级端口 | 车机未开放 |
| 11115 | — | App 内测试端口 | 车机未开放 |
| 18191 | PC 升级工具 → 车机 | GaugeUpdater OTA（UD3 帧） | 非投屏链路 |

### 3.2 11111 视频帧

```
偏移  长度  字段        说明
0     3     magic       0xAA 0xBB 0xCC
3     1     func        功能码（见下表）
4     2     seq         小端 u16；实测手机多为 0
6     2     checksum    小端 u16；实测为 0（见 3.4）
8     4     payloadLen  小端 u32
12    N     payload     负载
```

功能码：

| func | 名称 | 方向 | 说明 |
|---|---|---|---|
| 0x00 | VIDEO_DATA | 手机→车机 | 4 字节时间戳 + Annex-B H.264 |
| 0x01 | AUDIO | 手机→车机 | App 定义，未在实测中出现 |
| 0x02 | SSID | 手机→车机 | App 定义 |
| 0x03 | PWD | 手机→车机 | App 定义 |
| 0x04 | MIRROR_START | 手机→车机 | 4 字节宽高（小端 u16 ×2） |
| 0x05 | MIRROR_STOP | 手机→车机 | 无负载 |
| 0x06 | WIDTH_HEIGHT | 手机→车机 | 4 字节宽高，周期性发送 |
| 0x07 | JPEG | 手机→车机 | 低码率/JPEG 模式，未实测 |
| 0x0F | ACK/HEARTBEAT | 车机→手机 | JSON，实测 `{"ver":"2.0"}` |

### 3.3 `MIRROR_START`（0x04）

实测手机发送：

```
aa bb cc 04 00 00 00 00 04 00 00 00 9b 04 fc 09
```

payload `9b 04 fc 09` 按小端 u16：

- `0x049b` = **1179**
- `0x09fc` = **2556**

即手机屏幕分辨率（手机），**不是编码分辨率**。实际编码由车机 OK 参数决定（592×800）。

> 关键顺序：客户端连上 11111 后要**先发 `MIRROR_START`**，车机才会回 OK；如果先等 OK 再发，会死锁（实测车机不回）。

### 3.4 `OK` 参数包

车机收到 `MIRROR_START` 后回**裸 13 字节**（不是 `AA BB CC` 帧）：

```
4f 4b 50 02 20 03 50 02 20 03 1e d0 07
```

| 偏移 | 长度 | 字段 | 值 | 说明 |
|---|---|---|---|---|
| 0 | 2 | "OK" | `4f 4b` | 固定 |
| 2 | 2 | portraitW | 592 | 竖屏宽 |
| 4 | 2 | portraitH | 800 | 竖屏高 |
| 6 | 2 | landscapeW | 592 | 横屏宽（实测同值） |
| 8 | 2 | landscapeH | 800 | 横屏高（实测同值） |
| 10 | 1 | fps | 30 | 帧率 |
| 11 | 2 | bitrate | 2000 | kbps |

→ 编码器必须按 **592×800 / 30fps / 2000kbps** 输出。

### 3.5 `VIDEO_DATA`（0x00）

payload：

```
偏移 长度 字段
0    4     timestamp  小端 u32（毫秒；实测起始约 0x1c2ba599，非 0）
4    N     Annex-B H.264（00 00 00 01 / 00 00 01 起始码）
```

实测开头：

```
aa bb cc 00 00 00 00 00 11 00 00 00
99 a5 2b 1c 00 00 00 01 27 4d 00 1f ab 40 4a 0c b2   ← SPS
```

随后是 PPS（`00 00 00 01 28 ...`）和 IDR（`00 00 00 01 25 ...`）。

### 3.6 `WIDTH_HEIGHT`（0x06）

payload 4 字节（两个小端 u16），实测手机周期性发送：

```
fc 09 9b 04   → 2556, 1179
9b 04 fc 09   → 1179, 2556
```

判断为屏幕方向切换时的宽高上报；接收端未强校验，可按需发送。

### 3.7 心跳/ACK（0x0F）

车机在 11111 上周期性发送（约 1.9–2.4 秒一次）：

```
aa bb cc 0f 00 00 00 00 0d 00 00 00 7b 22 76 65 72 22 3a 22 32 2e 30 22 7d
payload = {"ver":"2.0"}
```

- 手机端把 `"ver"` 识别为心跳（`TopicKey.VERSION = "ver"`）；
- 自定义客户端**不需要回复**，保持连接即可；
- 车机在客户端连上后可能先发心跳，再回 OK；读取时要能区分心跳和 13 字节 OK。

### 3.8 seq / checksum

- 实测手机帧的 `seq` 多为 **0**，车机不回 ACK；自定义客户端用递增 seq 也能工作；
- 实测 `checksum` 为 **0**，车机接受；App 内另有 `ChecksumUtils.calculateChecksum16Fast`（32 位小端字求和后折叠为 16 位），但投屏实际未使用；
- 建议：**seq=0、checksum=0**，与真机一致。

---

## 4. 11113 控制通道（EY 帧）

### 4.1 帧格式

```
偏移 长度 字段         说明
0    2    magic        ASCII "EY" = 0x45 0x59
2    4    jsonLen      大端 u32
6    4    binLen       大端 u32
10   J    json         UTF-8 JSON
10+J B    binary       可选二进制（实测为 0）
```

示例（activate，29 字节 JSON）：

```
45 59 00 00 00 1d 00 00 00 00
7b 22 74 79 70 65 22 3a 22 31 22 2c 22 66 75 6e 22 3a 22 61 63 74 69 76 61 74 65 22 7d
```

### 4.2 实测 JSON 消息

手机 → 车机：

| JSON | 长度 | 说明 |
|---|---|---|
| `{"fun":"time","data":{"timeZone":"8","timestamp":"..."}}` | ~60B | 时间同步 |
| `{"fun":"curLocation","info":"..."}` | ~80B | 当前地点 |
| `{"fun":"weather","data":{...}}` | ~1201B | 天气/海拔/预报；车机会立即更新仪表显示 |
| `{"fun":"activate","type":"1"}` | 29B | 激活/状态上报 |
| `{"fun":"mirror","type":"0"}` | ~30B | 停止镜像（实测停止时发送） |

### 4.2.1 weather 字段（官方 App 实车抓包）

2026-11-27 抓包中的官方报文（晴天，`code` 为 `32`）：

```json
{"fun":"weather","data":{
  "pressure":"418","humidity":"27","highTemp":"16",
  "pubDate":{"week":"星期五","time":"15:20","date":"2026-11-27"},
  "sunrise":"07:28","aqi":"良","sunset":"17:35",
  "wind":"南风 1级","code":"32","uv":"强","weather":"晴",
  "visibility":"16","altitude":"420","lowTemp":"5",
  "currentTemp":"18",
  "forecastList":[
    {"code":"32","day":"星期五","date":"2026-11-27","text":"Sunny","weather":"晴","low":"5","high":"16"},
    {"code":"32","day":"星期六","date":"2026-11-28","text":"Sunny","weather":"晴","low":"3","high":"16"}
  ]}}
```

- `code` 是 **Weather.com / TWC 图标码（0–47）**，车机按它选天气图标；
  `32`=晴（白天）、`26`=阴、`11/12`=小雨/中雨、`16`=中雪、`4`=雷阵雨、`44`=未知。
- **不要直接发 Open-Meteo 的 WMO 码**（晴=0、多云=1…）：车机会按 TWC 表解释，导致图标错位（实测一直显示雨天）。
- `forecastList` 为 7 天预报，每项含 `code`（TWC）、`day`（星期）、`date`、`text`（英文）、`weather`（中文）、`low`/`high`。
- `wind` 形如 `南风 1级`；`uv` 为 `弱/中等/强/很强/极强`；`aqi` 为 `优/良/轻度污染…`；`visibility` 单位 km。

WMO → TWC 映射（本仓库实现）：

| WMO | 天气 | TWC（白天/夜间） |
|---|---|---|
| 0 | 晴 | 32 / 31 |
| 1 | 少云 | 34 / 33 |
| 2 | 多云 | 30 / 29 |
| 3 | 阴 | 26 |
| 45/48 | 雾 | 20 |
| 51/53/55 | 毛毛雨 | 9 |
| 56/57 | 冻毛毛雨 | 8 |
| 61/63/65 | 小/中/大雨 | 11 / 12 / 40 |
| 66/67 | 冻雨 | 10 |
| 71/73/75/77 | 雪 | 14 / 16 / 42 / 13 |
| 80/81/82 | 阵雨 | 39 / 12 / 40 |
| 85/86 | 阵雪 | 41 / 42 |
| 95/96/99 | 雷雨 | 4 / 35 |

车机 → 手机：

| JSON | 说明 |
|---|---|
| `{"fun":"funSwitch","data":["cross"]}` | 开启 cross 功能 |
| `{"fun":"funSwitch","data":["lane"]}` | 开启车道 |
| `{"fun":"funSwitch","data":["tbt"]}` | 开启 turn-by-turn |
| `{"fun":"funSwitch","data":["tbt"]}` 等 | 连接后车机下发的能力开关 |

App 内还定义了：

- `mirrorControl`（type=1/0）：App 本地的投屏开关，触发 `ScreenRecorder` 开始/停止发帧；
- `resetWifi`、`teamVoiceState`、`otaRecord` 等：非投屏主链路。

### 4.3 11113 的生命周期

实测真实 App：

- 11113 连接后约 **1.2 秒**关闭；
- 关闭后 11111 视频继续传输；
- 天气/激活 JSON 只在开头发送一次（天气可能重复一次）；
- 因此 11113 是**短连接控制通道**，不是长连接心跳通道。

> 自定义发送端实测：保持 11113 打开也能推流 60 秒；但真机是短连接。建议按真机时序，发完控制消息后关闭，或至少不要依赖 11113 长连接。

---

## 5. 完整会话时序（真实抓包）

```
手机                                            车机
 |                                               |
 |-- TCP 11113 connect ------------------------>|
 |-- EY weather ------------------------------>|
 |-- EY activate type=1 ---------------------->|
 |<-- EY funSwitch cross/lane/tbt -------------|
 |-- (约 1.2s 后关闭 11113) ------------------->|
 |                                               |
 |-- TCP 11111 connect ------------------------>|
 |-- AA BB CC 04 MIRROR_START (1179×2556) ---->|
 |<-- 裸 13B OK (592×800/30fps/2000kbps) ------|
 |<-- AA BB CC 0F {"ver":"2.0"} 心跳 ----------|  (每约 2s)
 |-- AA BB CC 00 VIDEO_DATA (30fps) ---------->|
 |-- AA BB CC 06 WIDTH_HEIGHT (周期) --------->|
 |                                               |
 |   （用户在仪表按 ESC，切到导航/镜像页）        |
 |                                               |
 |-- EY {"fun":"mirror","type":"0"} (停止) ---->|
 |-- AA BB CC 05 MIRROR_STOP ------------------>|
```

### 5.1 实测媒体参数

| 项目 | 值 |
|---|---|
| 编码 | H.264 Main Profile，Level 3.1 |
| 分辨率 | 592×800 |
| 帧率 | 30fps（实测 45.6s/1354 帧，约 29.7fps） |
| 码率 | 2000kbps（车机 OK 指定） |
| 实际流量 | 约 0.9–1.0Mbps |
| 音频 | 无 |
| 首帧 | SPS/PPS/IDR |

---

## 6. 参考实现

### 6.1 最小发送端伪代码

```python
# 1) 控制通道
ctrl = tcp_connect(192.168.13.1, 11113)
send_ey({"fun":"weather","data":{...}})
send_ey({"fun":"activate","type":"1"})
# 可选：读 funSwitch；真机约 1.2s 后关闭

# 2) 视频通道
video = tcp_connect(192.168.13.1, 11111)

# 关键：先发 MIRROR_START，车机才回 OK
send_frame(video, func=0x04, payload=pack("<HH", 1179, 2556))

# 读 OK：可能是裸 13 字节 "OK..."，也可能先来心跳
ok = read_ok(video)   # OK + 592 + 800 + 592 + 800 + 30 + 2000

# 3) 推流
ts = 0
for nal in h264_nals:
    payload = pack("<I", ts) + nal
    send_frame(video, func=0x00, payload=payload, seq=0)
    ts += 33
    if frame_count % 30 == 0:
        send_frame(video, func=0x06, payload=pack("<HH", 2556, 1179))
    sleep_until(30fps)

# 4) 停止
send_ey({"fun":"mirror","type":"0"})
send_frame(video, func=0x05)
```

### 6.2 关键坑

1. **必须先生 `MIRROR_START`**，再等 OK；顺序反了会死锁；
2. OK 是**裸 13 字节**，不是 `AA BB CC` 帧，读取循环要同时处理心跳帧；
3. 车机热点**只允许 1 个客户端**，Mac 和手机不能同时连；
4. 仪表不会自动切页，**要按 ESC**；
5. 编码分辨率以 OK 为准（592×800），不要用 `MIRROR_START` 的手机尺寸；
6. 视频时间戳用毫秒 u32；起始值不要求与真机一致；
7. 无音频；不要往 11111 发 AUDIO 帧。

### 6.3 Python 原型

见 `工具/kove_sender.py`，已实测可在 Mac 上让仪表出导航画面。

### 6.4 CarWithin 的 `KoveOutput` 设计

在 CarWithin 源码中新增独立输出模块（参考现有 `CfmotoOutput`/`NinebotOutput`）：

```
KoveOutput
  - start(localAddress, targetAddress: 192.168.13.1)
  - append(data, codec: .h264, keyframe)
  - stop()

会话流程：
  11113: 发 weather/activate，收 funSwitch，短连接
  11111: 发 MIRROR_START → 读 OK → 按 592×800/30fps 推流
         处理 {"ver":"2.0"} 心跳
         每 30 帧发 WIDTH_HEIGHT
```

接入点（源码）：

- `App/NativeReceiver.swift`：新增 `KoveOutput` 实例、start、`media.onVideo` 里 append；
- `App/ReceiverViewController.swift`：`HeadUnitOutput` 增加 `.kove`，菜单标题「凯越 KOVE」；`planDisplay` 返回 592×800/30/h264；新增地址输入/状态卡片；
- `App/ReceiverConfiguration.swift`：增加 `koveAddress`；
- 设置页提示用户：**启动后在仪表按 ESC 切到导航页**。

---

## 7. 激活、授权与安全

### 7.1 activeKey

- 二维码里的 `key` 是 App 的 `activeKey`；
- App 用它调用云端 `https://cloud.eryanet.com/rcg/basic/useable/activate`；
- OTA 文件名也会包含 `<mac>_<activeKey>_<carAppId>_ota`；
- **不在 EY 帧中传输**（实测 11113/11111 都没有 key 字段）。

### 7.2 实测是否需要激活

- 自定义客户端只发 `weather` + `activate type=1`，**没有 activeKey、没有云端请求**；
- 仪表更新天气/海拔，按 ESC 后**正常显示视频**；
- 因此在该设备/固件上，**视频显示不依赖云端激活**；
- 固件中存在 `[CtrlService]configMirror: authroization failed` 字样，说明某些镜像配置/控制路径有授权逻辑，但本次 EY 投屏链路未触发；
- 不同固件/车型可能有差异，保留此风险。

### 7.3 安全提醒

- 二维码包含 Wi-Fi 密码和 activeKey，等同设备凭证；
- 热点密码为设备默认值（已脱敏），建议修改（若仪表支持）；
- 抓包/H.264 含位置和屏幕内容，注意隐私；
- 车机热点无客户端隔离/认证，同一热点内可被连接，注意停车环境。

---

## 8. 仪表操作与显示

- 连接后仪表可能停留在主界面（海拔/天气），**只更新天气，不显示视频**；
- 需要按仪表 **ESC** 键切到「导航/镜像」页，视频才显示；
- 实测无“自动切页”命令；凯越 App 也需要手动按 ESC；
- 车机无喇叭，投屏链路无音频；声音走手机扬声器或蓝牙耳机/头盔。

---

## 9. 固件与 OTA（非投屏主链路，供背景参考）

| 项目 | 内容 |
|---|---|
| 仪表固件 | `assets/update.bin`（UPDF 容器，约 36MB）+ `SS805A.hex`（MCU） |
| 升级工具 | GaugeUpdater（PC/Android）通过 TCP **18191**，UD3 帧（`55 44 33`） |
| 云端 OTA | `POST https://cloud.eryanet.com/eota/v1/app/check/version`、`/pkg/download`（需 token/appId） |
| 仪表系统 | FreeRTOS + FreeRTOS-Plus（TCP/FAT/CLI/POSIX）+ AWTK GUI + Vivante OpenVG/GLES |
| 无线 | RTL871X Wi-Fi 驱动；BLE 由 App 侧 GATT 服务 `0000aaa0-...` 发现 |

> 仪表不是 Android，不能安装 APK/ADB；自定义投屏必须走 EY 协议。

---

## 10. 未解决/待验证

| 项目 | 状态 |
|---|---|
| 自动切页命令 | **确认不存在**（2026-12-03 实测，见 §10.2）。`CONFIG_Mirror` 对应 `{"fun":"mirror","type":"0"}`（仅停止时出现）；75 组 `fun/type` 全部无反应；官方 App 的「投屏导航界面打开成功」指的是手机端自己的 Activity，不是仪表页 |
| 触摸回传 | **App 侧根本不上报触摸**：无 touch 类 JSON、无对应 func；固件的 `sendTouchEvent` 痕迹未在应用层使用 |
| 按键事件 | **有，但语义被 HFP 限死**：车把按键经**经典蓝牙 HFP** 回传，手机只拿到「接听/挂断」（实车已测，见 `docs/KOVE-800X.md`）；Wi-Fi（EY）链路无按键消息；固件里的 Ctrl/AOA HID/BLE `AAA5` 属 SDK 通用能力，未见启用。手机无法反向注入。详见 §10.4 |
| 音频 | 未发现 AUDIO 帧；车机无喇叭（`Func.AUDIO_DATA=1` 仅为协议占位） |
| JPEG 模式 | **确认是应用侧正式能力**：`Func.JPEG=7` + `ScreenRecorder`/MediaProjection 抓屏 + `zipRate` 质量参数；未在车机实测（见 §11） |
| checksum | **算法已定位**：手机端按 4 字节小端整型累加后折叠高 16 位（RFC1071 风格），见 §11；实测填 0 也能通过，说明车机未强校验 |
| BLE 控制/授权 | 服务 `0000aaa0-…`、特征 `aaa1–aaa9`；应用侧只有 `aaa7/aaa8` 读写日志，**没有 `configMirror` 这个字符串**——该名称来自固件符号，不是 App 协议名 |
| 多客户端 | **已实测确认**：第二台设备无法加入车机热点（AP 层直接拒绝，不是 TCP 会话互斥）。App 内**没有任何「客户端数量」相关文案或常量**（`客户端`/`连接数`/`设备数`/`同时连接`/`只能连接` 全库无命中，仅组队语音与云函数调试出现「客户端」字样），故判定为**仪表 AP/固件层限制**，应用层无法绕过 |
| 不同固件 | `ver` 字段可能变化；App 未做版本分支，未做多版本对比 |
| 11112/11115 | App 内定义，车机未开放；投屏不依赖。注意 `ConfigConstants.TCP_PORT = 11112`、`TCP_PORT_MESSAGE = 11113`，11112 在 App 侧是另一条 TCP 通道（`useTCPMirror`），仍待验证 |

---

## 10.1 手机端 App 交叉验证（com.kove.motor 1.1.7 / versionCode 10027）

对官方 App 的 dex 做静态核对（`dexdump`，未运行），用于回答 §10 里"App 定义但未实测"的几项。

| 结论 | 证据 |
|---|---|
| Func 枚举与线上数值一致 | `Parser$Func.<clinit>`：`VIDEO_DATA=0`、`AUDIO_DATA=1`、`WIFI_SSID=2`、`WIFI_PASSWORD=3`、`MIRROR_START=4`、`MIRROR_STOP=5`、`WIDTH_HEIGHT=6`、`JPEG=7`、`ACK=8`、`NOT_DEFINE=9` |
| 车机心跳 `0x0F` 被当作 ACK | `Parser.parseFunc` 里有 `const/16 15` → `ACK` 的映射；即 App 侧枚举值是 8，但线上用 15，与实测一致 |
| **checksum 算法** | `com.eryanet.ite.recorder.ChecksumUtils.calculateChecksum16Fast(byte[]) → short`：按小端把每 4 字节拼成 64 位累加，尾部不足 4 字节逐字节累加，再 `(sum & 0xFFFF) + (sum >> 16)`，若仍 > 0xFFFF 减 0x10000。即 16 位一行和（RFC1071 风格），**不是 CRC**（类里另有 `CRC16_TABLE`，供录音/其它协议用） |
| JPEG 是正式能力 | `MirrorUtil` 字段含 `portraitWidth/Height`、`landscapeWidth/Height`、`frameRate`、`bitRate`、`zipRate`（压缩质量）；配合 `recorder/ScreenRecorder`（MediaProjection）+ `jpeg420To422` / `jpeg420To444` 转换。低带宽或兼容场景走 `0x07 JPEG` |
| 无触摸通道 | 全库无 touch 类 JSON、无 touch 相关 func；只有 Android 本地 `onTouchEvent`。**EY 链路做不了触控回传**，与实测一致 |
| BLE 只做配网/信息 | `BlueService` 持有 GATT 回调，UUID 常量 `0000aaa0…`–`0000aaa9…`；日志里只有 `aaa7/aaa8` 的读写。无 `configMirror` 字符串 |
| 能力协商 | App 会发 `{"fun":"funSwitch","data":["ota"]}`、`{"fun":"funSwitch","data":["skin"]}`，用于声明/开启对应能力 |
| 屏幕参数来源 | `MIRROR_START` 里填的是**手机屏幕**尺寸（抓包 1179×2556），编码尺寸仍以车机 `OK` 回参为准 |

> 复现：`dexdump -d classes5.dex | awk '/Class descriptor.*ChecksumUtils/{p=1} p'`，
> APK 为 `com.kove.motor` 1.1.7（本仓库不提供该 APK）。

---

## 10.2 切页能力实测（2026-12-03，Mac 直连）

**结论：仪表进入镜像/投屏页只能本地操作（长按 ESC），协议里没有对应指令。**

### 环境

Mac 加入车机热点（本机 `192.168.13.20`），`11111`/`11113` 可连，`11112` 拒绝连接。

### 基线能力（正常）

| 动作 | 结果 |
|---|---|
| `11111` + `MIRROR_START(592×800)` | 回 `OK 4f4b50022003…` → 592×800 / 30fps / 2000kbps |
| 心跳 | `0x0F {"ver":"2.0"}`，约 2 秒一次 |
| `11113` + `activate` | 连上，但**无任何回包**（本次未观察到文档记录的 `funSwitch`） |

### 命令矩阵（全部无反应）

在同时保持 11111 推流会话的条件下，向 `11113` 依次发送 75 组命令，间隔 1 秒：

- `{"fun":"mirror","type":N}`，N = "1"…"5" 以及数字 1/2；
- `{"fun":F,"type":"1"/"2"}`，F ∈ {page, screen, switch, display, navi, show, open, enter, front, foreground, focus, wake, wakeup, screenOn, mirrorPage, mirrorMode, mirrorState, mirrorShow, toMirror, app, appShow, activity, launch, start, mode, ui, view}；
- `{"fun":F,"data":"1"}` / `{"data":["1"]}`，F ∈ {mirror, page, screen, switch}；
- 模拟按键：`{"fun":"key","code":27}`、`{"fun":"keyEvent","keyCode":27}`、`{"fun":"keyevent","keyCode":27}`（ESC）。

**结果：全部静默** —— 无回包、无 ACK、连接不断开、仪表停在主界面未跳页。

> 车机对未知 `fun` 完全静默，因此无法通过回包反推命令名，只能靠静态分析。

### 为什么判定"不存在"，而不是"没猜中"

1. **App 侧没有按键注入**：dex 内无 `KEYCODE_ESCAPE` / `dispatchKeyEvent` / `injectKey` 等任何注入手段。
2. **「投屏导航界面打开成功」不是仪表页**：该字符串出现在 uni-app 插件桥 `com.kove.erya.Erya.startConnect` 的回调里，链到
   `com.eryanet.sdk.EryaSDK.startConnect(context, carNum, userId, nickName, userHead)`；类内常量含
   `NaviActivity` / `RouteActivity` / `"开始跳转页面"`，即跳转的是**手机端 Activity**。
3. **11112 未开放**，不存在"另一条控制通道"。

### 遗留的现实操作

镜像页需在仪表上长按 **ESC** 进入；自动化只能做到"起 CarPlay 不用点手机"，这一段必须人工。

---

## 10.3 待验证清单（下次上车/换固件时处理）

按"投入产出比"排序。每条都写明**需要什么条件**与**怎么判定完成**，做完直接勾掉并把结论并入 §10。

### 可以马上做（不用改代码）

| # | 项目 | 条件 | 做法 | 判定完成 |
|---|---|---|---|---|
| 1 | [x] **多客户端限制** | ~~iPhone + Mac 同时在场~~ | 已测：第二台设备无法加入车机热点 | ✅ **AP 层限制**，只允许 1 个 Wi-Fi 客户端；TCP 层未见互斥需求 |
| 2 | [ ] **BLE 特征与命令** | 车机通电、在蓝牙范围（不需要 Wi-Fi） | Mac 连 `0000aaa0` 服务，枚举 `aaa1–aaa9` 的 property，读 `aaa1/aaa5` 初值，试写 `aaa7`（先在 `Tools/kove/ble_scan.swift` 基础上扩展） | 记录 9 个特征的 UUID/property/初值，并给出至少一条可复现的写命令 |
| 3 | [ ] **按键回传抓包（补蓝牙）** | Mac/iPhone 连车机热点 + 蓝牙已配对 | 推流中在仪表上按 SET / MOD / 长按 ESC，**同时抓 11111+11113 和蓝牙 HCI**（`btmon`/HCI 日志）。重点看两点：①Wi-Fi 侧有无新的 `fun`；②蓝牙侧除 HFP 通话控制外，有无 AVRCP/自定义特征数据 | 两个方向都要给结论：Wi-Fi 侧有/无按键消息；蓝牙侧是否只有 HFP（当前结论），是否存在原始键值通道 |
| 3b | [ ] **AVRCP 媒体键验证**（成本最低，优先做） | 手机蓝牙连车机，播放音乐（Apple Music/网易云） | 播放中依次按 ENT、ESC、上、下、SET、MOD，看手机是否换曲/暂停/调音量；同时看 HCI 有无 `AVRCP` passthrough（0x44/0x45/0x48） | 若换曲生效 → 车把键可当媒体键用，CarPlay 播放控制可做（由系统处理，不需要我们注入）；若无效 → 按键只映射到 HFP，彻底结案 |
| 4 | [ ] **JPEG 模式 0x07** | Mac 连车机热点 | 生成 592×800 JPEG → 用 `func=0x07` 送礼 11111 → 观察仪表是否出图；对比 `zipRate` 质量与带宽 | 出图/黑屏二者之一即可定论，附实测带宽 |

### 需要外部条件

| # | 项目 | 条件 | 做法 | 判定完成 |
|---|---|---|---|---|
| 5 | [ ] **checksum 是否被校验** | Mac 连车机热点 | 先发一帧**故意算错**的 checksum 看是否被丢弃；再发正确值确认正常出画（算法见 §10.1） | 明确车机是否校验；若校验，决定是否在 `KoveOutput` 实现 |
| 6 | [ ] **不同固件对比** | 另一批次/另一版仪表固件 | 复跑 `Tools/kove/probe_mirror_cmd.py` 与基线握手，记录 `ver` 字段、`OK` 参数是否变化 | 至少两个固件版本的 `ver`/`OK` 记录 |

### 已完成，不需要再测

- ✅ 多客户端限制 → **AP 层只允许 1 个 Wi-Fi 客户端**（实测第二台被拒；App 无相关文案）
- ✅ 自动切页指令 → **确认不存在**（§10.2）
- ✅ checksum 算法 → 已定位（§10.1），仅"是否被校验"待定，见 #5
- ✅ 触摸回传 → App 侧不上报，协议无此能力（§10.1）
- ✅ 11112/11115 → 车机未开放

---

## 10.4 按键 / 触摸事件：只有「车机 → 手机」，没有反向

对 GaugeUpdater 内置的仪表固件 `assets/update.bin`（36MB，SigmaStar AMT630HV100 + AWTK + Carbit/EC SDK）做字符串核对（未运行、未刷机）：

| 方向 | 证据（固件字符串） | 判定 |
|---|---|---|
| **车机 → 手机（按键）** | `[CtrlService]sendSystemKeyEvent: unsupported key=%d`、`sendSystemKeyEvent: mirror not started`、`[ECAoaHidService]sendKeyEvent,key=%d`、`[ECSDKImp]sendInputAction: actionId=%d, keyCode=%d`，符号 `mirror_sendSystemKeyEvent` / `ctrls_sendSystemKeyEvent` / `ectiny_imp_sendSystemKeyEvent` | **存在**；只在镜像会话启动后转发；USB（AOA）路径走 HID 键值 |
| **车机 → 手机（触摸）** | `sendTouchEvent: touch={pointX=%d, pointY=%d, slot=%d}, type=%d`、`mirror_sendTouchEvent`、`[ECAoaHidService]sendHIDTouchEvent` | **存在**（SDK 通用能力）；本表无触摸屏、App 也不上报，实际未用 |
| **手机 → 车机（按键）** | 全库无 `recv*key` / `parseKey` / `handleKey` 接收解析；APK 无 `injectInputEvent` / `KEYCODE_ESCAPE` / `dispatchKeyEvent`；BLE 侧唯一的 `onCharacteristicChanged` 在 uni-app 蓝牙插件里，EY SDK 不订阅通知 | **不存在** |

### 10.4.1 车机侧一共四条「往上位机发事件」的通道

固件里能凑齐的不是一条通道，而是四条，全部是**车机 → 手机**方向：

| # | 通道 | 固件证据 | 载体 |
|---|---|---|---|
| 1 | 镜像控制通道 | `[CtrlService]sendSystemKeyEvent: failed to send ReqScreenEvent`、`sendSystemKeyEvent: mirror not started` | TCP（EY/Ctrl） |
| 2 | USB AOA HID | `[ECAoaHidService]sendKeyEvent,key=%d`、`sendHidControlEvent: invalid key`、`sendHIDTouchEvent` | USB 附件模式 |
| 3 | EC SDK 输入动作 | `[ECSDKImp]sendInputAction: actionId=%d, keyCode=%d` | 同上 |
| 4 | **BLE 通知** | AT 指令 `AT+GATTSEND=AAA5%s`（发送/notify）、`AT+GATTSET=AAA2/AAA3/AAA7%s`（写本地特征值） | BLE GATT |

另外 `[ECSDKImp]openAppPage: page=%d` / `openAppPage2: page=%d, channel=%d` / `sendSwitchAppToMainPage`
说明它还能**反向请求手机切 App 页面**——注意这是「仪表让手机换页」，不是「手机让仪表换页」，与 §10.2 不冲突。

### 10.4.2 但官方 App 并没有消费这些事件

| 检查 | 结果 |
|---|---|
| App 识别的 `fun` 白名单 | 只有 `funSwitch` / `mirror` / `ota` / `skin` / `activate` / `weather` / `curLocation` / `resetWifi` / `hotspot`（`LinkFragment` 内常量），**无 `key` / `keyEvent` / `input`** |
| `actionId` / `keyCode` / `sendKeyEvent` 在 APK 里 | 只出现在 weex/uni-app 输入组件与华为 HMS，**不在 EY SDK** |
| BLE 是否订阅 AAA5 通知 | 否。全库唯一 `onCharacteristicChanged` 在 `io.dcloud` 蓝牙插件里；EY SDK 只写 `aaa7/aaa8` |
| 固件是否只在镜像会话内转发 | 是（`mirror not started`） |

所以分两层看：

- **投屏（Wi-Fi / EY）层**：确实没有按键消息，也没有接收端——这一层是断的；
- **蓝牙层**：按键是通的，但走的是经典蓝牙 HFP，只有通话控制语义（见 §10.4.4 的历史实测）。

两者不矛盾：**车把按键确实会到手机，只是不走投屏链路、也不是原始键值。**

### 10.4.3 对我们的意义（与 §10.2 分开看）

- 想用「手机发按键让仪表切页」——**彻底不通**，这条已经可以结案；
- 反过来，「**车把按键 → 手机**」是**真实存在且已实测通了**的通道，但被 HFP 限死成「接听/挂断」。要做「原车按键控 CarPlay」（上一首/下一首/返回），
  还缺原始键值通道——候选是 BLE `AAA5` notify 或 `ReqScreenEvent`（见 §10.3 的按键回传抓包）。
  MOTO-HUB 的 handlebar buttons 做的正是这件事，说明这条路在同类硬件上走得通。

三条推论：

1. `1.0.7.5` / `1.0.7.6` 发的 `{"fun":"key","code":27}` 一类命令**在协议里没有对应实现**——官方 App 的 `fun` 白名单里根本没有 key，
   车机也不解析入向按键。这与 §10.2「切页命令不存在」互相印证：**手机侧没有任何途径把按键注入仪表**。
2. `unsupported key=%d` 说明可转发的键值有**白名单**，不是任意键都发。
3. `mirror not started` 说明按键转发依赖镜像会话——这给了我们一个可抓包验证的入口（见 §10.3）。

> 与方法学一致：以上均为固件/APK 静态字符串，未经动态验证；但符号成组出现（发送函数 + 失败分支 + 服务名），判定置信度高。

### 10.4.4 历史实测：车把按键走经典蓝牙 HFP（2026-11 期间，已记入 `docs/KOVE-800X.md`）

早前实车测试的记录原文：

> 「车机物理按键走**经典蓝牙 HFP**（接听/挂断），App 拿不到原始按键，无法映射到 CarPlay」
> —— `docs/KOVE-800X.md`「已知限制」

**2026-12-03 补充实测（键位映射）**：手机蓝牙连上车机后，来电时

| 按键 | 行为 |
|---|---|
| **ENT** | **接听** |
| **ESC** | **挂断** |

这组映射把结论钉死了：

- 车把按键不是"没反应"，而是被固件翻译成 **HFP 的接听/挂断**（对应 AT `ATA` / `+CHUP`，或 `+CKPD=200`）发给手机；
- 手机侧收到的是**通话语义**，不是原始键值——所以第三方 App（含 CarWithin）拿不到 ENT/ESC 的 keyCode；
- **副作用（对我们是好事）**：CarPlay 里来电时，按车把 ENT 就能接、ESC 能挂，CarPlay 界面会跟随系统通话状态变化，**不需要掏手机**。这条要写进用户手册，别当缺点。

**ESC 的双重语义**（容易混淆，记录在此）：

| 场景 | ESC 短按 | ESC 长按 |
|---|---|---|
| 通话中 | **挂断**（HFP `+CHUP`） | 未测 |
| 非通话（主界面） | 无动作 | **进入/退出镜像页**（`docs/KOVE-800X.md` §4） |

> 也就是说：**"长按 ESC 进镜像页"与"短按 ESC 挂断"是两套互不冲突的语义**，这也是为什么之前用命令模拟 ESC 永远无效——ESC 是仪表本地键，只有长按语义在本地生效，短按语义走蓝牙。

这条结论解释了三件此前互相打架的事：

| 现象 | 解释 |
|---|---|
| 11111/11113 上从来抓不到按键 JSON | 按键**不走投屏链路**，走的是蓝牙 HFP |
| 官方 App 的 `fun` 白名单里没有 key | App 确实不通过 EY 收按键；通话键由系统电话栈处理 |
| 固件却有 `sendSystemKeyEvent` / AOA HID / BLE `AAA5` | 那是 Carbit EC SDK 的**通用能力**，在 USB AOA 或其它车型/固件上启用；800X 的 Wi-Fi 路径未见启用证据 |

含义：**按键回传是"有，但只有通话语义"**——能接听/挂断，不能上一首/返回，也拿不到键名/键值。

> 证据等级：结论来自实车按键测试，但仓库只保留了这一句结论，原始 HCI 日志/时间戳未留档；
> 若要做 CarPlay 按键映射，需重新按 §10.3 #3 抓一次（含蓝牙 HCI，而不只是 TCP）。

---

### 10.4.5 SDK 侧证据：按键 API 有，但**不在 EY 模块里**

固件里能直接看到源文件名：

```
D:\AMT630HV100\sansan-mvutils-lib\mwutils--630hv10020250428\mwutils-v2.3.0.7\
amt630hv100-freertos\app\carlink\EY\carlink_ey_server.c
```

即 **EY 是方案商 mwutils v2.3.0.7 里的一个 carlink 子模块**，与 PXC 并列。两者的 API 面差别极大：

| 模块 | 与按键/输入相关的符号 | 说明 |
|---|---|---|
| **EY（我们用的这套）** | `carlink_ey_init`、`carlink_ey_network_init`、`EY_CARLINK_EVENT_CONNECT`、`EY_CARLINK_EVENT_DISCONNECT` | **只有建立/断开两个事件，没有任何按键或输入 API** |
| **PXC（卡比特/春风那条）** | `sendBtnEvent`、`sendInputAction(actionId,keyCode)`、`sendInputText(text)`、`sendInputSelection(start,stop)`、`sendSwitchAppPage`、`sendSwitchAppToMainPage`、`sendSwitchFront`、`sendStartPhoneBluetooth`、`sendRequestPhoneNotification` | 一整套「车机驱动手机 UI」的 API（翻页、输入文字、选中、按键） |
| EC SDK 封装层 | `openAppPage(page)`、`openAppPage2(page,channel)`、`playCarTTS`、`queryPageIcon`、`queryGPS`、`queryTime` | 对 PXC/AOA 的上层包装 |
| AOA HID（USB） | `sendKeyEvent(key)`、`sendHidControlEvent`、`sendHIDTouchEvent` | USB 附件模式，仪表当 HID 设备 |
| CtrlService（镜像态） | `sendSystemKeyEvent` → `ReqScreenEvent`、`sendTouchEvent` | 仅 `mirror started` 后可用 |
| BLE | `AT+GATTSEND=AAA5`（notify）、`AT+GATTSET=AAA2/AAA3/AAA7` | 固件用 AT 指令操作 GATT |
| **经典蓝牙栈** | `+CKPD`、`ATA`、`+CHUP`、`+BVRA`、`+VGS/+VGM`、`+CLIP`、`AT+AVRCPCFG=35`、AVRCP passthrough；事件 `EC_EVENT_BT_HFPSTAT` | 仪表同时是 **HFP HF + AVRCP CT**（还有 A2DP/PBAP/MAP） |

结论（这也是对「SDK 里有没有相关功能」的正面回答）：

1. **有**——`sendBtnEvent` / `sendInputAction(keyCode)` / `sendKeyEvent` 这些 API 在 SDK 里是齐的，语义明确（把车机侧的按键与输入动作发给手机，让手机执行翻页、输入、选中）。
2. **但都不在 EY 模块**。EY 的 `carlink_ey_server.c` 只对外暴露连接/断开，没有任何按键函数——所以 **800X 走 11111/11113 这条路上，物理上不存在按键 API**。
3. 800X 上真正落地的是**经典蓝牙栈**（HFP/AVRCP），与 §10.4.4 的实车结论一致：能接听/挂断，拿不到原始键值。
4. 若要在 800X 上做按键映射，只有两条路：①抠蓝牙侧（HFP 已限死语义，AVRCP 是否被按键驱动待验证）；②换 PXC 型仪表/固件（有 `sendBtnEvent`，但那不是这块表）。

> 方法学：以上为固件符号与日志串，未做反汇编级调用图分析；「API 是否存在」置信度高，
> 「在 800X 上是否被按键触发」不成立（EY 模块无此函数）。

## 11. 证据与复现

### 11.1 文件

| 文件 | 内容 |
|---|---|
| `证据/kove_session.pcapng` | 真实 iPhone→车机 20 秒完整会话 |
| `证据/kove_real.h264` | 592×800，368 帧真实导航视频 |
| `证据/carplay_cast.h264` | CarPlay/凯越 App 45 秒会话，1354 帧 |
| `参考7-仪表二维码解析.md` | 二维码字段与含义 |
| `参考8-真实投屏会话抓包分析.md` | OK 参数、心跳、H.264 分析 |
| `参考9-自定义发送端验证.md` | 不依赖凯越 App 的发送端验证 |
| `工具/kove_sender.py` | 可运行的 EY 发送端原型 |
| `工具/probe_gauge.py` | 被动读取 11111/11113 |
| `工具/mac_headunit/fake_headunit.py` | 假车机（592×800，OK/心跳） |

### 11.2 抓包方法（iPhone）

```bash
# 安装 pymobiledevice3（Python 3.10+）
python3 -m venv /tmp/pymd
/tmp/pymd/bin/pip install pymobiledevice3

# USB 连接 iPhone，信任电脑
/tmp/pymd/bin/pymobiledevice3 pcap --interface en0 --out kove.pcapng
```

- 不需要 Xcode、不需要越狱、不需要开发者模式（实测 pcap 可抓）；
- 抓包时 iPhone 必须是车机热点唯一客户端；
- 抓到的 pcapng 可用 Wireshark/tshark 分析，或 `pymobiledevice3` 自带输出。

### 11.3 复现发送端

```bash
# Mac 连车机热点（iPhone 必须断开）
python3 工具/kove_sender.py --host 192.168.13.1 \
  --h264 证据/kove_real.h264 --seconds 20
```

然后在仪表按 ESC 切到导航页。

---

## 12. 版本记录

| 日期 | 版本 | 变更 |
|---|---|---|
| 2026-12-03 | v1.2 | 补 §10.3 待验证清单（多客户端/BLE/JPEG/checksum 校验/固件对比），标明条件与判定标准 |
| 2026-12-03 | v1.1 | 补 §10.1：官方 App 1.1.7 静态核对——checksum 算法、Func 枚举、JPEG 能力、无触摸通道、BLE UUID |
| 2026-11-27 | v1.0 | 首版：基于凯越 App 反编译、iPhone pcap、Mac 发送端实测整理 |

---

## 13. 免责声明

本文档基于对自有设备、公开 App 和本地抓包的分析，仅用于个人设备互操作与研究。协议可能随固件/App 版本变化；请勿用于未经授权的设备、绕过付费/认证或商业分发。文中的 Wi-Fi 密码、MAC、activeKey 等属于设备凭证，请自行妥善保管。
