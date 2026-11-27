# 参考 4：车机（仪表）固件下载地址分析

> 对象：
> - `GaugeUpdater-3.5.0-09232054_x000.apk.1.1.1`（33MB，包名 `com.example.gaugeupdater` v3.5.0）
> - `base.apk.1`（凯越机车 App `com.kove.motor` v1.1.7）
>
> 结论先说：
> 1. **GaugeUpdater 这个 APK 本身不联网下载固件**——它把内置的 `assets/update.bin` 通过局域网 TCP 推给仪表；
> 2. **真正"从网站下载固件"的是凯越 App 的「仪表升级」**，接口是：
>    - 检查：`POST https://cloud.eryanet.com/eota/v1/app/check/version`
>    - 下载：`POST https://cloud.eryanet.com/eota/v1/app/pkg/download`
> 3. 这是**带登录态的 POST 接口**，不是静态 `.bin` 直链；`pkgId` 由检查接口返回。

---

## 1. GaugeUpdater 是什么

静态分析（jadx）结果：

- 包名 `com.example.gaugeupdater`，版本 3.5.0，`debuggable=true`，minSdk 21 / targetSdk 28；
- 只有一个 Activity 体系（Splash / Main / Main_plus / Settings / Scrolling），**没有 Service/Receiver**；
- 资源与代码里**没有任何 HTTP 客户端或 URL**（只有 `INTERNET` 权限，实际未使用）；
- 核心逻辑在 `MainActivity_plus` + `presenter/SocketPresenter`：

```
assets/update.bin   (36MB, OS 固件，MD5 be0b7d3f7fa3a8a70fb0df92cf0f2705)
assets/SS805A.hex   (381KB, MCU 固件)
assets/MD5.txt      ("be0b... update.bin")
```

流程：

1. 启动后开 **TCP 18191**（OkSocket Server）；
2. 仪表作为客户端连上来；
3. 选择 MD5/MCU/OS → 点"下载"（实际是**下发/推送**）→ 读 assets → 按 UD3 协议分块发给仪表；
4. 协议头：`55 44 33`（"UD3"）+ 2 字节长度 + 1 字节命令；命令：`2` 开始 MCU、`3` 开始 OS、`4/5` 请求版本、`6` 取消、`7` 开始 IVI 升级、`8/9` MD5 状态、`10` 配置/料号。

所以：**这个 APK 里的固件是随包内置的，升级时不访问网站。**

## 2. 真正的固件下载：凯越 App「仪表升级」

代码位置：`com.eryanet.ite.carota.CarOtaActivity`、`com.eryanet.ite.update.car.CarUpgrade`、`com.eryanet.ite.http.EryanetApiService`。

### 2.1 接口

| 用途 | 方法 | URL |
|---|---|---|
| 检查新版本 | POST | `https://cloud.eryanet.com/eota/v1/app/check/version` |
| 下载固件包 | POST | `https://cloud.eryanet.com/eota/v1/app/pkg/download` |

### 2.2 请求

`Content-Type: application/json`，另有固定头（来自 `ApiHelper`）：

```
appId: 57f171c0f816d61046ef7bb5a00aab97
platform: android
platformVersion: <系统版本>
appVersion: <凯越 App 版本>
UUID: <设备 UUID>
userId: 100000
Authorization: <登录 token>        # 有登录态时
```

检查请求体（`getCheckUpgrade`）：

```json
{
  "tuid": "<仪表 BLE MAC>",
  "provinceCode": "",
  "province": "",
  "cityCode": "",
  "city": "",
  "version": "<当前仪表版本>",
  "config": "<车型/配置标识 mode>",
  "carAppId": "<仪表车型 AppId>"
}
```

检查响应（`UpgradeBean`）：`statusCode`、`data{ pkgId, version, md5, size, log, preview, type, releaseTime }`。

下载请求体（`downloadCar`）在上面的基础上加 `pkgId`：

```json
{
  "tuid": "<MAC>",
  "provinceCode": "", "province": "",
  "cityCode": "", "city": "",
  "version": "<仪表版本>",
  "config": "<mode>",
  "carAppId": "<carAppId>",
  "pkgId": 12345
}
```

响应是**二进制流**（`@Streaming`），App 直接写入文件：

```
<BLE MAC>_<activeKey>_<carAppId>_ota
```

随后校验 `md5`，再通过 **TCP 11112** 把包推给仪表（`CarUpgradeManager`），由仪表侧升级。

### 2.3 所以"下载地址"是什么

