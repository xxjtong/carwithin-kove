# 参考 2：CarWithin 能否支持凯越？——评估与方案 B 工作量

> 结论：**原版不支持**；但可作为新增输出模块定制。本文记录评估依据与最小投屏版的工作量/token 估算，供方案 A 失败后决策。

## 1. CarWithin 是什么

- iOS 16+ 侧载 App，用私有接口在**同一台 iPhone 上运行 CarPlay**，再输出到外部；
- 现有输出：浏览器（HTTP/HTTPS）、无线 CarLife、AirPlay（实验）、摩托车仪表协议：极核（6.2"/SE+/AE2）、九号（4.3"/5"/7"）、春风（5"/6.2"）、台铃（4.3"）；
- 每个仪表 = 一个 Output 模块：`start()` 建链、`append(data, codec, keyframe)` 收 CarPlay 的 H.264 帧、`stop()`；挂在 `HeadUnitOutput` 枚举 + `NativeReceiver` 分发；
- 已有：VideoToolbox 编解码、缩放/重编码、关键帧请求、后台保活、设置页、Wi-Fi 预设、BLE 外设（`BLEBootstrap`）、BLE 中心参考（`ANTBMSClient`）。

仓库 `grep -ri "凯越|kove|eryanet|易连"` 零命中。

## 2. 为什么不能直接用

| 层 | 凯越（Eryanet） | CarWithin 现有 |
|---|---|---|
| 配网 | BLE 服务 `aaa0` + 特征 aaa1~aaaa | 无此流程（BLE 只做自家接收端） |
| 组网 | 手机热点 / Wi-Fi Direct / 车机 AP | iPhone 只能手动加入目标 Wi-Fi |
| 控制 | TCP 11113，`EY` 帧 + JSON | 各仪表各自握手，均非 EY |
| 视频 | TCP 11111，`AA BB CC` 头 + H.264/JPEG | 有 H.264 管线，帧格式各异 |
| 参数 | 车机 `"OK"+参数` 决定分辨率/帧率/码率；`MIRROR_START` 重试到 ACK；2s `WIDTH_HEIGHT`；12s 心跳 | 有按上报尺寸协商（极核 SE+ 最接近） |

开源项目 [carlink](https://github.com/ibrahimdawood/carlink) 实现的是 **CarbitLink/EasyConnection（亿连，武汉卡比特）**，走 10920/10930、PXC/ECP、USB/Wi-Fi Direct，与凯越的 11111/11113 + `AA BB CC` **不是同一协议**，不能复用；只能参考其工程结构。

## 3. 关键可行性风险

1. **iOS 不能编程创建热点**：凯越 Android 端用 `startLocalOnlyHotspot()`。iPhone 只能用户手动开个人热点（密码需用户自己填给 App），或依赖车机自带 AP；
2. **iOS 不支持 Wi-Fi Direct**：凯越 `-4`（P2P/5G）模式无解；
3. **无触控回传**：凯越协议只有 `mirrorControl/light/...` 少量指令，没有触控通道；车机只能看；
4. **音频不在投屏流**：`AUDIO_DATA` 定义了但本 App 未使用，音频走蓝牙 A2DP 或手机；
5. **私有 CarPlay 接口**：侧载、AGPL-3.0、系统升级可能失效。

> 2026-11 用户补充：凯越车机自带热点、iPhone 会自动连上，且**不考虑连接与触控**。这能省掉 BLE 与热点创建，只需 TCP 视频 + 握手 + 编码适配，风险 1/2 基本消失，风险 3/4 仍存在。

## 4. 最小投屏版（方案 B-MVP）范围

假设：车机自带热点、iPhone 已连上、不做 BLE、不做触控、不做控制 JSON 业务、先只做 TCP H.264。

必须实现：

1. 取车机 IP：车机是热点网关，读当前 Wi-Fi 默认网关（可复用 `PxcConnection.gateway(for:)`），加手动 IP 兜底；
2. TCP 连 11111，`NWConnection`；
3. `AA BB CC` 帧封装/解析：序号 u16 LE、16 位折叠校验、长度 u32 LE；
4. 最小握手：`MIRROR_START(w,h)` 每 500ms 重发直到 `0x0F ACK`；每 2s `WIDTH_HEIGHT`；解析 `0x0F` JSON 心跳（12s 超时重连）；
5. CarPlay 帧接入：解码 → 缩放 → 重编码 H.264（复用现有管线），SPS/PPS 先发、关键帧门控；
6. 不做：11113 控制通道、JPEG 兜底、UDP 兜底。

代码量：新增 `KoveOutput.swift` 约 400–600 行 + 集成改动（枚举/配置/设置页/分发）约 100–200 行，合计 **600–800 行 Swift，8–12 个文件**。

## 5. Token / 工作量估算

| 阶段 | 内容 | Token（低） | 期望 | 高 |
|---|---|---|---|---|
| A 读码+设计 | NativeReceiver / CfmotoOutput / PxcConnection / 配置与设置页 | 150k | 300k | 500k |
| B 协议层 | TCP、帧封装、握手、ACK/心跳、重连 | 300k | 600k | 900k |
| C 视频接入 | 解码→缩放→H.264 重编、SPS/PPS、IDR | 300k | 600k | 900k |
| D 集成+构建修复 | 枚举/设置/配置/编译迭代 | 200k | 500k | 900k |
| E 实机联调 | 用户回传日志/抓包，3–5 轮 | 300k | 800k | 1.5M |
| **合计** | | **1.2M** | **≈2.8M** | **3.8M** |

- 只做协议层骨架 + 集成（视频源另接）：**0.8M–1.5M tokens**；
- 若本地无法 `xcodebuild`（私有 TDSCarKit/签名），需人工回传编译错误，+30–50%；
- 按 ¥1,500–2,500/人日折算：MVP 约 4–5 周、完整版 7–9 周（单人，含实机测试）。

## 6. 建议顺序

1. **先做方案 A**（零开发镜像绕路），成本 0；
2. A 不通再走 B：先写 Python 最小 sender（10–20 万 tokens）验证车机是否接受无 BLE 直连投屏，再决定是否投入 1.2M–3M tokens；
3. 若只想要 CarPlay 体验且不想折腾：方案 C（Chigee AIO-5/AIO-6、Carpuride）更稳。

## 7. 参考

- CarWithin：https://github.com/xmz28/CarWithin
- carlink（CarbitLink 协议参考，非凯越）：https://github.com/ibrahimdawood/carlink
- 凯越 App：App Store `id6744005526`
- EYLINK：App Store `id1569548864`
