#!/usr/bin/env python3
"""凯越机车 App 轨迹导出（仅标准库）。

用法：
  export KOVE_USER=你的账号
  export KOVE_PASS=你的密码
  python3 fetch_kove_track.py --date 2026-11-28 --out ./track

说明：
  - 走凯越 App 的 openApi，登录后按 carVin 查询当天 subRoute，再逐个查询
    queryHistoryTrackDetail 的 listPoint；
  - 输出 CSV / GPX / GeoJSON / Leaflet HTML；提供 --amap-key 时额外输出高德 HTML；
  - 坐标默认按服务端返回（App 请求头 Gpscorrecttype:2，通常已是 GCJ-02），
    如确认服务端是 WGS84，用 --coord wgs84。
"""
from __future__ import annotations
import argparse, csv, datetime as dt, getpass, json, math, os, sys, uuid
from http.cookiejar import CookieJar
from urllib.parse import urlencode
from urllib.request import build_opener, HTTPCookieProcessor, Request
from urllib.error import HTTPError, URLError

APP_ID = "d5b74696bf054b57855bd6f1bf6306f7"
TENANT_ID = "848d7075ccc511efbc14005056a3698d"
DEFAULT_BASE = "http://125.122.33.184:8081"
HEADERS = {
    "appId": APP_ID,
    "tenantId": TENANT_ID,
    "Locale": "zh-CN",
    "Gpscorrecttype": "2",
    "User-Agent": "KoveTrackExporter/1.0",
}

class ApiError(RuntimeError):
    pass

def opener():
    cj = CookieJar()
    return build_opener(HTTPCookieProcessor(cj)), cj

def post(opener, base, path, data, form=False):
    headers = dict(HEADERS)
    if form:
        headers["Content-Type"] = "application/x-www-form-urlencoded"
        body = urlencode(data).encode()
    else:
        headers["Content-Type"] = "application/json"
        body = json.dumps(data, separators=(",", ":")).encode()
    req = Request(base + path, data=body, headers=headers, method="POST")
    try:
        with opener.open(req, timeout=20) as resp:
            raw = resp.read()
    except HTTPError as e:
        raise ApiError(f"{path}: HTTP {e.code} {e.reason}: {e.read()[:300]!r}") from e
    except URLError as e:
        raise ApiError(f"{path}: {e.reason}") from e
    try:
        return json.loads(raw)
    except Exception as e:
        raise ApiError(f"{path}: 非 JSON 响应 {raw[:300]!r}") from e

def data_list(obj):
    d = obj.get("data")
    if isinstance(d, list):
        return d
    if isinstance(d, dict):
        for k in ("list", "records", "rows", "content"):
            if isinstance(d.get(k), list):
                return d[k]
    return []

def login(opener, base, user, password):
    j = post(opener, base, "/openApi/user/pwd/login", {
        "username": user, "password": password, "clientId": uuid.uuid4().hex,
    })
    if str(j.get("code")) != "200":
        raise ApiError(f"登录失败: {j.get('code')} {j.get('msg') or j.get('message')}")
    return j

def cars(opener, base):
    for path, data, form in [
        ("/openApi/cars/getCarsByAppUser", {}, False),
        ("/openApi/cars/getCarsByAppUser", {}, True),
        ("/openApi/cars/queryAllCarByPage", {"pageNum": 1, "pageSize": 50}, False),
    ]:
        try:
            j = post(opener, base, path, data, form=form)
        except ApiError:
            continue
        rows = data_list(j)
        if rows:
            return rows
    raise ApiError("没拿到车辆列表；请手动指定 --vin")

def subroutes(opener, base, vin, day):
    start = f"{day} 00:00:00"; end = f"{day} 23:59:59"
    all_rows = []
    for page in range(1, 20):
        j = post(opener, base, "/openApi/subRoute/app/v2/queryListByPage", {
            "pageNum": page, "pageSize": 50, "vin": vin,
            "createStartTime": start, "createEndTime": end,
        })
        rows = data_list(j)
        if not rows:
            break
        all_rows.extend(rows)
        if len(rows) < 50:
            break
    out = []
    for row in all_rows:
        out.extend(row.get("subRouteList") or [])
    return out

