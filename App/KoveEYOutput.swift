import Foundation
import Network
#if SWIFT_PACKAGE
import TDSCarKitCore
#endif


// MARK: - 凯越（KOVE / EY）输出

/// 凯越仪表投屏：11113 控制（EY+JSON）+ 11111 视频（AA BB CC）。
/// 车机先回 OK 参数，再按 592×800/30fps/2000kbps 推 H.264。
final class KoveEYOutput {
    private let queue = DispatchQueue(label: "CarWithin.kove", qos: .userInitiated)
    private var control: NWConnection?
    private var controlReady = false
    private var video: NWConnection?
    private var controlBuffer = Data()
    private var videoBuffer = Data()
    private var target = ""
    private var running = false
    private var videoReady = false
    private var frameCount = 0
    private var startedAt = DispatchTime.now()
    private var onLog: ((String) -> Void)?
    private var requestKeyframe: (() -> Void)?
    private var lastHeartbeatLog = DispatchTime.now()
    private var latestWeather: [String: Any]?
    private var canvasWidth = 592
    private var canvasHeight = 800
    private var lastSendOK = Date()
    private var sendFailureLogged = false
    private var stallTimer: DispatchSourceTimer?
    var onGiveUp: (() -> Void)?
    private var videoReconnects = 0
    private var videoReconnectWork: DispatchWorkItem?
    private var testUntil: DispatchTime?
    private var testTimer: DispatchSourceTimer?

