# 参考 3：用 MacBook 测试 Eryanet 投屏 + 抓包的方案评估

> 结论：**可行，且是目前最划算的一步**。但 MacBook 不是"万能嗅探器"：
> - 它可以**冒充车机**（BLE 外设 + TCP 服务），从而完整看到手机发给车机的每一个字节；
> - 它**不能**被动监听真实车机与手机之间的 Wi-Fi 单播，也**不能**嗅探 BLE；
> - 真车流量的抓取要靠手机侧日志（PacketLogger / Android HCI snoop）或额外硬件。
>
> 最适合的用法：**Mac 当假车机，手机主动连上来**。本目录已提供可运行的工具（见 `工具/mac_headunit/`）。

---

## 1. 能力边界

| 能力 | MacBook | 说明 |
|---|---|---|
| 模拟 BLE 车机（GATT 外设） | ✅ | CoreBluetooth `CBPeripheralManager`，可注册 aaa0/aaa1~aaaa，观察全部读写 |
| 模拟车机 TCP 服务（11111/11113） | ✅ | Python 脚本已提供，回 OK/ACK、落盘 H.264 |
| 充当 Wi-Fi AP | △ | 需「互联网共享」且有上游接口；无网时 macOS 可能拒绝；更稳用旅行路由器 |
| 加入手机热点 / 车机 AP | ✅ | 普通客户端 |
| 抓 TCP 流量 | ✅ | 作为端点已全量记录；tcpdump/Wireshark 看时序、重传 |
| 抓 BLE 读写 | ✅ | 作为外设时自身日志即全量；**被动嗅探 BLE ✗** |
| 被动抓真车 Wi-Fi 单播 | ❌ | macOS 27 已移除 `airport`，内置 Wi-Fi 无 monitor mode |
| 真车完整 MITM（透明代理） | ✗/△ | 需双网卡 + 同 SSID AP + 代理，工程量大；不建议作为第一步 |
| 验证 H.264 码流 | ✅ | `ffplay -f h264 out.h264` |
| 延迟/弱网注入 | ✅ | Xcode Network Link Conditioner 或 `dnctl`/`pfctl` |

---

## 2. 三种测试拓扑

### 拓扑 A（推荐）：手机开热点，Mac 当客户端 + 假车机

```
手机（开热点） ──Wi-Fi──► Mac
   │  1) BLE 连 Mac 的 ITE-... 外设
   │  2) 写 SSID/PWD（热点凭证）
   │  3) 读 aaa1 得到 Mac 的 IP
   └─ 4) TCP 连 Mac:11111/11113（假车机）
```

- 适合：**Android 手机 + 凯越 App**（与逆向的 APK 完全对应）；
- 优点：不需要 Mac 做 AP；Mac 天然在流量路径上；
- 步骤：手机热点 → Mac 加入 → `ipconfig getifaddr en0` → BLE 外设 `--ip <该IP> --type -1` → TCP 假车机；
- 抓包：`sudo tcpdump -i en0 -w eryanet.pcap 'tcp port 11111 or tcp port 11113'`。

### 拓扑 B：Mac 做 AP（iPhone / EYLINK 要求 `iteAP`）

```
iPhone ──Wi-Fi(iteAP)──► Mac（互联网共享）
   │  BLE 连 Mac 外设 → 读 aaa1 得 Mac 在 AP 上的 IP
   └─ TCP 连 Mac:11111/11113
```

- 适合：iPhone + EYLINK/凯越 App（其流程要求连车机热点 `iteAP`）；
- 门槛：macOS 互联网共享需要上游（以太网/雷雳桥）；无互联网时常无法启动；
- 更稳替代：用一个旅行路由器（GL.iNet 等）做 `iteAP`，Mac 用网线接路由器，服务仍跑在 Mac；
- 抓包：接口通常是 `bridge100`（`ifconfig -l` 确认）。

### 拓扑 C：真车 + 手机，只抓 BLE（不做 MITM）

- Mac 不在路径上，**抓不到**手机↔真车之间的 TCP 单播；
- 但可以抓 BLE：Android 用 HCI snoop log，iPhone 用 PacketLogger；
- 价值：拿到真车的 aaa1~aaaa 读写序列、激活值（aaa5 的 `MAC&activeKey`）、时序；
- 这些值可以注入拓扑 A/B 的假车机，提高"骗过"App 的概率。

> 不建议第一步做"真车透明代理"：需要 Mac 双网卡（一个做 AP、一个连真车 AP）+ 同 SSID + TCP 代理 + BLE 欺骗，变量太多。

---

## 3. 抓包矩阵

| 要抓什么 | 在哪抓 | 工具 | 备注 |
|---|---|---|---|
| 手机→车机 TCP 11111/11113 | Mac（假车机） | 服务端日志 + `tcpdump` + Wireshark | 服务端日志最准；pcap 看时序/重传 |
| JSON 控制通道 | Mac 11113 | 同上；Wireshark Follow TCP Stream | `EY` 帧 |
| BLE GATT 读写 | Mac（作为外设） | 工具终端日志 | 已带时间戳与 hex |
| 真车 BLE | 手机 | Android `btsnoop_hci.log` / iOS PacketLogger | 需要复现一次 |
| 真车 Wi-Fi | 不可行（Mac 内置网卡） | Linux + monitor 网卡 / 端口镜像路由器 | 成本高，非必需 |
| 弱网/延迟 | Mac | Network Link Conditioner / dummynet | 模拟真实骑行网络 |