def track(opener, base, vin, begin, end, zoom):
    j = post(opener, base, "/openApi/historytrack/queryHistoryTrackDetail", {
        "carVin": vin, "fromDateStr": begin, "toDateStr": end, "isZoomIn": zoom,
    }, form=True)
    if str(j.get("code")) != "200":
        raise ApiError(f"轨迹查询失败: {j.get('code')} {j.get('msg') or j.get('message')}")
    return (j.get("data") or {}).get("listPoint") or []

def num(v):
    try: return float(v)
    except Exception: return None

def norm_point(p):
    lat = num(p.get("lat") or p.get("latitude"))
    lng = num(p.get("lng") or p.get("lon") or p.get("longitude"))
    if lat is None or lng is None or abs(lat) > 90 or abs(lng) > 180:
        return None
    t = p.get("gpsTime") or p.get("time") or p.get("createTime") or p.get("reportTime") or ""
    return {
        "time": str(t), "lat": lat, "lng": lng,
        "speed": num(p.get("speed")), "maxSpeed": num(p.get("maxSpeed")),
        "altitude": num(p.get("altitude")), "direction": num(p.get("direction")),
    }

def out_of_china(lng, lat):
    return not (72.004 <= lng <= 137.8347 and 0.8293 <= lat <= 55.8271)

def _delta(lng, lat):
    a = 6378245.0; ee = 0.00669342162296594323
    dlat = -100.0 + 2.0*lng + 3.0*lat + 0.2*lat*lat + 0.1*lng*lat + 0.2*math.sqrt(abs(lng))
    dlat += (20.0*math.sin(6.0*lng*math.pi) + 20.0*math.sin(2.0*lng*math.pi))*2.0/3.0
    dlat += (20.0*math.sin(lat*math.pi) + 40.0*math.sin(lat/3.0*math.pi))*2.0/3.0
    dlat += (160.0*math.sin(lat/12.0*math.pi) + 320*math.sin(lat*math.pi/30.0))*2.0/3.0
    dlng = 300.0 + lng + 2.0*lat + 0.1*lng*lng + 0.1*lng*lat + 0.1*math.sqrt(abs(lng))
    dlng += (20.0*math.sin(6.0*lng*math.pi) + 20.0*math.sin(2.0*lng*math.pi))*2.0/3.0
    dlng += (20.0*math.sin(lng*math.pi) + 40.0*math.sin(lng/3.0*math.pi))*2.0/3.0
    dlng += (150.0*math.sin(lng/12.0*math.pi) + 300.0*math.sin(lng/30.0*math.pi))*2.0/3.0
    radlat = lat/180.0*math.pi; magic = math.sin(radlat); magic = 1 - ee*magic*magic
    sqrtmagic = math.sqrt(magic)
    dlat = (dlat*180.0)/((a*(1-ee))/(magic*sqrtmagic)*math.pi)
    dlng = (dlng*180.0)/(a/sqrtmagic*math.cos(radlat)*math.pi)
    return dlng, dlat

def wgs_to_gcj(lng, lat):
    if out_of_china(lng, lat): return lng, lat
    dlng, dlat = _delta(lng, lat)
    return lng+dlng, lat+dlat

def gcj_to_wgs(lng, lat):
    if out_of_china(lng, lat): return lng, lat
    wlng, wlat = lng, lat
    for _ in range(8):
        glng, glat = wgs_to_gcj(wlng, wlat)
        wlng -= glng - lng; wlat -= glat - lat
    return wlng, wlat

def fmt_time(s):
    s = str(s).strip()
    for f in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%dT%H:%M:%S", "%Y-%m-%d %H:%M"):
        try: return dt.datetime.strptime(s[:19], f).isoformat()
        except Exception: pass
    return s

