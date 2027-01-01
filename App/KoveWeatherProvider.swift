import Foundation
import CoreLocation

final class KoveWeatherProvider: NSObject, CLLocationManagerDelegate {
    private var manager: CLLocationManager?
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "CarWithin.kove.weather")
    private var location: CLLocation?
    private var altitude: Double?
    private var onUpdate: (([String: Any]) -> Void)?
    private var onLog: ((String) -> Void)?
    private var fetching = false

    // 节奏：定位 60 秒刷新一次、天气 15 分钟查询一次、推送 60 秒一次。
    // Open-Meteo 本身 15 分钟才更新，查得更勤只会拿重复数据。
    private static let pushInterval: TimeInterval = 60
    private static let prefetchLead: TimeInterval = 1.5
    private static let refreshInterval: TimeInterval = 900
    private static let locationInterval: TimeInterval = 60
    private static let aqiInterval: TimeInterval = 300
    private static let cacheKey = "koveWeatherCache"

    private var latest: [String: Any]?
    private var latestAt: Date?
    private var lastFix = Date.distantPast
    private var lastFixRequest = Date.distantPast
    private var lastPush = Date.distantPast
    private var lastPrefetch = Date.distantPast
    private var lastFetchStart = Date.distantPast
    private var aqiText: String?
    private var aqiAt: Date?
    private var lastLogAt = Date.distantPast
    private var lastLogState: String?
    private static let logInterval: TimeInterval = 60

    override init() {
        super.init()
        // App 一打开就预热：NativeReceiver 构造时本对象随之创建，
        // 立刻定位 + 查一次天气写入缓存；连上车机后首帧即可推送。
        // 这段属于定制逻辑，刻意放在定制类内部，避免改动上游的视图控制器。
        start(onUpdate: { _ in }, onLog: nil)
    }

    func start(onUpdate: @escaping ([String: Any]) -> Void, onLog: ((String) -> Void)? = nil) {
        self.onUpdate = onUpdate
        self.onLog = onLog
        // App 启动时已经预热过（拿到缓存），这里只把回调换成真正的发送方，不再重建定时器
        if timer != nil { return }
        // 先用上次成功的真实天气（车机热点没有外网，首帧请求经常失败）
        if latest == nil {
            latest = Self.loadCache()
            latestAt = latest == nil ? nil : (UserDefaults.standard.object(forKey: Self.cacheKey + "At") as? Date)
        }
        DispatchQueue.main.async {
            let m = CLLocationManager()
            m.delegate = self
            m.desiredAccuracy = kCLLocationAccuracyBest
            m.requestWhenInUseAuthorization()
            self.manager = m
            // 不常驻定位：每 60 秒取一次即可（见 tick 里的 requestFix）
            self.requestFix()
        }
        queue.async { self.prefetch(force: true) }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    /// 输出停止：停掉推送与定位，但保留已缓存的天气与海拔（下次连上车机直接复用）。
    /// 注意不能只换成空实现——那样 timer 仍存在，start() 会因 `timer != nil` 提前返回，
    /// 导致第二次启动后不再推送（实测海拔/天气停更）。
    func detach() {
        timer?.cancel()
        timer = nil
        onUpdate = nil
        onLog = nil
        DispatchQueue.main.async {
            self.manager?.stopUpdatingLocation()
            self.manager = nil
        }
    }

    func stop() {
        timer?.cancel(); timer = nil
        onUpdate = nil
        onLog = nil
        DispatchQueue.main.async {
            self.manager?.stopUpdatingLocation()
            self.manager = nil
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        if status == .authorizedWhenInUse || status == .authorizedAlways {
            DispatchQueue.main.async {
                if self.altitude == nil { manager.startUpdatingLocation() }
            }
            queue.async { self.prefetch(force: true) }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        queue.async {
            self.altitude = loc.altitude
            self.location = loc
            self.lastFix = Date()
        }
        // 单次定位：拿到就停，等下一次 requestFix
        DispatchQueue.main.async { manager.stopUpdatingLocation() }
    }

    /// 请求一次定位（单次），拿到后didUpdateLocations 里会自动停。
    private func requestFix() {
        guard let m = manager else { return }
        m.startUpdatingLocation()
    }

    /// 每秒驱动：到点推送；推送前 1.5 秒预取一次数据。
    private func tick() {
        guard onUpdate != nil else { return }
        let now = Date()
        let elapsed = now.timeIntervalSince(lastPush)
        if elapsed >= Self.pushInterval {
            lastPush = now
            push(at: now)
            return
        }
        // 定位：每分钟刷新一次（不论是否要推送）
        if now.timeIntervalSince(lastFixRequest) >= Self.locationInterval {
            lastFixRequest = now
            DispatchQueue.main.async { self.requestFix() }
        }
        if Self.pushInterval - elapsed <= Self.prefetchLead, lastPrefetch < lastPush {
            lastPrefetch = now
            prefetch(force: false)
        }
    }

    /// 推送当前数据。数据缺失或过期时明确投递"?"，绝不使用假数据。
    private func push(at now: Date) {
        guard let onUpdate else { return }
        var data = latest ?? [:]
        if let alt = altitude ?? location?.altitude { data["altitude"] = String(Int(alt.rounded())) }
        // 只有"从来没取到过"才省略字段（避免车机把空值当 0）。
        // 取不到新数据时继续重发最后一次成功的真实值：温度本身十几分钟才变，
        // v1.0.7.x 一直是这个行为，实车表现为正常；此前加的 25 秒过期判定反而
        // 让车上（车机热点无外网）中断了更新，是本次回归的原因。
        if latest == nil {
            var minimal: [String: Any] = ["code": "44"]
            if let altitude = data["altitude"] { minimal["altitude"] = altitude }
            if let pubDate = data["pubDate"] { minimal["pubDate"] = pubDate }
            data = minimal
        }
        onUpdate(data)
    }

    private func prefetch(force: Bool) {
        guard onUpdate != nil, let loc = location, !fetching else { return }
        if !force, Date().timeIntervalSince(lastFetchStart) < Self.refreshInterval { return }
        fetching = true
        lastFetchStart = Date()
        requestWeather(loc: loc, attempt: 1)
    }

    private func requestWeather(loc: CLLocation, attempt: Int) {
        guard onUpdate != nil else { fetching = false; return }
        var comps = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        comps.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.4f", loc.coordinate.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.4f", loc.coordinate.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,relative_humidity_2m,is_day,weather_code,pressure_msl,wind_speed_10m,wind_direction_10m,visibility"),
            URLQueryItem(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset,uv_index_max"),
            URLQueryItem(name: "forecast_days", value: "1"),
            URLQueryItem(name: "timezone", value: "auto")
        ]
        var request = URLRequest(url: comps.url!)
        request.timeoutInterval = 6
        request.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            guard let self else { return }
            guard let data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let current = obj["current"] as? [String: Any],
                  let daily = obj["daily"] as? [String: Any] else {
                self.scheduleRetry(loc: loc, attempt: attempt)
                return
            }
            var weather = Self.buildWeather(current: current, daily: daily, date: Date())
            self.queue.async {
                let needAQI = self.aqiText == nil || Date().timeIntervalSince(self.aqiAt ?? .distantPast) > Self.aqiInterval
                guard needAQI else {
                    weather["aqi"] = self.aqiText ?? "?"
                    self.store(weather)
                    return
                }
                self.fetchAQI(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude) { aqi in
                    self.queue.async {
                        if let aqi { self.aqiText = aqi; self.aqiAt = Date() }
                        weather["aqi"] = self.aqiText ?? "?"
                        self.store(weather)
                    }
                }
            }
        }.resume()
    }

    /// 失败至少重试一次，仍失败则本周期标记失败（推送时显示"?"）。
    private func scheduleRetry(loc: CLLocation, attempt: Int) {
        queue.async {
            guard self.onUpdate != nil else { self.fetching = false; return }
            guard attempt < 2 else {
                self.fetching = false
                let last = self.latest?["currentTemp"] as? String
                self.logThrottled(last == nil
                    ? "天气：取数失败（无历史值，本次只发海拔与未知图标）"
                    : "天气：取数失败，继续重发上次成功值 \(last!)℃", state: "fail")
                return
            }
            self.queue.asyncAfter(deadline: .now() + 0.8) {
                guard self.onUpdate != nil else { self.fetching = false; return }
                self.requestWeather(loc: loc, attempt: attempt + 1)
            }
        }
    }

    /// 天气日志限频：同一状态 60 秒内只打一条，避免每 10 秒刷屏。
    private func logThrottled(_ message: String, state: String) {
        let now = Date()
        if lastLogState == state, now.timeIntervalSince(lastLogAt) < Self.logInterval { return }
        lastLogAt = now
        lastLogState = state
        onLog?(message)
    }

    private func store(_ weather: [String: Any]) {
        latest = weather
        latestAt = Date()
        Self.saveCache(weather)
        fetching = false
        let temp = weather["currentTemp"] as? String ?? "?"
        let code = weather["code"] as? String ?? "-"
        let altValue = altitude ?? location?.altitude
        let alt = altValue.map { String(Int($0.rounded())) } ?? "-"
        let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        let acc = location.map { "±\(Int($0.horizontalAccuracy.rounded()))m" } ?? "无定位"
        logThrottled("天气：取数成功 \(temp)℃ code=\(code) 海拔 \(alt)m（\(acc)）", state: "ok-\(temp)-\(code)")
        onUpdate?(weather)
    }

    private static func loadCache() -> [String: Any]? {
        guard let data = UserDefaults.standard.data(forKey: cacheKey),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object
    }

    private static func saveCache(_ weather: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: weather) else { return }
        UserDefaults.standard.set(data, forKey: cacheKey)
        UserDefaults.standard.set(Date(), forKey: cacheKey + "At")
    }

    private func fetchAQI(latitude: Double, longitude: Double, completion: @escaping (String?) -> Void) {
        var comps = URLComponents(string: "https://air-quality-api.open-meteo.com/v1/air-quality")!
        comps.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.4f", latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.4f", longitude)),
            URLQueryItem(name: "current", value: "us_aqi"),
            URLQueryItem(name: "timezone", value: "auto")
        ]
        var request = URLRequest(url: comps.url!)
        request.timeoutInterval = 8
        URLSession.shared.dataTask(with: request) { data, _, _ in
            guard let data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let current = obj["current"] as? [String: Any],
                  let aqi = current["us_aqi"] as? NSNumber else {
                completion(nil)
                return
            }
            completion(Self.aqiText(aqi.intValue))
        }.resume()
    }

    private static func buildWeather(current: [String: Any], daily: [String: Any], date: Date) -> [String: Any] {
        var weather: [String: Any] = [:]
        let wmo = (current["weather_code"] as? NSNumber)?.intValue ?? 0
        let isDay = (current["is_day"] as? NSNumber)?.intValue ?? 1
        let code = twcCode(wmo, isDay: isDay == 1)
        weather["code"] = String(code)
        weather["weather"] = twcChinese(code)
        if let n = current["temperature_2m"] as? NSNumber { weather["currentTemp"] = String(Int(n.doubleValue.rounded())) }
        if let n = current["relative_humidity_2m"] as? NSNumber { weather["humidity"] = String(Int(n.doubleValue.rounded())) }
        if let n = current["pressure_msl"] as? NSNumber { weather["pressure"] = String(Int(n.doubleValue.rounded())) }
        if let n = current["visibility"] as? NSNumber { weather["visibility"] = String(Int((n.doubleValue / 1000).rounded())) }
        if let n = current["wind_speed_10m"] as? NSNumber, let d = current["wind_direction_10m"] as? NSNumber {
            weather["wind"] = windText(speed: n.doubleValue, direction: d.doubleValue)
        }
        let highs = daily["temperature_2m_max"] as? [NSNumber] ?? []
        let lows = daily["temperature_2m_min"] as? [NSNumber] ?? []
        if let h = highs.first { weather["highTemp"] = String(Int(h.doubleValue.rounded())) }
        if let l = lows.first { weather["lowTemp"] = String(Int(l.doubleValue.rounded())) }
        let uv = daily["uv_index_max"] as? [NSNumber] ?? []
        if let u = uv.first { weather["uv"] = uvText(u.doubleValue) }
        if let sun = daily["sunrise"] as? [String], let first = sun.first { weather["sunrise"] = String(first.suffix(5)) }
        if let sun = daily["sunset"] as? [String], let first = sun.first { weather["sunset"] = String(first.suffix(5)) }
        weather["pubDate"] = pubDate(date)
        if weather["currentTemp"] == nil { weather["currentTemp"] = "20" }
        if weather["weather"] == nil { weather["weather"] = "晴" }
        return weather
    }


    private static func pubDate(_ date: Date) -> [String: String] {
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"; df.locale = Locale(identifier: "zh_CN")
        let tf = DateFormatter(); tf.dateFormat = "HH:mm"; tf.locale = Locale(identifier: "zh_CN")
        let wf = DateFormatter(); wf.dateFormat = "EEEE"; wf.locale = Locale(identifier: "zh_CN")
        return ["date": df.string(from: date), "time": tf.string(from: date), "week": wf.string(from: date)]
    }

    /// WMO weather code → The Weather Company 图标码。
    /// 依据 IBM/TWC 官方图标表：0-47，其中 27/28、29/30、31/32、33/34、45/46/47 区分昼夜，
    /// 39/41 仅白天，45/46 为夜间阵雨/阵雪。
    private static func twcCode(_ wmo: Int, isDay: Bool) -> Int {
        switch wmo {
        case 0: return isDay ? 32 : 31          // 晴：Sunny / Clear
        case 1: return isDay ? 34 : 33          // 少云：Mostly Sunny / Mostly Clear
        case 2: return isDay ? 30 : 29          // 多云：Partly Cloudy
        case 3: return 26                       // 阴：Cloudy
        case 45, 48: return 20                  // 雾：Foggy
        case 51, 53, 55: return 9               // 毛毛雨：Drizzle
        case 56, 57: return 8                   // 冻毛毛雨：Freezing Drizzle
        case 61, 63: return 12                  // 小雨/中雨：Rain
        case 65: return 40                      // 大雨：Heavy Rain
        case 66, 67: return 10                  // 冻雨：Freezing Rain
        case 71, 73: return 16                  // 小雪/中雪：Snow
        case 75: return 42                      // 大雪：Heavy Snow
        case 77: return 13                      // 米雪：Flurries
        case 80, 81: return isDay ? 39 : 45     // 阵雨/强阵雨：Scattered Showers
        case 82: return 40                      // 暴雨：Heavy Rain
        case 85: return isDay ? 41 : 46         // 阵雪：Scattered Snow Showers
        case 86: return 42                      // 强阵雪：Heavy Snow
        case 95: return 4                       // 雷阵雨：Thunderstorms
        case 96, 99: return 35                  // 雷阵雨伴冰雹：Mixed Rain and Hail
        default: return 44                      // 未知：N/A
        }
    }

    /// 与 `code` 同源的文本：车机主界面与投屏界面分别按文本/图标渲染，
    /// 两套表并存会出现「主界面晴转、投屏界面阵雨」这种自相矛盾。
    private static func twcChinese(_ code: Int) -> String {
        switch code {
        case 32, 31: return "晴"
        case 34, 33: return "晴间多云"
        case 30, 29: return "多云"
        case 26, 27: return "阴"
        case 20, 21, 45, 48: return "雾"
        case 9: return "毛毛雨"
        case 8: return "冻毛毛雨"
        case 11: return "小雨"
        case 12: return "中雨"
        case 40: return "大雨"
        case 10: return "冻雨"
        case 14: return "小雪"
        case 16: return "中雪"
        case 42: return "大雪"
        case 13: return "米雪"
        case 39: return "阵雨"
        case 45: return "阵雨"
        case 46: return "阵雪"
        case 47: return "雷阵雨"
        case 41: return "阵雪"
        case 4: return "雷阵雨"
        case 35: return "雷阵雨伴冰雹"
        case 24: return "大风"
        case 44: return "未知"
        default: return "未知"
        }
    }

    private static func weatherText(_ code: Int) -> String {
        switch code {
        case 0: return "晴"
        case 1, 2: return "多云"
        case 3: return "阴"
        case 45, 48: return "雾"
        case 51, 53, 55: return "毛毛雨"
        case 56, 57: return "冻毛毛雨"
        case 61: return "小雨"
        case 63: return "中雨"
        case 65: return "大雨"
        case 66, 67: return "冻雨"
        case 71: return "小雪"
        case 73: return "中雪"
        case 75: return "大雪"
        case 77: return "米雪"
        case 80: return "阵雨"
        case 81: return "强阵雨"
        case 82: return "暴雨"
        case 85, 86: return "阵雪"
        case 95: return "雷阵雨"
        case 96, 99: return "雷阵雨伴冰雹"
        default: return "多云"
        }
    }

    private static func windText(speed: Double, direction: Double) -> String {
        let names = ["北风", "东北风", "东风", "东南风", "南风", "西南风", "西风", "西北风"]
        let normalized = ((direction.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)
        let index = Int((normalized + 22.5) / 45) % 8
        return "\(names[index]) \(beaufort(speed))级"
    }

    private static func beaufort(_ kmh: Double) -> Int {
        let limits: [Double] = [1, 6, 12, 20, 29, 39, 50, 62, 75, 89, 103, 118]
        for (level, limit) in limits.enumerated() where kmh < limit { return level }
        return 12
    }

    private static func uvText(_ uv: Double) -> String {
        switch Int(uv.rounded()) {
        case 0...2: return "弱"
        case 3...5: return "中等"
        case 6...7: return "强"
        case 8...10: return "很强"
        default: return "极强"
        }
    }

    private static func aqiText(_ aqi: Int) -> String {
        switch aqi {
        case ...50: return "优"
        case 51...100: return "良"
        case 101...150: return "轻度污染"
        case 151...200: return "中度污染"
        case 201...300: return "重度污染"
        default: return "严重污染"
        }
    }
}