    func start(targetAddress: String, width: Int = 592, height: Int = 800,
               onLog: @escaping (String) -> Void, requestKeyframe: @escaping () -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopLocked(notify: false)
            self.target = targetAddress
            self.canvasWidth = max(320, width & ~1)
            self.canvasHeight = max(320, height & ~1)
            self.onLog = onLog
            self.requestKeyframe = requestKeyframe
            self.running = true
            self.videoReconnects = 0
            self.log("凯越：连接 \(targetAddress):11113/11111；启动后在仪表按 ESC 切到导航页")
            self.startStallWatchdog()
            self.startControl()
            self.startVideo()
        }
    }

    func append(_ data: Data, codec: VideoCodec, keyframe: Bool) {
        guard codec == .h264, !data.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, self.running, self.videoReady else { return }
            if let until = self.testUntil, DispatchTime.now() < until { return }
            self.sendVideo(data)
        }
    }


    // MARK: 测试图

    private static let testPatternNALs: [Data] = {
        let base64 = "AAAAAWdNQB/soEoMtCAAAAMAIAAABkHjBjLAAAAAAWjr48sgAAABBgX//6vcRem95tlIt5Ys2CDZI+7veDI2NCAtIGNvcmUgMTY1" +
        "IHIzMjIyIGIzNTYwNWEgLSBILjI2NC9NUEVHLTQgQVZDIGNvZGVjIC0gQ29weWxlZnQgMjAwMy0yMDI1IC0gaHR0cDovL3d3dy52" +
        "aWRlb2xhbi5vcmcveDI2NC5odG1sIC0gb3B0aW9uczogY2FiYWM9MSByZWY9MyBkZWJsb2NrPTE6MDowIGFuYWx5c2U9MHgxOjB4" +
        "MTExIG1lPWhleCBzdWJtZT03IHBzeT0xIHBzeV9yZD0xLjAwOjAuMDAgbWl4ZWRfcmVmPTEgbWVfcmFuZ2U9MTYgY2hyb21hX21l" +
        "PTEgdHJlbGxpcz0xIDh4OGRjdD0wIGNxbT0wIGRlYWR6b25lPTIxLDExIGZhc3RfcHNraXA9MSBjaHJvbWFfcXBfb2Zmc2V0PS0y" +
        "IHRocmVhZHM9MTUgbG9va2FoZWFkX3RocmVhZHM9MiBzbGljZWRfdGhyZWFkcz0wIG5yPTAgZGVjaW1hdGU9MSBpbnRlcmxhY2Vk" +
        "PTAgYmx1cmF5X2NvbXBhdD0wIGNvbnN0cmFpbmVkX2ludHJhPTAgYmZyYW1lcz0zIGJfcHlyYW1pZD0yIGJfYWRhcHQ9MSBiX2Jp" +
        "YXM9MCBkaXJlY3Q9MSB3ZWlnaHRiPTEgb3Blbl9nb3A9MCB3ZWlnaHRwPTIga2V5aW50PTI1MCBrZXlpbnRfbWluPTI1IHNjZW5l" +
        "Y3V0PTQwIGludHJhX3JlZnJlc2g9MCByY19sb29rYWhlYWQ9NDAgcmM9Y3JmIG1idHJlZT0xIGNyZj0yMy4wIHFjb21wPTAuNjAg" +
        "cXBtaW49MCBxcG1heD02OSBxcHN0ZXA9NCBpcF9yYXRpbz0xLjQwIGFxPTE6MS4wMACAAAABZYiEACn/bn2ELyGKEbWXXhMSaTuh" +
        "URsNxg8zaN8WejmQLmzwKD37m+GyDe0+Lm7I0f5KMGDTDgIY2V5azIEwYEJTurqmL2dwPqg28ndFa1OBdibIQFY1sNxXAeKWeZq6" +
        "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"
        guard let data = Data(base64Encoded: base64) else { return [] }
        return annexBNALs(data)
    }()

    private static func annexBNALs(_ data: Data) -> [Data] {
        var starts: [Int] = []
        var i = 0
        while i + 3 < data.count {
            if data[i] == 0, data[i + 1] == 0, data[i + 2] == 1 {
                starts.append(i); i += 3
            } else {
                i += 1
            }
        }
        var out: [Data] = []
        for (index, start) in starts.enumerated() {
            let end = index + 1 < starts.count ? starts[index + 1] : data.count
            out.append(data.subdata(in: start..<end))
        }
        return out
    }

    func showTestPattern(seconds: Double = 10) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.running, self.videoReady else {
                self.log("凯越：测试图需要先连接车机并收到 OK 参数")
                return
            }
            self.testUntil = DispatchTime.now() + .milliseconds(Int(seconds * 1000))
            self.log("凯越：显示测试图 \(Int(seconds)) 秒（592×800，安全区 770）")
            self.sendTestFrame()
            if self.testTimer == nil {
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.schedule(deadline: .now() + 1, repeating: 1)
                timer.setEventHandler { [weak self] in self?.testTick() }
                timer.resume()
                self.testTimer = timer
            }
        }
    }

    private func testTick() {
        guard let until = testUntil else {
            testTimer?.cancel(); testTimer = nil
            return
        }
        if DispatchTime.now() >= until {
            testUntil = nil
            testTimer?.cancel(); testTimer = nil
            log("凯越：测试图结束，恢复 CarPlay")
            requestKeyframe?()
            return
        }
        sendTestFrame()
    }

    private func sendTestFrame() {
        let elapsed = DispatchTime.now().uptimeNanoseconds - startedAt.uptimeNanoseconds
        var timestamp = UInt32(truncatingIfNeeded: elapsed / 1_000_000).littleEndian
        var payload = Data(bytes: &timestamp, count: 4)
        for nal in Self.testPatternNALs { payload.append(nal) }
        sendFrame(0x00, payload)
    }

    func updateWeather(_ data: [String: Any]) {
        queue.async { [weak self] in
            guard let self else { return }
            self.latestWeather = data
            if self.controlReady {
                self.sendEY(["fun": "weather", "data": data])
            } else if self.control == nil {
                self.log("凯越：11113 已断开，重连后发送天气/海拔")
                self.startControl()
            }
        }
    }

    func stop() {
        queue.async { [weak self] in self?.stopLocked(notify: true) }
    }

    private func stopLocked(notify: Bool) {
        running = false
        videoReady = false
        controlReady = false
        control?.cancel()
        video?.cancel()
        control = nil
        video = nil
        controlBuffer.removeAll(keepingCapacity: false)
        videoBuffer.removeAll(keepingCapacity: false)
        testTimer?.cancel(); testTimer = nil
        stallTimer?.cancel(); stallTimer = nil
        videoReconnectWork?.cancel(); videoReconnectWork = nil
        videoReconnects = 0
        testUntil = nil
        if notify { log("凯越：已停止") }
    }

    /// 断联兜底：连续 3 分钟没有一帧发送成功，自动停止（与上游春风车型的 180 秒规则一致）。
    private func startStallWatchdog() {
        stallTimer?.cancel()
        lastSendOK = Date()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 10, repeating: 10)
        t.setEventHandler { [weak self] in
            guard let self, self.running else { return }
            let stalled = Date().timeIntervalSince(self.lastSendOK)
            guard stalled >= 180 else { return }
            self.log("凯越：连续 \(Int(stalled)) 秒无法发送视频，已自动停止以节省后台资源")
            self.stallTimer?.cancel(); self.stallTimer = nil
            self.onGiveUp?()
        }
        t.resume()
        stallTimer = t
    }

    private func startControl() {
        guard control == nil else { return }
        guard let port = NWEndpoint.Port(rawValue: 11113) else { return }
        let c = NWConnection(host: NWEndpoint.Host(target), port: port, using: .tcp)
        control = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, self.control === c else { return }
            switch state {
            case .ready:
                self.controlReady = true
                self.log("凯越：11113 控制通道已连接")
                self.sendEY(["fun": "activate", "type": "1"])
                if let weather = self.latestWeather {
                    self.sendEY(["fun": "weather", "data": weather])
                    // 投屏页似乎只取连接后的第一帧：补发两次，确保它拿到的是最新值而不是启动缓存
                    for delay in [1.0, 3.0] {
                        self.queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                            guard let self, self.controlReady, let w = self.latestWeather else { return }
                            self.sendEY(["fun": "weather", "data": w])
                        }
                    }
                }
                self.receiveControl(c)
            case .failed(let error):
                self.log("凯越：11113 连接失败 \(error.localizedDescription)")
                self.controlReady = false
                self.control = nil
            case .cancelled:
                self.controlReady = false
                if self.control === c { self.control = nil }
            default:
                break
            }
        }
        c.start(queue: queue)
    }

    /// 视频通道断开后自愈：1 秒后重连 11111 并重发 MIRROR_START。
    /// 最多连续重试 6 次（约 6 秒），仍失败就交给 180 秒看门狗收尾。
    private func scheduleVideoReconnect() {
        guard running, videoReconnectWork == nil else { return }
        videoReconnects += 1
        guard videoReconnects <= 6 else {
            log("凯越：视频通道连续 \(videoReconnects - 1) 次重连失败，停止重试")
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.videoReconnectWork = nil
            guard self.running, self.video == nil else { return }
            self.log("凯越：重连视频通道（第 \(self.videoReconnects) 次）")
            self.startVideo()
        }
        videoReconnectWork = work
        queue.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func startVideo() {
        guard let port = NWEndpoint.Port(rawValue: 11111) else { return }
        let c = NWConnection(host: NWEndpoint.Host(target), port: port, using: .tcp)
        video = c
        videoReady = false
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, self.video === c else { return }
            switch state {
            case .ready:
                self.log("凯越：11111 视频通道已连接，发送 MIRROR_START")
                self.sendStart()
                self.receiveVideo(c)
            case .failed(let error):
                self.log("凯越：11111 连接失败 \(error.localizedDescription)")
                self.videoReady = false
                self.video = nil
                self.scheduleVideoReconnect()
            case .cancelled:
                if self.video === c { self.video = nil }
                self.videoReady = false
            default:
                break
            }
        }
        c.start(queue: queue)
    }

    private func sendStart() {
        var w = UInt16(canvasWidth).littleEndian
        var h = UInt16(canvasHeight).littleEndian
        var payload = Data(bytes: &w, count: 2)
        payload.append(Data(bytes: &h, count: 2))
        sendFrame(0x04, payload)
    }

    private func sendWH() {
        var h = UInt16(canvasHeight).littleEndian
        var w = UInt16(canvasWidth).littleEndian
        var payload = Data(bytes: &h, count: 2)
        payload.append(Data(bytes: &w, count: 2))
        sendFrame(0x06, payload)
    }

    private func sendVideo(_ data: Data) {
        let elapsed = DispatchTime.now().uptimeNanoseconds - startedAt.uptimeNanoseconds
        var timestamp = UInt32(truncatingIfNeeded: elapsed / 1_000_000).littleEndian
        var payload = Data(bytes: &timestamp, count: 4)
        payload.append(data)
        sendFrame(0x00, payload)
        frameCount += 1
        if frameCount % 30 == 0 { sendWH() }
    }

    private func sendFrame(_ function: UInt8, _ payload: Data) {
        guard let video else { return }
        // 断线时 30fps × 每帧一条会把日志刷爆，失败只在 sendFailureLogged 处记一次
        var frame = Data([0xAA, 0xBB, 0xCC, function, 0x00, 0x00, 0x00, 0x00])
        var length = UInt32(payload.count).littleEndian
        frame.append(Data(bytes: &length, count: 4))
        frame.append(payload)
        video.send(content: frame, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if let error {
                if !self.sendFailureLogged {
                    self.sendFailureLogged = true
                    self.log("凯越：视频发送失败 \(error.localizedDescription)（后续同类错误不再重复记录）")
                }
            } else {
                self.sendFailureLogged = false
                self.lastSendOK = Date()
            }
        })
    }

    private func sendEY(_ object: [String: Any]) {
        guard let control else { return }
        guard let json = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        var frame = Data("EY".utf8)
        var jsonLength = UInt32(json.count).bigEndian
        var binaryLength = UInt32(0).bigEndian
        frame.append(Data(bytes: &jsonLength, count: 4))
        frame.append(Data(bytes: &binaryLength, count: 4))
        frame.append(json)
        control.send(content: frame, completion: .contentProcessed { [weak self] error in
            if let error { self?.log("凯越：控制发送失败 \(error.localizedDescription)") }
        })
    }

    private func receiveControl(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak c] data, _, isComplete, error in
            guard let self, let c, self.control === c else { return }
            if let data {
                self.controlBuffer.append(data)
                self.parseControl()
            }
            if let error {
                self.log("凯越：11113 接收失败 \(error.localizedDescription)")
                return
            }
            if !isComplete { self.receiveControl(c) }
        }
    }

    private func parseControl() {
        while controlBuffer.count >= 10, controlBuffer[0] == 0x45, controlBuffer[1] == 0x59 {
            let jsonLength = Int(u32be(controlBuffer, 2))
            let binaryLength = Int(u32be(controlBuffer, 6))
            guard jsonLength >= 0, jsonLength < 100_000, binaryLength < 100_000,
                  controlBuffer.count >= 10 + jsonLength + binaryLength else { return }
            let json = controlBuffer.subdata(in: 10 ..< 10 + jsonLength)
            controlBuffer = Data(controlBuffer.dropFirst(10 + jsonLength + binaryLength))
            if let text = String(data: json, encoding: .utf8) {
                log("凯越：控制 \(text.prefix(180))")
            }
        }
        if controlBuffer.count > 4096 { controlBuffer = Data(controlBuffer.dropFirst()) }
    }

    private func receiveVideo(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak c] data, _, isComplete, error in
            guard let self, let c, self.video === c else { return }
            if let data {
                self.videoBuffer.append(data)
                // 兜底：异常 length 或长期半包会让缓冲只增不减，超过 256KB 丢弃前半段
                if self.videoBuffer.count > 262_144 {
                    self.log("凯越：视频缓冲超过 256KB，丢弃前 64KB")
                    self.videoBuffer = Data(self.videoBuffer.dropFirst(65_536))
                }
                self.parseVideo()
            }
            if let error {
                self.log("凯越：11111 接收失败 \(error.localizedDescription)")
                self.videoReady = false
                self.scheduleVideoReconnect()
                return
            }
            if isComplete {
                // 车机关闭视频通道（换页/超时/断电），重连后重发 MIRROR_START 即可恢复
                self.log("凯越：11111 视频通道已关闭，准备重连")
                self.videoReady = false
                self.scheduleVideoReconnect()
                return
            }
            self.receiveVideo(c)
        }
    }

    private func parseVideo() {
        while true {
            if videoBuffer.count >= 2, videoBuffer[0] == 0x4F, videoBuffer[1] == 0x4B {
                guard videoBuffer.count >= 13 else { return }
                let ok = videoBuffer.prefix(13)
                videoBuffer = Data(videoBuffer.dropFirst(13))
                handleOK(ok)
                continue
            }
            if videoBuffer.count >= 3, videoBuffer[0] == 0xAA, videoBuffer[1] == 0xBB, videoBuffer[2] == 0xCC {
                guard videoBuffer.count >= 12 else { return }
                let length = Int(u32le(videoBuffer, 8))
                guard length >= 0, length < 1_000_000, videoBuffer.count >= 12 + length else { return }
                let frame = videoBuffer.prefix(12 + length)
                let function = frame[3]
                let payload = frame.subdata(in: 12 ..< 12 + length)
                videoBuffer = Data(videoBuffer.dropFirst(12 + length))
                if function == 0x0F {
                    logHeartbeat(payload)
                } else if payload.count >= 13, payload[0] == 0x4F, payload[1] == 0x4B {
                    handleOK(payload)
                }
                continue
            }
            if videoBuffer.count > 64 { videoBuffer = Data(videoBuffer.dropFirst()) } else { return }
        }
    }

    private func handleOK(_ data: Data) {
        guard data.count >= 13 else { return }
        let width = Int(u16le(data, 2))
        let height = Int(u16le(data, 4))
        let fps = Int(data[10])
        let bitrate = Int(u16le(data, 11))
        guard width > 0, height > 0 else { return }
        // 幂等：重连后车机会再发一次 OK，若此时因旧状态提前返回，画面会停在最后一帧。
        // 这里无条件重置并请求关键帧，重复 OK 只是多要一次 IDR，代价可忽略。
        let wasReady = videoReady
        videoReady = true
        videoReconnects = 0
        frameCount = 0
        startedAt = DispatchTime.now()
        log("凯越：车机 OK \(width)×\(height) @\(fps)fps \(bitrate)kbps\(wasReady ? "（重连）" : "")，开始推流")
        requestKeyframe?()
    }

    private func logHeartbeat(_ payload: Data) {
        let now = DispatchTime.now()
        guard now.uptimeNanoseconds - lastHeartbeatLog.uptimeNanoseconds > 10_000_000_000 else { return }
        lastHeartbeatLog = now
        if let text = String(data: payload, encoding: .utf8) {
            log("凯越：心跳 \(text)")
        }
    }

    private func log(_ message: String) {
        onLog?(message)
    }

    private func u16le(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func u32le(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8) |
        (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
    }

    private func u32be(_ data: Data, _ offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24) | (UInt32(data[offset + 1]) << 16) |
        (UInt32(data[offset + 2]) << 8) | UInt32(data[offset + 3])
    }
}

// MARK: - 凯越天气/海拔（每 10 秒推送，推送前预取，失败重试一次）
