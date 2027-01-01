# 参考 6：还能用哪些资料评估仪表的投屏协议

> 除了已经用过的「凯越 App + GaugeUpdater + 公开网页」，还有不少资料可以挖。
> 下面按**价值 / 获取难度**排序，并附上这次从固件里新挖到的协议细节。

---

## 0. 先看这次新挖到的（来自 `update.bin` 接收端）

固件里的日志字符串直接暴露了车机侧协议行为：

| 字符串 | 含义 |
|---|---|
| `New connection on port 11111` / `Client on port 11111 disconnected` | 车机在 11111 监听视频连接 |
| `Sync word error on port 11111` | 视频帧头校验失败（即 `AA BB CC` 同步字） |
| `Send heartbeat to 11111` | 车机会向 11111 发心跳 |
| `New connection on port 11113` / `Invalid magic word on port 11113` | 11113 控制连接，校验 `EY` 魔数 |
| `Payload on port 11113 too large` | 11113 有负载上限 |
| `ey_heartbeat_task_proc timeout!!!! 5s` | 车机侧心跳超时约 **5 秒**（手机侧是 12 秒） |
| `{"fun":"funSwitch","data":["cross"]}` / `["lane"]` / `["tbt"]` | 车机→手机 JSON 指令（路口/车道/TBT） |
| `{"fun":"resetWifi"}` / `{"fun":"hotspot","type":"%d"}` | 车机→手机控制指令 |
| `%s?device=%s&ssid=%s&pwd=%s&name=%s&mac=%s&IP=%d.%d.%d.%d&port1=11111&port2=11113&key=%s&w=%d&h=%d` | 仪表二维码/深链的 URL 模板（含端口、key、宽高） |
| `[CtrlService]configMirror` / `sendConfig` / `sendTouchEvent` | 车机固件具备画面配置与**触摸事件**能力（Kove App 可能未启用这条路径） |
| `onMirrorVideoReceived videoinfo changed realWidth/realHeight` | 车机会上报实际视频宽高，存在分辨率协商 |
| `openMirrorConnection_mirror width/height`、`startMirror_mTransportType` | 支持多种传输类型（USB/WiFi/P2P） |

这说明：**固件本身就是一份“接收端协议说明书”**，比只看手机 App 更完整。

---

## 1. 你手上已有、还能继续榨的资料

### 1.1 仪表固件 `assets/update.bin`（最高价值）
- 已找到 11111/11113 服务、同步字/魔数校验、心跳、JSON 指令、二维码模板；
- 还可做：
  - 提取 UPDF 分区（BANI/ROMA 段），做多版本 diff；
  - 用 Ghidra 对 Cortex-A5 原始镜像做逆向：先确定加载基址（可从向量表/分区头推断），再定位 `tcp_server_11111`、`ey_heartbeat_task_proc`、`carlink_ey_server.c` 对应函数，得到完整帧解析与状态机；
  - 搜索 FreeRTOS CLI/UART 命令表，可能找到调试命令（`wifi_connect` 等已有字符串）。

### 1.2 手机 App `base.apk.1`
以下类还没细看，能补全客户端状态机：
- `com.eryanet.ite.recorder.opengl.MyEglHelper`：JPEG/GL 画面处理、帧控制；
- `com.eryanet.ite.common.ScreenConstants`：`VideoType`、`SupportWidHeight`、`SupportCarAppId`（支持的分辨率/车型）；
- `com.eryanet.ite.inter.ClientFuncInter` / `RecorderDataSender`：投屏回调与发送接口；
- `com.eryanet.ite.socket.ServerDataHandler`：反向（车机→手机）消息解析；
- `com.eryanet.ite.navi.bean.uiBean.*`、`CarDataBean`：HUD/导航/车辆数据格式；
- `LinkFragment.handleJson`：全部 JSON 指令（`mirrorControl`、`light`、`weather`、`phone`、`resetWifi`、`funSwitch`、`teamVoice`…）。

### 1.3 GaugeUpdater APK
- UD3 刷机协议（`55 44 33` + 命令 2/3/4/5/6/7/8/9/10）、端口 18191；
- 对投屏协议帮助有限，但能确认仪表分区/升级方式（SOC UPDF + MCU HEX）。

### 1.4 仪表上的二维码（最省力的下一步）
固件里的 URL 模板：
```
%s?device=%s&ssid=%s&pwd=%s&name=%s&mac=%s&IP=%d.%d.%d.%d&port1=11111&port2=11113&key=%s&w=%d&h=%d
```
**用手机扫一下仪表上的配对二维码**，把完整 URL 发出来，就能直接得到：
- base URL / scheme；
- `device`、`key`、`w/h`；
- `port1/port2`（确认 11111/11113）；
- 甚至可能包含鉴权/激活参数。