def write_csv(path, pts, coord):
    with open(path, "w", newline="", encoding="utf-8-sig") as f:
        w = csv.writer(f)
        w.writerow(["time","lat","lng","gcj_lat","gcj_lng","wgs_lat","wgs_lng","speed","maxSpeed","altitude","direction"])
        for p in pts:
            if coord == "gcj":
                glng, glat = p["lng"], p["lat"]
                wlng, wlat = gcj_to_wgs(glng, glat)
            else:
                wlng, wlat = p["lng"], p["lat"]
                glng, glat = wgs_to_gcj(wlng, wlat)
            w.writerow([p["time"], f"{p['lat']:.7f}", f"{p['lng']:.7f}",
                        f"{glat:.7f}", f"{glng:.7f}", f"{wlat:.7f}", f"{wlng:.7f}",
                        p["speed"], p["maxSpeed"], p["altitude"], p["direction"]])

def write_gpx(path, pts, coord):
    def wgs(p):
        if coord == "gcj":
            lng, lat = gcj_to_wgs(p["lng"], p["lat"])
        else:
            lng, lat = p["lng"], p["lat"]
        return lat, lng
    with open(path, "w", encoding="utf-8") as f:
        f.write('<?xml version="1.0" encoding="UTF-8"?>\n<gpx version="1.1" creator="KoveTrackExporter" xmlns="http://www.topografix.com/GPX/1/1">\n<trk><name>Kove</name><trkseg>\n')
        for p in pts:
            lat, lng = wgs(p)
            f.write(f'<trkpt lat="{lat:.7f}" lon="{lng:.7f}">')
            if p["time"]: f.write(f'<time>{fmt_time(p["time"])}</time>')
            if p["speed"] is not None: f.write(f'<extensions><speed>{p["speed"]}</speed></extensions>')
            f.write('</trkpt>\n')
        f.write('</trkseg></trk></gpx>\n')

def write_geojson(path, pts, coord):
    coords = []
    for p in pts:
        if coord == "gcj":
            lng, lat = gcj_to_wgs(p["lng"], p["lat"])
        else:
            lng, lat = p["lng"], p["lat"]
        coords.append([lng, lat])
    obj = {"type":"FeatureCollection","features":[{"type":"Feature","properties":{},"geometry":{"type":"LineString","coordinates":coords}}]}
    with open(path, "w", encoding="utf-8") as f:
        json.dump(obj, f, ensure_ascii=False)

def write_leaflet(path, pts, coord, title):
    coords = []
    for p in pts:
        if coord == "gcj":
            lng, lat = gcj_to_wgs(p["lng"], p["lat"])
        else:
            lng, lat = p["lng"], p["lat"]
        coords.append([lat, lng])
    html = """<!doctype html><meta charset="utf-8"><title>%s</title>
<link rel="stylesheet" href="https://unpkg.com/leaflet@1.9.4/dist/leaflet.css">
<style>html,body,#m{height:100%%;margin:0}</style><div id="m"></div>
<script src="https://unpkg.com/leaflet@1.9.4/dist/leaflet.js"></script>
<script>
const pts=%s; const m=L.map('m').setView(pts[0]||[0,0],15);
L.tileLayer('https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png',{maxZoom:19,attribution:'© OpenStreetMap'}).addTo(m);
if(pts.length){L.polyline(pts,{color:'#1677ff',weight:5}).addTo(m);L.circleMarker(pts[0],{radius:7,color:'green'}).addTo(m);L.circleMarker(pts[pts.length-1],{radius:7,color:'red'}).addTo(m);m.fitBounds(pts,{padding:[20,20]});}
</script>""" % (title, json.dumps(coords))
    with open(path, "w", encoding="utf-8") as f: f.write(html)

