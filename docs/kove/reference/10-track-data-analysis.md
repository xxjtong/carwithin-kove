# 参考 10：凯越机车 App 轨迹数据获取分析

> 分析对象：`com.kove.motor`（凯越机车 App，UniApp）
> 目标：获取机车当天全部轨迹点，导出为 CSV/GPX/GeoJSON/HTML，在高德或第三方地图里生成每日轨迹图
> 结论日期：2026-11-28

---

## 1. 结论

1. **App 本地不保存完整轨迹点**：轨迹是「按需从云端拉取」，页面只把 `listPoint` 放在内存里显示，没有本地轨迹数据库。
2. **可以本地获取**：App 的 `openApi` 提供登录、车辆列表、行程列表、历史轨迹明细接口；用账号登录后即可拿到当天全部 `listPoint`。
3. **不需要 root/越狱**：直接调用 API 即可；如果不想登录，也可以从已登录 App 的存储里取 `SHIRO_SESSION_ID` Cookie 复用（Android 需 root/备份）。
4. **轨迹点来自车机/终端上传**：接口参数是 `carVin`、`terminalId`，说明点位由车机侧上传到车联网平台，不是手机 GPS 现采。
5. **高德使用 GCJ-02**：App 请求头 `Gpscorrecttype: 2`，服务端很可能已返回 GCJ-02 坐标；脚本同时导出 WGS84/GCJ-02 两套坐标，需用地图实测校验。

---

## 2. App 里的轨迹入口

UniApp 页面（`app-service.js` / `app-config.js`）：

| 页面 | 作用 |
|---|---|
| `pages/home/userCar/userCar` | 车辆首页，显示今日里程、今日行程 |
| `pages/home/userCar/pastTrip` | 历史行程列表 |
| `pages/home/userCar/historyCourse` | 历史轨迹/月度统计 |
| `pages/baseInfo/itineraryDetails/itineraryDetails` | 单次行程详情：地图、轨迹回放、速度曲线 |
| `pages/home/userCar/vehicleLocalization` | 车辆当前位置 |

`itineraryDetails` 的核心逻辑：

```js
request({
  url: "/openApi/historytrack/queryHistoryTrackDetail",
  data: {
    carVin: this.carVin,
    fromDateStr: this.fenceData.beginTimeStr,
    toDateStr: this.fenceData.endTimeStr,
    isZoomIn: 1
  },
  method: "POST_FORM"
}).then(res => {
  res.data.listPoint.reverse().map(p => ({
    ...p,
    speed: Number(p.speed),
    latitude: Number(p.lat),
    longitude: Number(p.lng)
  }))
})
```

页面把 `listPoint` 转成地图点/线，只存在内存，没有写入 SQLite/文件。

---

## 3. 数据流

```
机车/仪表 GPS
   │ 上传
   ▼
车联网平台（openApi）
   │  登录后按 carVin / 时间段查询
   ▼
凯越 App（UniApp）
   │  listPoint（lat/lng/speed/...）
   ▼
页面地图/轨迹回放（内存）
```

所以：**只要平台有数据，手机是否连过车机都不影响查询**。

---

## 4. API 明细

### 4.1 基础地址

| 环境 | 地址 |
|---|---|
| 生产 | `http://125.122.33.184:8081` |
| 测试 | `http://202.96.122.219:28081` |

> 注意：生产环境是 **HTTP 明文**，登录密码和 Cookie 在网络上可见；请在可信网络使用。

### 4.2 公共请求头

```http
appId: d5b74696bf054b57855bd6f1bf6306f7
tenantId: 848d7075ccc511efbc14005056a3698d
Locale: zh-CN
Gpscorrecttype: 2
Content-Type: application/json 或 application/x-www-form-urlencoded
```

登录成功后服务端下发 Cookie：

```
SHIRO_SESSION_ID=...
```

后续请求带这个 Cookie。

### 4.3 登录

```
POST /openApi/user/pwd/login
Content-Type: application/json

{
  "username": "手机号/邮箱",
  "password": "密码",
  "clientId": "随机 UUID"
}
```

响应 `code=200`，并 `Set-Cookie: SHIRO_SESSION_ID=...`。

### 4.4 车辆列表

```
POST /openApi/cars/getCarsByAppUser
```

响应 `data` 为车辆数组，字段含 `carVin` / `vin`、`carName` 等。
脚本会兼容 `data.list` / `data.records` 等包装。

### 4.5 当天行程列表

```
POST /openApi/subRoute/app/v2/queryListByPage
Content-Type: application/json

{
  "pageNum": 1,
  "pageSize": 50,
  "vin": "<carVin>",
  "createStartTime": "2026-11-28 00:00:00",
  "createEndTime":   "2026-11-28 23:59:59"
}
```

响应：

```
data.list[].subRouteList[] = {
  beginTimeStr, endTimeStr, subRouteMileage,
  avgSpeedStr, maxSpeed, isDone, ...
}
```

一个 `subRoute` 就是一段行程；一天可能有多段。

### 4.6 轨迹点明细

```
POST /openApi/historytrack/queryHistoryTrackDetail
Content-Type: application/x-www-form-urlencoded

carVin=<carVin>
fromDateStr=2026-11-28 10:00:00
toDateStr=2026-11-28 11:30:00
isZoomIn=0
```

响应：

```
{
  "code": 200,
  "data": {
    "listPoint": [
      { "lat": "...", "lng": "...", "speed": "...", "maxSpeed": "...",
        "maxSpeedFlag": true, "gpsTime": "...", "direction": "...", "altitude": "..." }
    ]
  }
}
```

- `isZoomIn=1` 是地图缩放时的抽样；要全量建议 `0`，脚本默认 0，可用 `--zoom 1` 对比。
- 未登录返回：

