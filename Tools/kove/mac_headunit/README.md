# Mac 端 Eryanet 测试工具（假车机 + 抓包）

用于在**没有凯越车机**的情况下验证 Eryanet（易连）投屏协议，或配合真实车机抓 BLE 日志。
仅限自有设备、自有账号的协议研究与联调。

## 目录

| 文件 | 说明 |
|---|---|
| `fake_headunit.py` | Mac 上的假车机 TCP 服务：11111 视频 / 11113 控制，回 OK 参数与 ACK、落盘 H.264 |
| `ble_headunit.swift` | Mac 上的假车机 BLE 外设：模拟服务 `0000AAA0` 与 aaa1~aaaa 特征 |
| `ble_headunit` | 已编译的 arm64 可执行文件（可删掉自己编译） |
| `README.md` | 本文件 |

## 环境

- macOS（已在 macOS 27 / Apple Silicon 验证编译）
- Python 3.9+（脚本无第三方依赖）
- Xcode Command Line Tools（仅编译 BLE 工具需要）：`xcode-select --install`
- 蓝牙可用；首次运行 BLE 工具时，系统会弹「终端想使用蓝牙」→ 允许（系统设置 → 隐私与安全性 → 蓝牙）
- 抓包需要 `sudo`（tcpdump）

---

## 一、TCP 假车机（先测这个）

### 启动

```bash
cd 工具/mac_headunit
python3 fake_headunit.py
# 自定义参数：
python3 fake_headunit.py --width 1024 --height 480 --bitrate 4000 --h264-out out.h264 --verbose
```

默认监听：

- `0.0.0.0:11111` 视频（`AA BB CC` 帧）
- `0.0.0.0:11113` 控制（`EY` + JSON）

启动后等手机连入；连上会先发 13 字节 `OK` 参数（portraitW/H、landscapeW/H、fpsMode、bitrate），收到 `MIRROR_START` 回 `0x0F ACK`，每 3 秒发一次心跳，收到的 H.264 会追加写入 `out.h264`。

### 本机自测（不接手机）

```bash
# 终端 1
python3 fake_headunit.py --video-port 21111 --control-port 21113 --h264-out /tmp/out.h264 --verbose
# 终端 2（发一个 MIRROR_START + 假关键帧）
python3 - <<'PY'
import socket, struct
def frame(func, payload=b"", seq=0, cks=0, with_seq=False):
    h=bytearray(12); h[0:3]=b"\xaa\xbb\xcc"; h[3]=func
    if with_seq: h[4:6]=struct.pack("<H",seq); h[6:8]=struct.pack("<H",cks)
    h[8:12]=struct.pack("<I",len(payload)); return bytes(h)+payload
v=socket.create_connection(("127.0.0.1",21111),3)
print("OK:", v.recv(13))
v.sendall(frame(0x04, struct.pack("<HH",1024,480)))
print("ACK:", v.recv(256)[:64])
payload=struct.pack("<I",1234)+b"\x00\x00\x00\x01\x65"+b"\x88"*100
v.sendall(frame(0x00,payload,seq=1,with_seq=True,cks=0))
input("按回车结束…")
PY
```

### 看画面

```bash
# 需要 ffmpeg（含 ffplay）：brew install ffmpeg
ffplay -f h264 -i out.h264
# 或：ffmpeg -f h264 -i out.h264 -c copy out.mp4
```

> `out.h264` 是 Annex-B，可能缺少 SPS/PPS（取决于手机是否先发），ffplay 能自动等参数集；若黑屏，用 `--verbose` 确认是否收到了 0x00 帧。

### 自测记录（MacBook，2026-11-27）

- `python3 -m py_compile fake_headunit.py` 通过；
- 本机回环：OK 13 字节 → MIRROR_START 1024×480 → ACK JSON → VIDEO_DATA 落盘 105B；
- 控制通道 EY 帧解析与 ack 回复正常。

---

## 二、BLE 假车机（模拟 GATT）

### 编译

```bash
cd 工具/mac_headunit
swiftc -O ble_headunit.swift -o ble_headunit
```

### 运行

```bash
# 默认：IP 192.168.43.1，连接类型 -1（手机热点），设备名以 ITE 开头
./ble_headunit

# 模拟「车机自带 AP」：把 IP 改成 Mac 在该 AP 上的地址，类型给其它值（按需）
./ble_headunit --ip 192.168.1.1 --type 1 --name ITE-KoveTest
```

首次运行会请求蓝牙权限；授予后开始广播 `ITE-MacTest`（可改 `--name`），服务 `0000AAA0-…`，特征：

| 特征 | 行为 |
|---|---|
| AAA1 | 读：返回 `--ip` |
| AAA2 / AAA3 | 写：记录 SSID / 密码 |
| AAA4 | 读：返回 `--type`；写：记录 |
| AAA5 | 读：返回 `--mac`（可带 `&activeKey`） |
| AAA6 / AAA7 | 读：信息 / 车辆 JSON |
| AAA8 | 读写：OTA 占位 |
| AAA9 / AAAA | 读：`1`（表示支持 11113 / 11111） |

所有读写都会打印，带时间戳，便于和手机侧日志对齐。

> 注意：App 可能按设备名前缀 `ITE` 过滤、也可能校验 BLE MAC 或激活信息。若扫描不到，先用 **nRF Connect** 确认广播名与服务；若连上后流程卡住，见「四、激活与绑定」。

---

## 三、把手机接进来（两种拓扑）

### 拓扑 A（推荐，Android 手机）：手机开热点，Mac 当客户端

