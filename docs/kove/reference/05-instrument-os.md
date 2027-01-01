# 参考 5：凯越仪表运行什么操作系统？是不是 Android？

> 结论：**不是 Android。** 真实仪表运行的是一套 **FreeRTOS 嵌入式实时系统 + AWTK GUI**，主控是**开阳电子（ArkMicro）AMT630HV100**（ARM Cortex-A5，约 600MHz，内置 DDR2，2D GPU + H.264 硬解）。
>
> 你手里的两个 Android APK（凯越机车 App、GaugeUpdater）都跑在**手机/工具侧**，不是仪表本身。

---

## 1. 直接证据（来自 `assets/update.bin`）

### 1.1 构建路径与符号

固件里保留了完整编译路径：

```
E:\shen_work\SCTC1009\X000\002_SOC\SCTC1009-002-00.00.20-AMT630HV100-20260723\amt630hv100-freertos\FreeRTOS\Source\tasks.c
...\FreeRTOS\Source\queue.c
...\FreeRTOS\Source\timers.c
...\FreeRTOS\Source\portable\MemMang\heap_4.c
...\FreeRTOS-Plus\FreeRTOS-Plus-TCP\BufferAllocation.c
...\FreeRTOS-Plus\FreeRTOS-FAT\ff_ioman.c
...\FreeRTOS-Plus\FreeRTOS-Plus-CLI\FreeRTOS_CLI.c
...\FreeRTOS-Plus\FreeRTOS-Plus-POSIX\...\FreeRTOS_POSIX_pthread_mutex.c
...\ArkmicroFiles\libcpu-amt630hv100\source\clock.c
...\lib\kernel\ota_update_link.c
...\app\carlink\EY\carlink_ey_server.c
```

这已经说明：**FreeRTOS + FreeRTOS-Plus（TCP/FAT/CLI/POSIX）+ lwIP**，CPU 移植层是 `libcpu-amt630hv100`。

### 1.2 GUI 与图形栈

- `assets/default/raw/styles/default.bin`、`raw/strings/zh_CN.bin`、`raw/ui/theme_ota.bin` 等 → **AWTK** 资源；
- 字符串里有 `AWTK Simulator`、`https://github.com/zlgopen/awtk`；
- GPU：`VIVANTE_GAL_OpenVG_Src_drv`、`libEGL`、`vg11` → **Vivante 2D/OpenVG**（AMT630HV100 内置 2D 引擎）。

### 1.3 网络 / 外设 / 解码

- `RTL871X`（Realtek Wi-Fi 驱动）、`dhcp_recv`、`tcp_server_11111_connected`（正好对应投屏的 11111 端口）；
- `MFC`、`JpegDec...`、`H264` → 硬件视频解码；
- `SNF`（SPI NAND Flash）、`dwc2_hsotg`（USB OTG）、`MMU is already enabled`。

### 1.4 没有 Android 运行时

- 固件里 **没有** `Dalvik`、`ART`、`zygote`、`bionic`、`init.rc`、`system/bin` 等 Android 标记；
- 唯一出现 “android” 的字符串是 Carbit 的日志：`need regist by android phone`——指的是**手机端**要注册，不是仪表跑 Android；
- `update.bin` 是 **UPDF 容器**（不是 APK），内部也没有 ext4/UBIFS/squashfs 文件系统，只有压缩的固件段。

---

## 2. 主控芯片：AMT630HV100（开阳电子 / ArkMicro）

公开资料：

- 32 位 **ARM Cortex-A5**，主频 500/600MHz；
- 内置 2D GPU（色度空间变换、旋转/镜像），H.264/JPEG/MJPEG 解码，最大 720p@30fps；
- 双显示层、TTL/LVDS/MIPI、内置 32M×16 DDR2、AES128 + eFuse、AEC-Q100 Grade 2；
- 典型应用就是**摩托车/汽车数字仪表**。

参考：
- [开阳电子 AMT630HV100 产品页](http://arkmicro.com.cn/productcenter/info.aspx?itemid=1221&lcid=20)
- [世强硬创规格页（Cortex-A5 / 2.5D 矢量加速 / H.264）](https://www.sekorm.com/product/544834051.html?pnId=544834051)
- [开阳电子 AMT630H/630HV100 介绍](https://www.sekorm.com/ai/news/555588741.html)
- 一份外包需求也明确写了同类方案：`AMT630HV100-ARM Cortex-A5 ~600MHz + Vivante 2D/OpenVG，FreeRTOS + AWTK V1.7`，功能含手机互联/蓝牙/WiFi/摄像头——与固件完全对得上。

---

## 3. 仪表系统栈（推断）

```
┌──────────────────────────────────────────────┐
│ AWTK GUI（仪表界面、菜单、OTA/主题资源）      │
│ Carbit / EY SDK（carlink_ey_server.c）        │
│   · 投屏接收（H.264/JPEG，TCP 11111）          │
│   · OTA（FTP from phone、update.bin 升级）     │
│   · 蓝牙/Wi-Fi 配网、车辆信息                  │
├──────────────────────────────────────────────┤
│ FreeRTOS + FreeRTOS-Plus-TCP/FAT/CLI/POSIX    │
│ lwIP、RTL871X Wi-Fi、USB dwc2、SNF NAND        │
├──────────────────────────────────────────────┤
│ AMT630HV100：Cortex-A5 + 2D GPU + MFC 解码     │
│ 外置 MCU：SS805A（GaugeUpdater 里的 .hex）      │
└──────────────────────────────────────────────┘
```

---

## 4. 对开发/改装的含义

1. **不能装 Android 应用**：仪表没有 Android 运行时，也没有正常途径的 ADB；你无法把 APK 装到仪表上。
2. **二次开发门槛高**：需要开阳电子的 FreeRTOS SDK + AWTK + Carbit/EY 的 C SDK，工具链和文档基本只对车厂/Tier1 开放。
3. **CarPlay/投屏是 C SDK 实现的**：用的是 Carbit/EY 私有协议（TCP 11111 + `AA BB CC`/`EY` 帧），不是 Android 的 MediaProjection/MediaCodec。我们之前分析的 Java 代码只是**手机侧**。
4. **升级包不是 APK**：SOC 是 UPDF（`update.bin`），MCU 是 Intel HEX（`SS805A.hex`）；`GaugeUpdater` 只是 Android 侧的“推包工具”，通过 TCP 18191 把固件推给仪表。
5. 固件里带 **FreeRTOS-Plus-CLI / UARTCommandConsole**，理论上可能存在 UART 调试控制台（未验证，需要拆机找调试口）。

---

## 5. 待确认项

- 高配车型若有第二块屏/导航模块，可能另有处理器；但就这套 `update.bin` 而言，是单颗 AMT630HV100 跑 FreeRTOS。
- 外置 MCU `SS805A` 的具体型号/厂商未确认（Intel HEX 固件，负责电源/背光/CAN 等实时控制的可能性较大）。
- 以上为固件静态分析 + 公开芯片资料，未拆机实测；如需 100% 确认，可拆开仪表看主控丝印（AMT630HV100 / ArkMicro）与 Flash 型号。