```json
{"code":401,"data":null,"message":"会话数据失效，请重新登录","msg":"ok"}
```

### 4.7 其他相关接口

| 接口 | 用途 |
|---|---|
| `/openApi/subRoute/app/queryTodayRouteNumAndMileage` | 今日行程数/里程 |
| `/openApi/subRoute/app/v1/queryRouteStat` | 单段统计 |
| `/openApi/subRoute/app/v2/queryRouteStatList` | 日统计列表 |
| `/openApi/converge/getRecentlyDataByVins` | 最近定位/状态 |
| `/openApi/converge/getRecentlyGpsStatusAndTerParams` | GPS 状态/终端参数 |

---

## 5. 本地能否直接拿到轨迹？

### 5.1 App 本地

- 轨迹点只存在页面内存，**没有本地数据库/文件**；
- UniApp 本地存储里主要是登录 Cookie、`carVin`、用户信息；
- 因此“离线打开 App 看历史轨迹”通常也要联网拉取。

### 5.2 三种获取方式

| 方式 | 难度 | 说明 |
|---|---|---|
| **账号登录 API（推荐）** | 低 | 脚本用账号密码登录，直接查当天行程+点位 |
| 复用 App Cookie | 中 | 从已登录 Android 的存储/备份取 `SHIRO_SESSION_ID`，传给脚本；需 root 或可备份 |
| 抓包 | 中高 | 生产是 HTTP，可抓；但需要 MITM/热点，且会暴露密码/Cookie |

> 不建议把 Cookie/密码写进脚本或发到群里；脚本只从环境变量/交互输入读取。

---

## 6. 坐标系统与高德

- App 请求头 `Gpscorrecttype: 2`，通常表示服务端已做 GCJ-02 纠偏；
- 页面把 `lat/lng` 直接交给高德地图组件，说明大概率是 **GCJ-02**；
- 但不同接口/终端可能返回 WGS84，必须用地图实测校验：
  - 在高德 HTML 里看轨迹是否贴合道路；
  - 若整体偏移 100–700 米，说明是 WGS84，需要转换。
- 脚本 `--coord server`（默认）按 GCJ-02 处理；
  - `--coord wgs84` 按 WGS84 处理，输出时转 GCJ-02 给高德；
  - CSV 同时给出 `lat/lng`、`gcj_lat/lng`、`wgs_lat/lng`，方便核对。

---

## 7. 导出脚本

文件：[工具/fetch_kove_track.py](../工具/fetch_kove_track.py)

### 用法

```bash
export KOVE_USER='你的凯越账号'
export KOVE_PASS='你的密码'
python3 工具/fetch_kove_track.py --date 2026-11-28 --out ./track
```

可选：

```bash
# 指定车辆
python3 工具/fetch_kove_track.py --date 2026-11-28 --vin <carVin> --out ./track

# 服务端坐标确认是 WGS84
python3 工具/fetch_kove_track.py --date 2026-11-28 --coord wgs84 --out ./track

# 生成高德 HTML（需要高德 JS API key）
python3 工具/fetch_kove_track.py --date 2026-11-28 --amap-key <你的key> --out ./track
```

### 输出

```
track/kove-2026-11-28-<VIN>.csv
track/kove-2026-11-28-<VIN>.gpx
track/kove-2026-11-28-<VIN>.geojson
track/kove-2026-11-28-<VIN>.html          # Leaflet/OSM，无需 key
track/kove-2026-11-28-<VIN>-amap.html     # 高德 JS API，需要 key
```

- CSV：时间、原始坐标、GCJ-02、WGS84、速度、海拔、方向；
- GPX：WGS84，可导入 OsmAnd、Google Earth、Garmin 等；
- GeoJSON：GIS/地图工具；
- Leaflet HTML：手机/电脑浏览器直接打开；
- 高德 HTML：需要高德 JS API key，打开后显示轨迹线。

### 高德 App 的限制

高德 App **不直接导入 GPX**。可选：

1. 用脚本生成的 `-amap.html` 在浏览器打开（最直接）；
2. 用高德开放平台 JS API 自己部署一个页面；
3. 把 GPX 导入 OsmAnd / Google My Maps / Garmin，再截图或导出；
4. 高德“足迹/路书”类功能是否支持导入，取决于版本，不能保证。

---

## 8. 限制与风险

- 需要**有效账号**且车辆已绑定；不同账号权限不同；
- 接口是厂商私有 API，可能随 App 版本变化；
- 生产环境 HTTP 明文，**密码/Cookie 可能被同一网络的人看到**；
- `listPoint` 可能被服务端抽样/限流；`isZoomIn` 语义需实测；
- 轨迹数据涉及位置隐私，导出文件不要公开分享；
- 账号/Cookie 不要写进仓库、脚本或聊天记录。

---

## 9. 建议

1. 先用脚本查 **今天** 的行程，确认 `subRouteList` 和 `listPoint` 字段；
2. 用 `--zoom 0` 与 `--zoom 1` 各跑一次，比较点数，确定哪个是全量；
3. 打开 Leaflet HTML 看轨迹是否贴合道路，判断坐标系统；
4. 确认后固定 `--coord`，再用高德 HTML 或 GPX 导入生成每日轨迹图；
5. 如需长期自动化，把账号密码放系统钥匙串/环境变量，不要硬编码。

---

## 10. 证据

- 无凭据 API 探测：`queryHistoryTrackDetail` 返回 `{"code":401,"message":"会话数据失效，请重新登录"}`，证明接口存在且需要登录；
- App 代码位置：`app-service.js` 的 `itineraryDetails` / `queryHistoryTrackDetail` / `getSubRoute`；
- 生产 base：`http://125.122.33.184:8081`；测试 base：`http://202.96.122.219:28081`。