- 严格说没有 `https://.../xxx.bin` 这样的静态地址；
- 固件是通过 `POST https://cloud.eryanet.com/eota/v1/app/pkg/download` 按 `pkgId` 取回的二进制；
- 想拿到文件，需要**登录 token + 正确的 carAppId/version/mode**（来自仪表 BLE 信息），或者直接抓 App 的这次请求。

## 3. 固件镜像里的 URL 辨析（重要）

对 `assets/update.bin`（UPDF 固件，SigmaStar AMT630HV100 + AWTK + Carbit/EY SDK）做字符串分析，只发现这些外部 URL：

| URL | 实际用途 |
|---|---|
| `http://125.122.33.184:8081/kove/` | **凯越 App 下载落地页**（301 到 `/kove/`，页面只链到应用宝/App Store），不是固件 |
| `http://www.carbit.com.cn/down6/646/647/_motofunos` 等 | Carbit 各品牌 **App 下载页**（页面再跳 `otacdn.carbit.cn` 的签名 APK），不是固件 |
| `http://www.carbit.com.cn/downsdk/...`、`down5/...` | 同上，SDK/App 下载页 |

固件里的升级逻辑是 **Carbit OTA over FTP**（`OTAManager`、`openFtpService`、`sendOTADownloadFromRemote`），由手机侧把包通过 FTP 推给仪表，不访问网站。

> 因此：**在 GaugeUpdater APK 和固件镜像里都找不到"固件直链"**。直链本质是 `cloud.eryanet.com` 的 OTA 接口。

## 4. 如何拿到实际固件文件

### 方法 A：抓凯越 App 的 OTA 请求（推荐）

1. Mac 起 mitmproxy（或 Charles/Proxyman），手机 Wi-Fi 代理指向 Mac，安装并信任 CA；
2. 手机连仪表 → 凯越 App → 「仪表升级」→ 检查更新 → 点下载；
3. 在 mitmproxy 里过滤 `cloud.eryanet.com`：
   - `POST /eota/v1/app/check/version` 的响应里有 `pkgId`、`md5`、`size`；
   - `POST /eota/v1/app/pkg/download` 的响应体就是固件，直接 Save body 即可；
4. 校验：`md5` 应与检查响应里的 `md5` 一致；文件名通常是 `<MAC>_<activeKey>_<carAppId>_ota`。

> 若 App 做了证书校验导致抓不到，可改用 Frida hook `CarUpgrade.downloadCar` 打印请求体/响应，或直接读 App 私有目录下的 `*_ota` 文件（需 root）。

### 方法 B：重放接口

拿到 token 和参数后：

```bash
curl -X POST 'https://cloud.eryanet.com/eota/v1/app/pkg/download' \
  -H 'Content-Type: application/json' \
  -H 'appId: 57f171c0f816d61046ef7bb5a00aab97' \
  -H 'platform: android' \
  -H 'Authorization: <token>' \
  -d '{"tuid":"<MAC>","provinceCode":"","province":"","cityCode":"","city":"","version":"<版本>","config":"<mode>","carAppId":"<carAppId>","pkgId":<pkgId>}' \
  -o firmware.bin
```

### 方法 C：先用 GaugeUpdater 的内置包做样本

`assets/update.bin` 可直接从 APK 解出：

```bash
unzip -p GaugeUpdater-3.5.0-09232054_x000.apk.1.1.1 assets/update.bin > update.bin
md5 update.bin   # be0b7d3f7fa3a8a70fb0df92cf0f2705
```

如果云端包的 MD5 与它一致，说明是同一版本；不一致则是更新版本，可用来对比版本差异。

## 5. 版本线索

固件内的构建路径：

```
E:\shen_work\SCTC1009\X000\002_SOC\SCTC1009-002-00.00.20-AMT630HV100-20260723
```

即：`SCTC1009-002-00.00.20`，AMT630HV100 平台，构建日期 2026-07-23。
检查接口里的 `version` / `config` 应填仪表当前上报的版本与配置（来自 BLE `aaa7` 车辆信息 / `CarUpgrade.getVersion()` / `getMode()`）。

## 6. 注意

- 以上接口来自静态分析，未实机调用；参数需与仪表真实 BLE 信息匹配，否则检查接口可能返回无更新；
- OTA 包可能有签名/MD5 校验，修改后无法通过；
- 抓包会包含登录 token，注意不要外泄；
- 仅用于自有设备的维修/研究，不要用于绕过授权或分发厂商固件。