---

## 2. 同生态的其他 App / 固件（横向对比）

| 资料 | 能提供什么 | 获取方式 |
|---|---|---|
| **EYLINK**（辽宁尔雅官方，iOS/Android） | 通用 Eryanet 客户端，可能更新/更完整；对比协议类与字符串 | App Store / `appstore.eryanet.com/eylink.html` |
| **CarAuto / CarAuto Global**（`com.eryanet.carauto` / `com.eryanet.global`） | Eryanet 官方车机互联 App，SDK 同源 | APKPure / Google Play |
| **MotoFUN**（`net.easyconn.motofun.wws`，Carbit/亿连） | 同平台另一品牌客户端；判断哪些协议是通用的、哪些是 Kove 定制 | APKPure / Google Play |
| **Wottan / Blimo / Kymco / YLQX / YLTP 固件** | 固件里的 QR 列表就包含这些品牌；同版本固件可 diff 协议差异 | 厂商/论坛/OTA |
| **carlink**（CarbitLink 开源实现） | PXC/ECP、10920/10930 架构参考；不是 EY，但可对照控制/触摸/心跳设计 | GitHub `ibrahimdawood/carlink` |
| **Carbit/亿连 SDK 文档**（华为开发者市场「亿连通道SDK」） | 能力/接口层面，无 wire protocol | 华为开发者市场 |

> 重点：**MotoFUN 和 EYLINK 的 APK** 最容易拿到，反编译后与 Kove App 对比，能快速确认协议版本差异、是否有新增帧类型/JSON 指令。

---

## 3. 动态实测（最直接，能一锤定音）

1. **真实抓包**：Mac 做 AP/代理，或 Android 上 PCAPdroid / root tcpdump，抓 11111/11113 的真实字节、时序、ACK/心跳；
2. **Frida hook 手机端**：`ClientSocket.sendMirrorBytes`、`makePackage`、`sendStartMirror`、`ClientDataHandler`，打印每帧与参数；
3. **假车机黑盒测试**：用已提供的 `fake_headunit.py` / `ble_headunit` 改端口、改 OK 参数，观察手机行为，反推状态机；
4. **仪表调试口**：固件含 FreeRTOS-Plus-CLI / `UARTCommandConsole`，若拆机找到调试串口，可能直接看到协议日志（风险高，需谨慎）；
5. **云端 OTA 多版本**：用 `/eota/v1/app/pkg/download` 拉不同 `pkgId` 的固件，diff 协议字符串。

---

## 4. 网络资料与关键词

- 华为开发者市场「亿连通道SDK」：能力列表（手机内容投屏、屏幕镜像、连接管理）；
- Carbit 官网 / EYLINK 帮助页；
- 车友论坛（凯越 800X/450 等）的投屏/刷机帖，可能包含二维码、IP、端口、固件包；
- GitHub / 搜索引擎关键词：
  - `carlink_ey_server`、`ECSDKImp`、`PXCService`、`sendConfig`、`ey_heartbeat`
  - `11111 11113 投屏`、`AA BB CC`、`Eryanet`、`易连 协议`
  - `MotoFUN OS`、`motofunos`、`EPXC`、`CarbitLink`

---

## 5. 建议的优先级

| 优先级 | 动作 | 成本 | 产出 |
|---|---|---|---|
| P0 | **扫仪表二维码**，把 URL 发出来 | 0 | base/key/端口/宽高，可能直接确认鉴权方式 |
| P1 | **抓一次真实 11111/11113 流量** | 半天 + Mac | 真实帧序列、ACK/心跳、参数协商，一锤定音 |
| P2 | 反编译 EYLINK / MotoFUN，对比 Kove App | 1–2 天 | 协议版本差异、新增指令、触摸路径 |
| P3 | Ghidra 逆 `update.bin` 接收端 | 1–2 周 | 完整帧解析/状态机，可写接收端或模拟器 |
| P4 | 多版本固件 diff | 视固件获取 | 协议演进、隐藏功能（如触摸） |

---

## 6. 边界

- 固件 stripped、无 ELF/符号，Ghidra 需要先解决加载基址与分区映射；
- 云端 OTA 需要登录 token 和仪表真实 `carAppId`；
- 抓包/调试仅限自有设备，注意不要外泄 token、MAC、key；
- 第三方 SDK 文档不公开，wire protocol 仍以实测为准。