1. 手机开个人热点（2.4GHz 兼容性最好）；
2. Mac 加入该热点；
3. Mac 查自己在该网段的 IP：`ipconfig getifaddr en0`；
4. 跑 BLE 假车机，`--ip` 填 Mac 的 IP，`--type -1`（告诉 App 走"手机热点"分支）；
5. 跑 TCP 假车机；
6. 手机 App 按正常流程连接车机（BLE 会连到 Mac 的 `ITE-…`）。

链路：手机（热点/AP）→ Mac（客户端，跑 BLE + TCP 服务）→ 手机再回连 Mac 的 11111/11113。所有字节都在 Mac 上。

### 拓扑 B（iPhone / EYLINK 要求连 `iteAP`）：Mac 当 AP

1. 系统设置 → 通用 → 共享 → **互联网共享**：
   - 来源选「以太网 / 雷雳桥」；
   - 共享到「Wi-Fi」；
   - Wi-Fi 选项里把名称改成 `iteAP`（或 App 期望的名字），设置密码与信道；
2. 打开共享，iPhone 加入该 Wi-Fi；
3. `ipconfig getifaddr bridge100`（或 `ifconfig -l` 找到新出现的网桥）拿到 Mac 的 IP；
4. `./ble_headunit --ip <Mac在该AP的IP> --type 1`，再跑 `fake_headunit.py`；
5. iPhone App 按流程连接。

> 风险：没有上游网络时 macOS 可能拒绝启动互联网共享；更稳的做法是用一个旅行路由器（GL.iNet 等 OpenWrt）做 AP，Mac 用网线接路由器，再在 Mac 上跑服务。iPhone 的 Personal Hotspot 也可以由 Mac 加入（拓扑 A 的变体），但 EYLINK 若强制 `iteAP` 就只能用拓扑 B。

---

## 四、激活与绑定（最容易卡住的地方）

凯越 App 的 Eryanet SDK 有激活/车辆绑定逻辑（`com.eryanet.ite.activate.*`，BLE 侧 `aaa5` 可能带 `&activeKey`）。

- 如果 App 在假车机上一直停在"连接/激活"：先用**真车 + 手机**成功投屏一次，同时抓 BLE 日志，记录：
  - `aaa5` 的完整值（MAC 与 activeKey）；
  - `aaa1/aaa2/aaa3/aaa4` 的读写顺序与内容；
  - App 弹出的激活/绑定提示。
- 把 `aaa5` 的值用 `./ble_headunit --mac "…&…"` 注入重试；
- 如果仍被云端校验拦住，Mac 端只能做"被动记录 + 协议验证"，不能完整模拟。

---

## 五、抓包命令

### TCP（Mac 终止连接时其实已全量记录）

```bash
# 拓扑 A：Mac 加入手机热点
sudo tcpdump -i en0 -s 0 -w eryanet.pcap 'tcp port 11111 or tcp port 11113'

# 拓扑 B：Mac 做 AP 时接口通常是 bridge100，先确认
ifconfig -l
sudo tcpdump -i bridge100 -s 0 -w eryanet.pcap 'tcp port 11111 or tcp port 11113'
```

Wireshark：打开 pcap → 过滤 `tcp.port == 11111` → 右键 **Follow → TCP Stream**，可导出原始字节；`Statistics → Conversations` 看吞吐/重传。

### BLE

- **Android**：开发者选项 → 开启「蓝牙 HCI 信息收集日志」→ 复现一次 → `adb bugreport` 或（有权限时）`adb pull /data/misc/bluetooth/logs/btsnoop_hci.log` → Wireshark 打开（btsnoop）。
- **iPhone**：安装 Apple 的 **Additional Tools for Xcode** → 打开 **PacketLogger** → 选中 iPhone → Start；抓完导出，按 ATT 特征过滤。
- Mac 自身作为 BLE 外设时，所有读写已在终端日志里，无需额外 sniffer。
- macOS 内置 Wi-Fi **不能**做 BLE 嗅探；不要在这上面浪费时间。

### 被动抓 Wi-Fi（真车 + 手机，不推荐）

- macOS 27 已移除 `airport` 工具，内置 Wi-Fi 也不支持 monitor mode，**无法**直接抓真实车机与手机之间的 802.11 单播；
- 替代：Linux + 支持 monitor mode 的网卡（Atheros/MT76），或带端口镜像的路由器，或用 Mac 做 AP 的拓扑（这样 Mac 天然在路径上）。

### 延迟/弱网模拟

- Xcode 的 **Network Link Conditioner**（Additional Tools）可直接给 Mac 加延迟/丢包；
- 或 `dnctl` + `pfctl` 做 dummynet 规则。

---

## 六、判定标准

- App 能连上假车机、发 `MIRROR_START` → 协议握手成立；
- 能持续收到 `VIDEO_DATA` 且 `out.h264` 可播放 → 视频链路成立；
- 能收到 `MIRROR_STOP`、控制 JSON → 控制链路成立。

达到以上三点，说明"车机端协议"已被完整复现，方案 B（给 CarWithin 加 `KoveOutput`）或任何发送端实现都只是工程量问题，不再是未知数。

---

## 七、边界与风险

1. **不能替代真机**：BLE 广播参数、配对/加密、厂商私有校验可能不在静态协议里；
2. **激活/账号**可能绑车或绑云，模拟端未必能通过；
3. iPhone 侧若强制 `iteAP` 与特定设备名，需要 Mac AP + 改广播名；
4. 本工具会把收到的视频落盘，注意隐私与存储；
5. 仅在自有设备、合法授权范围内使用。