def write_amap(path, pts, coord, key, title):
    coords = []
    for p in pts:
        if coord == "gcj":
            lng, lat = p["lng"], p["lat"]
        else:
            lng, lat = wgs_to_gcj(p["lng"], p["lat"])
        coords.append([lng, lat])
    js = json.dumps(coords)
    html = f"""<!doctype html><meta charset="utf-8"><title>{title}</title>
<style>html,body,#m{{height:100%;margin:0}}</style><div id="m"></div>
<script src="https://webapi.amap.com/maps?v=2.0&key={key}"></script>
<script>
const pts={js};
const map=new AMap.Map('m',{{zoom:15,center:pts[0]||[116.397,39.908]}});
if(pts.length){{const line=new AMap.Polyline({{path:pts,strokeColor:'#1677ff',strokeWeight:5}});map.add(line);map.setFitView([line]);}}
</script>"""
    with open(path, "w", encoding="utf-8") as f: f.write(html)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--date", default=dt.date.today().isoformat())
    ap.add_argument("--base", default=os.environ.get("KOVE_BASE", DEFAULT_BASE))
    ap.add_argument("--user", default=os.environ.get("KOVE_USER", ""))
    ap.add_argument("--password", default=os.environ.get("KOVE_PASS", ""))
    ap.add_argument("--vin", default=os.environ.get("KOVE_VIN", ""))
    ap.add_argument("--out", default="track")
    ap.add_argument("--coord", choices=["server","gcj","wgs84"], default="server")
    ap.add_argument("--zoom", type=int, default=0, help="isZoomIn，0=尽量全量")
    ap.add_argument("--amap-key", default=os.environ.get("AMAP_KEY", ""))
    args = ap.parse_args()

    user = args.user or input("凯越账号（手机/邮箱）: ").strip()
    password = args.password or getpass.getpass("密码: ")
    o, cj = opener()
    print("[1/4] 登录...")
    login(o, args.base, user, password)
    if cj:
        print("      cookie:", ", ".join(c.name for c in cj))
    vin = args.vin.strip()
    if not vin:
        print("[2/4] 读取车辆列表...")
        rows = cars(o, args.base)
        print("      车辆:", [(r.get("carVin") or r.get("vin"), r.get("carName") or r.get("nickName") or "") for r in rows[:10]])
        vin = (rows[0].get("carVin") or rows[0].get("vin") or "").strip()
        if not vin: raise SystemExit("没有 carVin，请用 --vin 指定")
    print("      VIN:", vin)
    print("[3/4] 查询当天行程...")
    subs = subroutes(o, args.base, vin, args.date)
    print(f"      行程数: {len(subs)}")
    raw = []
    if subs:
        for i, s in enumerate(subs, 1):
            begin = s.get("beginTimeStr") or s.get("beginTime")
            end = s.get("endTimeStr") or s.get("endTime")
            if not begin or not end: continue
            pts = track(o, args.base, vin, begin, end, args.zoom)
            print(f"      {i}/{len(subs)} {begin} → {end}: {len(pts)} 点")
            raw.extend(pts)
    else:
        begin = f"{args.date} 00:00:00"; end = f"{args.date} 23:59:59"
        raw = track(o, args.base, vin, begin, end, args.zoom)
        print(f"      整天查询: {len(raw)} 点")
    pts = [p for p in (norm_point(x) for x in raw) if p]
    # 去重 + 排序
    seen=set(); uniq=[]
    for p in pts:
        k=(p["time"], round(p["lat"],7), round(p["lng"],7))
        if k in seen: continue
        seen.add(k); uniq.append(p)
    uniq.sort(key=lambda p: str(p["time"]))
    if not uniq:
        raise SystemExit("没有轨迹点：确认车辆当天有行程、账号有权限，或加 --zoom 1 再试")
    outdir = args.out
    os.makedirs(outdir, exist_ok=True)
    stem = os.path.join(outdir, f"kove-{args.date}-{vin}")
    coord = "gcj" if args.coord in ("server","gcj") else "wgs"
    write_csv(stem+".csv", uniq, coord)
    write_gpx(stem+".gpx", uniq, coord)
    write_geojson(stem+".geojson", uniq, coord)
    write_leaflet(stem+".html", uniq, coord, f"Kove {args.date} {vin}")
    if args.amap_key:
        write_amap(stem+"-amap.html", uniq, coord, args.amap_key, f"Kove {args.date} {vin}")
    print(f"[4/4] 完成: {len(uniq)} 点")
    for ext in (".csv",".gpx",".geojson",".html",("-amap.html" if args.amap_key else None)):
        if ext: print("     ", stem+ext)
    print("坐标:", "GCJ-02（服务端）" if coord=="gcj" else "WGS84")
    print("提示: Leaflet HTML 用 WGS84；高德 HTML 用 GCJ-02。")

if __name__ == "__main__":
    try:
        main()
    except ApiError as e:
        print("错误:", e, file=sys.stderr); sys.exit(1)
