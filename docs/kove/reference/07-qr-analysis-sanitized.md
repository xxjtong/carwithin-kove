# 参考 7：仪表二维码解析（KOVE-XXXXXX）

> 来源：车主拍摄的仪表屏幕照片 `IMG_7072.HEIC`（2026-11-27 15:51，仪表显示 `APP扫码连接WIFI`）。
> 二维码为仪表配网/投屏入口，已用 Vision 解码。

## 1. 原始内容

```
http://125.122.33.184:8081/kove?device=KOVE-XXXXXX&ssid=DIRECT-KOVE-XXXXXX&pwd=<热点密码>&name=KOVE-XXXXXX&mac=<仪表MAC>&IP=192.168.13.1&port1=11111&port2=11113&key=<activeKey>&w=592&h=800
```

## 2. 字段含义

| 字段 | 值 | 说明 |
|---|---|---|
| base | `http://125.122.33.184:8081/kove` | 凯越 App 下载落地页；后面拼查询参数 |
| device | `KOVE-XXXXXX` | 设备名/车型标识 |
| ssid | `DIRECT-KOVE-XXXXXX` | 仪表热点（屏幕显示为 `KOVE-XXXXXX`，二维码里是 `DIRECT-` 前缀） |
| pwd | `<热点密码>` | 热点密码 |
| name | `KOVE-XXXXXX` | 设备名（App 用 `name` 判断连接方式；`name=AP` 时走 AP/JPEG 分支，否则走 P2P/QR 分支） |
| mac | `<仪表MAC>` | 仪表 MAC（BLE/设备标识） |
| IP | `192.168.13.1` | 仪表在该热点中的地址（网关） |
| port1 | `11111` | 视频通道（`AA BB CC` 帧） |
| port2 | `11113` | 控制通道（`EY` 帧 + JSON） |
| key | `<activeKey>` | 32 位 hex，对应 App 里的 `activeKey`（激活/OTA 命名用） |
| w / h | `592` / `800` | 仪表竖屏分辨率（编码目标） |

## 3. 这次确认了什么

1. **无 BLE 的配网路径是真实存在的**：二维码里直接给了 SSID/密码/IP/端口/key/分辨率，手机扫码或手动连 Wi-Fi 即可，不依赖 BLE。
2. **端口再次确认**：11111 视频、11113 控制；与固件里的 `tcp_server_11111_connected`、`Invalid magic word on port 11113` 完全对应。
3. **仪表是热点网关**：`192.168.13.1`，手机连上后应是 `192.168.13.x`，手机作为 TCP 客户端连 11111/11113。
4. **分辨率 592×800（竖屏）**：编码/`MIRROR_START` 的目标尺寸；之前固件里的 `w/h` 参数就是它。
5. **`key` 是 activeKey**：App 的 `JPEGConnectBean` 把它赋给 `activeKey`，用于激活/OTA 文件名（`<mac>_<activeKey>_<carAppId>_ota`），不是 Wi-Fi 密码。
6. **`name` 不是 `AP`**：App 扫码后走 `P2PQRScanResult` 分支（Wi-Fi Direct/QR），但二维码同时给了 SSID/pwd，所以 iPhone 这类不支持 P2P 的设备也可以**手动加入这个热点**，再连 TCP（这正是你之前说的"iPhone 自动连车机 WiFi"）。

## 4. 仍然未知 / 需要用流量验证

- 11113 连接时是否要求把 `key`/`mac` 带进握手（EY 帧本身没有 key 字段，可能在 JSON 或激活流程里）；
- `key` 是否参与视频帧校验/加密（目前看只是 activeKey）；
- 车机在 11113 上主动下发的完整 JSON 指令集；
- 触摸事件是否只在 CarbitLink/PXC 路径启用（固件里有 `sendTouchEvent`，Kove App 未用）。

## 5. 立即可做的验证（不需要拆机）

### 5.1 Mac 连上仪表热点，确认端口

```bash
# Mac 加入 DIRECT-KOVE-XXXXXX，密码 <热点密码>
ipconfig getifaddr en0          # 应该是 192.168.13.x
nc -vz 192.168.13.1 11111
nc -vz 192.168.13.1 11113
```

### 5.2 被动读 11113（只看车机发什么，不发数据）

```bash
python3 工具/probe_gauge.py --host 192.168.13.1 --port 11113 --seconds 15
```

### 5.3 用"改造二维码"让真 App 连到 Mac 的假车机（最有效）

思路：把二维码里的 `IP` 改成 Mac 的地址、`port1/2` 改成 Mac 上的自定义端口、`name` 改成 `AP`，让 App 走 AP/JPEG 分支；`ssid/pwd` 填 Mac 与手机共同所在的网络（例如 iPhone 热点）。

生成二维码：

```bash
swiftc -O 工具/make_qr.swift -o /tmp/make_qr
/tmp/make_qr 'http://125.122.33.184:8081/kove?device=KOVE-XXXXXX&ssid=<共同WiFi>&pwd=<密码>&name=AP&mac=<仪表MAC>&IP=<Mac的IP>&port1=21111&port2=21113&key=<activeKey>&w=592&h=800' /tmp/test_qr.png
```

Mac 端同时跑：

```bash
python3 工具/mac_headunit/fake_headunit.py --video-port 21111 --control-port 21113 --width 592 --height 800 --h264-out out.h264 --verbose
```

手机用凯越 App 的扫码功能扫 `/tmp/test_qr.png`（显示在屏幕上），观察 App 是否连上 21111/21113 并发 `MIRROR_START`。
若 App 因"设备不存在/激活失败"拒绝，再考虑把 `key/mac` 换成真机值（已经是真机值），或退回真机抓包。

## 6. 安全提醒

- 二维码里包含**热点密码**和 **activeKey**，等同于设备凭证；不要公开晒图/发给无关人员。
- 如果热点密码可改，建议改成非 `<热点密码>` 的强密码；`key` 若可重新激活/更换，也建议轮换。
- 抓包文件可能包含 token/画面，注意本地保存与脱敏。