---

## 4. 这套测试要回答的关键问题

1. `"OK"` 参数包是不是 13 字节、字段序是否为 `portraitW/H, landscapeW/H, fpsMode, bitrate`？
2. `MIRROR_START` 是否 seq/checksum 为 0、载荷是 `w(u16 LE)+h(u16 LE)`？
3. 车机 ACK 的 JSON 里有哪些字段、多久一次、手机是否靠它停止重发？
4. 手机在收到什么之后才开始发 `VIDEO_DATA`？SPS/PPS 是否单独发？
5. 11113 控制通道是否必须？没有它手机是否仍会投屏？
6. BLE 的 `aaa4` 返回值（-1/-3/-4/IP）如何影响组网分支？
7. 激活/绑定是否依赖真车或云端？能否用真车抓到的 `aaa5` 值重放？

只要 1–4 被确认，方案 B 的协议层就从"推测"变成"已知"，后面只是写代码和调参。

---

## 5. 主要风险

| 风险 | 影响 | 缓解 |
|---|---|---|
| App 激活/绑定绑真车或绑云 | 假车机连上但不投屏 | 真车成功一次，抓 aaa5/activeKey，注入重试；仍不行则只能做真车 BLE 记录 |
| BLE 设备名/广播参数不匹配 | App 扫不到 | 用 nRF Connect 对照真车广播；改 `--name` 前缀 `ITE` |
| iPhone 强制 `iteAP` | 拓扑 A 不可用 | 拓扑 B（旅行路由器更稳） |
| macOS 无网时无法开互联网共享 | 拓扑 B 起不来 | 旅行路由器 / 带上游的以太网 |
| 协议随固件/App 版本变化 | 抓到的结论过期 | 记录版本号；以本次抓包为准 |
| 抓包含隐私数据（SSID/密码/画面） | 泄露 | 本地保存、脱敏、用完删除 |

---

## 6. 工作量 / token 估算

| 阶段 | 内容 | 人日 | Token（agent 协助） |
|---|---|---|---|
| 工具准备 | TCP 假车机 + BLE 外设 + 抓包脚本（本目录已提供） | 0.5–1 | 0.1M–0.3M |
| 拓扑 A/B 打通 | 热点/AP、IP、BLE 广播、权限 | 0.5–1 | 0.1M–0.2M |
| 手机 App 联调 | 让它连上并走到 MIRROR_START | 1–3 | 0.2M–0.6M |
| 激活/绑定攻坚 | 真车抓包、注入、重试 | 1–5 | 0.2M–0.6M |
| 抓包与结论固化 | 记录、验证 H.264、形成协议文档 | 0.5–1 | 0.1M–0.2M |
| **合计** | | **约 3–10 人日** | **约 0.7M–1.9M** |

对比：直接盲写 `KoveOutput` 是 1.2M–3.8M tokens，且要反复实机试错；先花 ~1M 把协议钉死，能把后者的不确定性大幅压低，**通常更划算**。

---

## 7. 建议执行顺序

**Phase 0｜真车基线（半天）**
- 用真车 + 手机成功投屏一次；
- Android 开 HCI snoop / iPhone 用 PacketLogger，保存 BLE 日志；
- 记录 App 版本、车机固件、仪表分辨率；
- 记下 `aaa1~aaaa` 的读写序列和 `aaa5` 的完整值。

**Phase 1｜Mac 假车机（1–2 天）**
- 拓扑 A：手机热点 + Mac 客户端 + `ble_headunit` + `fake_headunit.py`；
- 目标：App 连上、发 `MIRROR_START`；
- 用 `--verbose` 看每一步；对照 Phase 0 的 BLE 序列找差异。

**Phase 2｜出流（1–3 天）**
- 让 App 持续发 `VIDEO_DATA`；`out.h264` 用 ffplay 验证；
- 调整 OK 参数（分辨率/帧率/码率），看 App 是否按预期编码；
- 记录 ACK/心跳时序。

**Phase 3｜激活攻坚（1–5 天，视情况）**
- 注入真车 `aaa5`/activeKey；
- 若仍被云端拦截，转为"真车 BLE 记录 + 方案 A 调优"，不再强求假车机。

**Phase 4｜结论**
- 成功：协议确认 → 方案 B 可开工，按 1.2M–3M tokens 预算；
- 失败：确认是账号/激活壁垒 → 放弃方案 B 的"无真车开发"，回到方案 A。

---

## 8. 与方案 A 的关系

- 方案 A（CarWithin + 系统镜像）**不依赖**这套测试，可以先跑；
- 这套测试的价值是：如果方案 A 体验不行，你能用最低成本判断方案 B 是否值得投入，而不是直接掷 1–3M tokens；
- 两套工具（`fake_headunit.py` / `ble_headunit`）也可用于方案 A 的排障：确认手机是否真的连上了车机、发的是什么。

---

## 9. 工具位置

- `工具/mac_headunit/fake_headunit.py`：TCP 假车机（已本机自测通过）
- `工具/mac_headunit/ble_headunit.swift` / `ble_headunit`：BLE 假车机（编译通过，首次运行需授予蓝牙权限）
- `工具/mac_headunit/README.md`：拓扑、命令、抓包速查
