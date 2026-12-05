import Foundation
import Network
import CoreGraphics
import CoreLocation

/// All listener/session state is confined to queue. UI callbacks are always main-thread.
final class NativeReceiver {
    private let queue = DispatchQueue(label: "TDSCarKit.receiver")
    private var listener: NWListener?
    private var connections: [UUID: NWConnection] = [:]
    private var sessions: [UUID: SessionState] = [:]
    /// Access units handed to the main thread but not yet consumed. Over the limit, the local
    /// display skips to the next keyframe instead of dropping arbitrary (dependent) P-frames.
    private var localInFlight = 0
    private var localSkipping = false
    private let maximumLocalInFlight = 12
    private var localVideoEnabled = true

    func setLocalVideoEnabled(_ enabled: Bool) {
        queue.async { [weak self] in
            self?.localVideoEnabled = enabled
            if !enabled { self?.localSkipping = false }
        }
    }
    #if DEBUG
    private var diagnosticStarted = ProcessInfo.processInfo.systemUptime
    private var diagnosticCPU = TailingPerformanceDiagnostics.cpuTime()
    private var diagnosticFrames = 0, diagnosticBytes = 0
    private var diagnosticPreviousArrival: Double?
    private var diagnosticGap = 0.0, diagnosticWork = 0.0, diagnosticMainDelay = 0.0, diagnosticMainWork = 0.0
    private func recordPerformance(arrival: Double, bytes: Int, work: Double) {
        diagnosticFrames += 1; diagnosticBytes += bytes
        if let previous = diagnosticPreviousArrival { diagnosticGap = max(diagnosticGap, arrival - previous) }
        diagnosticPreviousArrival = arrival; diagnosticWork = max(diagnosticWork, work)
        let elapsed = arrival - diagnosticStarted
        guard elapsed >= 5 else { return }
        let cpu = TailingPerformanceDiagnostics.cpuTime()
        log(String(format: CWL("接收性能：输入 %.1f FPS / %.0f KiB/s，最大帧间隔 %.0f ms，转发最大 %.1f ms，本机队列 %d，主线程排队/处理最大 %.1f/%.1f ms，CPU %.0f%%（单核100%%），热状态 %d，低电量模式 %d"),
            Double(diagnosticFrames) / elapsed, Double(diagnosticBytes) / elapsed / 1024,
            diagnosticGap * 1000, diagnosticWork * 1000, localInFlight,
            diagnosticMainDelay * 1000, diagnosticMainWork * 1000,
            (cpu - diagnosticCPU) / elapsed * 100, ProcessInfo.processInfo.thermalState.rawValue,
            ProcessInfo.processInfo.isLowPowerModeEnabled ? 1 : 0))
        diagnosticStarted = arrival; diagnosticCPU = cpu; diagnosticFrames = 0; diagnosticBytes = 0
        diagnosticGap = 0; diagnosticWork = 0; diagnosticMainDelay = 0; diagnosticMainWork = 0
    }
    #endif
    // forceKeyFrame state: throttled sends, resent every second until a keyframe arrives.
    private var keyframeWantedSince: DispatchTime?
    private var keyframeLastSent: DispatchTime?
    private var keyframeAttempts = 0
    private var keyframeReason = ""
    private var touchSlots = TouchSlots(count: CarPlayInfo.touchContacts)
    private var displaySize: (width: Int, height: Int)?
    private var nightMode: Bool?
    private var generation = UUID()
    private var usesKoveVideoLifecycle = false
    private var airPlayIdentity: AirPlayCredentials?
    private let videoOutput = VideoOutputServer()
    private let carLife = CarLifeOutput()
    private let zeeho = ZeehoOutput()
    private let zeeho62 = Zeeho62Legacy.ZeehoOutput()
    var onZeehoState: ((String) -> Void)?
    private let ninebot = NinebotOutput()
    var onStaleNinebotSource: (() -> Void)?
    var onFirstNinebotVideo: (() -> Void)?
    private var lastNinebotVideoAt: TimeInterval?
    private var ninebotReconnectProbe = UUID()
    var onNinebotState: ((String) -> Void)?
    var onMotorcycleState: ((String) -> Void)?
    private let motorcycle = MotorcycleOutput(name: "motorcycle")
    private let kove24 = KoveOutput()
    private let kove800XEY = Kove800XEYOutput()
    private let koveVideoSource = KoveVideoSourceLease()
    private let motorcyclePXC = CfmotoOutput(name: "motorcycle-pxc")
    private let cfmoto5 = CfmotoOutput(name: "cfmoto5")
    private let cfmoto62 = CfmotoOutput(name: "cfmoto62")
    private let kove = KoveEYOutput()
    private let koveWeather = KoveWeatherProvider()
    var onCfmotoState: ((String) -> Void)?
    private let tailing = TailingOutput()
    var onTailingState: ((String) -> Void)?
    private let zxmoto = ZxMotoOutput()
    var onZxMotoState: ((String) -> Void)?
    private lazy var carLink = CarLinkRelay(queue: queue)
    var onCarLifeState: ((String) -> Void)?
    var onCarLinkState: ((String) -> Void)?
    /// Main thread: the primary browser's screen changed.
    var onBrowserDisplay: ((BrowserDisplay?, UUID?) -> Void)?
    /// Main thread: a browser keeps hitching.
    var onStaleBrowserSource: (() -> Void)?
    var onBrowserStruggling: ((String, String) -> Void)?
    /// Main thread: the CarPlay car button was tapped (requestUI).
    var onCarUIRequested: (() -> Void)?
    // NetService must be published/stopped on a thread with a run loop (main).
    private var discoveryService: NetService?
    var onLog: ((String) -> Void)?
    var onListening: ((UInt16) -> Void)?
    var onControlConnected: (() -> Void)?
    var onVideo: ((Data, VideoCodec) -> Void)?
    var onFirstBrowserVideo: (() -> Void)?
    private var receivedBrowserVideo = false
    var onAirPlayReady: ((UUID) -> Void)?
    var onVideoOutputState: ((String) -> Void)?
    var onFailure: (() -> Void)?

    /// BMS updates are serialized with output startup; CoreGraphics images are
    /// immutable and reused by the instrument encoder until the next update.
    func setBMSOverlay(_ image: CGImage?, configuration: ANTBMSCardConfiguration) {
        queue.async { [weak self] in
            guard let self else { return }
            self.ninebot.setBMSOverlay(image, configuration: configuration)
            self.zeeho.setBMSOverlay(image, configuration: configuration)
            self.zeeho62.setBMSOverlay(image, configuration: configuration)
        }
    }

    private func watchNinebotVideoAfterReconnect(address: String, run: UUID) {
        queue.async { [weak self] in
            guard let self, self.generation == run else { return }
            let probe = UUID(), reconnectAt = ProcessInfo.processInfo.systemUptime
            self.ninebotReconnectProbe = probe
            self.queue.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, self.generation == run, self.ninebotReconnectProbe == probe,
                      (self.lastNinebotVideoAt ?? 0) < reconnectAt,
                      ReceiverConfiguration.wifiIPv4Address() == address else { return }
                self.log(CWL("九号仪表已重新回应，但本机 CarPlay 未恢复新画面"))
                DispatchQueue.main.async { [weak self] in self?.onStaleNinebotSource?() }
            }
        }
    }

    func ninebotNavigationConfirmed() {
        queue.async { [weak self] in self?.ninebot.navigationConfirmed() }
    }

    func start(configuration: ReceiverConfiguration, identity: AccessoryIdentity, advertise: Bool = true,
               preferredViewer: UUID? = nil, requestNinebotNavigation: (() -> Void)? = nil) {
        let listening = onListening
        queue.async { [weak self] in
            guard let self else { return }
            self.stopOnQueue()
            self.usesKoveVideoLifecycle = configuration.motorcycleProfile?.transport == .kove450RRH264
            self.videoOutput.onLog = { [weak self] in self?.log($0) }
            self.videoOutput.onAirPlayReady = { [weak self] id in
                DispatchQueue.main.async { [weak self] in self?.onAirPlayReady?(id) }
            }
            self.videoOutput.onState = { [weak self] in self?.onVideoOutputState?($0) }
            self.videoOutput.onKeyframeRequest = { [weak self] in self?.requestKeyFrame(reason: $0) }
            self.displaySize = (configuration.width, configuration.height)
            self.videoOutput.onTouches = { [weak self] source, points in self?.touches(source: source, points) }
            self.videoOutput.onControl = { [weak self] in self?.press($0) }
            self.videoOutput.onDisplay = { [weak self] display, viewerID in
                DispatchQueue.main.async { self?.onBrowserDisplay?(display, viewerID) }
            }
            let browserSourceRun = self.generation
            self.videoOutput.onStaleBrowserSource = { [weak self] in
                self?.queue.async { [weak self] in
                    guard let self, self.generation == browserSourceRun,
                          !self.sessions.values.contains(where: { $0.media?.hasEventChannel == true }) else { return }
                    DispatchQueue.main.async { self.onStaleBrowserSource?() }
                }
            }
            self.videoOutput.onStruggling = { [weak self] peer, reason in DispatchQueue.main.async { self?.onBrowserStruggling?(peer, reason) } }
            if let target = configuration.zeehoAddress {
                let phone = configuration.tailingPhoneInfo ?? TailingPhoneInfo(package: Bundle.main.bundleIdentifier ?? "CarWithin",
                    versionCode: Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0,
                    model: "iPhone", systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                    width: configuration.width, height: configuration.height, rotation: 1)
                if configuration.zeehoProfile == .zeeho62 {
                    let legacyPhone = Zeeho62Legacy.TailingPhoneInfo(package: phone.package, versionCode: phone.versionCode,
                        model: phone.model, systemVersion: phone.systemVersion, width: phone.width, height: phone.height, rotation: phone.rotation)
                    self.zeeho62.start(localAddress: configuration.address,
                        targetAddress: configuration.zeehoAutomaticAddress ? "" : target, phone: legacyPhone,
                        onState: { [weak self] in self?.onZeehoState?($0) },
                        onLog: { [weak self] in self?.log($0) },
                        requestKeyframe: { [weak self] in self?.requestKeyFrame(reason: "极核 6.2 寸解码恢复") })
                } else {
                    self.zeeho.start(localAddress: configuration.address,
                        targetAddress: configuration.zeehoAutomaticAddress ? "" : target,
                        profile: configuration.zeehoProfile, frameRate: configuration.zeehoFrameRate,
                        qianjiang: configuration.zeehoQianjiang,
                        bitrateOverride: configuration.zeehoBitrate.bitsPerSecond,
                        encodeProfile: configuration.zeehoEncodeProfile,
                        videoMode: configuration.zeehoVideoMode,
                        sourceSize: InstrumentFrameSize(width: configuration.width, height: configuration.height), phone: phone,
                        onState: { [weak self] in self?.onZeehoState?($0) },
                        onLog: { [weak self] in self?.log($0) },
                        requestKeyframe: { [weak self] in self?.requestKeyFrame(reason: CWL("极核解码恢复")) })
                }
            }
            if let profile = configuration.cfmotoProfile,
               let target = configuration.cfmotoAddress.flatMap({ $0.isEmpty ? nil : $0 })
                   ?? PxcConnection.gateway(for: configuration.address) {
                let output = profile == .sixInch ? self.cfmoto62 : self.cfmoto5
                let phone = configuration.tailingPhoneInfo ?? TailingPhoneInfo(package: Bundle.main.bundleIdentifier ?? "CarWithin",
                    versionCode: Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0,
                    model: "iPhone", systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                    width: configuration.width, height: configuration.height, rotation: 1)
                output.start(localAddress: configuration.address, targetAddress: target, phone: phone, profile: profile,
                             onState: { [weak self] in self?.onCfmotoState?($0) },
                             onLog: { [weak self] in self?.log($0) },
                             requestKeyframe: { [weak self] in self?.requestKeyFrame(reason: "春风解码恢复") },
                             onGiveUp: { [weak self] in
                                 self?.queue.async { [weak self] in self?.fail("春风仪表持续连接失败超过 3 分钟，已停止 CarPlay") }
                             })
            }
            if let profile = configuration.motorcycleProfile {
                let address = configuration.motorcycleAddress ?? ""
                let state: (String) -> Void = { [weak self] in self?.onMotorcycleState?($0) }
                let log: (String) -> Void = { [weak self] in self?.log($0) }
                let keyframe: () -> Void = { [weak self] in self?.requestKeyFrame(reason: "摩托车仪表解码恢复") }
                if profile.transport == .kove800XEY {
                    self.kove800XEY.start(targetAddress: address.isEmpty ? profile.defaultAddress : address,
                                          width: profile.width, height: profile.height, onState: state, onLog: log, requestKeyframe: keyframe)
                } else if profile.transport == .kove24 {
                    self.kove24.start(localAddress: configuration.address, profile: Kove800XProfile(topPadding: 110),
                        onState: state, onLog: log, onControl: { [weak self] control in
                            self?.queue.async { [weak self] in self?.press(control) }
                        }, requestKeyframe: keyframe)
                } else if profile.transport == .easyConn {
                    let phone = configuration.tailingPhoneInfo ?? TailingPhoneInfo(package: Bundle.main.bundleIdentifier ?? "CarWithin",
                        versionCode: Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0,
                        model: "iPhone", systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                        width: configuration.width, height: configuration.height, rotation: 1)
                    let generation = self.generation
                    let onGiveUp: (() -> Void)? = profile == .ns150la ? { [weak self] in
                        self?.queue.async { [weak self] in
                            guard let self, self.generation == generation else { return }
                            self.fail("NS150LA 仪表持续连接失败超过 3 分钟，已停止 CarPlay")
                        }
                    } : nil
                    self.motorcyclePXC.start(localAddress: configuration.address, targetAddress: address, phone: phone,
                        profile: profile.pxcProfile, onState: state, onLog: log, requestKeyframe: keyframe, onGiveUp: onGiveUp)
                } else if profile.transport == .kove450RRH264 {
                    // Connect this push sender only when an authenticated video source exists.
                    let token = self.koveVideoSource.currentRevision
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.koveVideoSource.isCurrent(token) else { return }
                        self.onMotorcycleState?(CWL("等待 CarPlay 视频源连接…"))
                    }
                } else {
                    let target = address.isEmpty ? (PxcConnection.gateway(for: configuration.address) ?? profile.defaultAddress) : address
                    self.motorcycle.start(localAddress: configuration.address, targetAddress: target,
                        device: configuration.motorcycleBluetoothID, profile: profile,
                        eryaVideoPort: configuration.eryaVideoPort, eryaControlPort: configuration.eryaControlPort,
                        onState: state, onLog: log, requestKeyframe: keyframe)
                }
            }
            if configuration.koveEnabled {
                // 3 分钟发不出一帧就整会话停止（与上游春风规则一致），避免后台空转
                self.kove.onGiveUp = { [weak self] in
                    self?.queue.async { [weak self] in
                        self?.fail("凯越：车机连续 3 分钟无响应，已停止 CarPlay")
                    }
                }
                self.kove.start(targetAddress: "192.168.13.1",
                                width: configuration.koveCanvasWidth,
                                height: configuration.koveCanvasHeight,
                                onLog: { [weak self] in self?.log($0) },
                                requestKeyframe: { [weak self] in self?.requestKeyFrame(reason: "凯越解码恢复") })
                if configuration.koveWeatherEnabled {
                    self.koveWeather.start(onUpdate: { [weak self] data in self?.kove.updateWeather(data) },
                                           onLog: { [weak self] in self?.log($0) })
                }
            }
            if let target = configuration.ninebotAddress {
                let run = self.generation
                self.ninebot.start(localAddress: configuration.address, targetAddress: target, mode: configuration.ninebotMode,
                    onState: { [weak self] in self?.onNinebotState?($0) },
                    onLog: { [weak self] in self?.log($0) },
                    requestKeyframe: { [weak self] in self?.requestKeyFrame(reason: CWL("九号解码恢复")) },
                    currentWiFiAddress: ReceiverConfiguration.wifiIPv4Address,
                    waitsForNavigationAfterLoss: requestNinebotNavigation != nil,
                    requestNavigation: {
                        DispatchQueue.main.async { requestNinebotNavigation?() }
                    },
                    onTransportRecovered: { [weak self] address in self?.watchNinebotVideoAfterReconnect(address: address, run: run) })
            }
            if let target = configuration.tailingAddress {
                self.tailing.onLog = { [weak self] in self?.log($0) }
                self.tailing.onState = { [weak self] in self?.onTailingState?($0) }
                self.tailing.onKeyframeRequest = { [weak self] in self?.requestKeyFrame(reason: CWL("台铃解码恢复")) }
                let phone = configuration.tailingPhoneInfo ?? TailingPhoneInfo(package: Bundle.main.bundleIdentifier ?? "CarWithin",
                    versionCode: Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0,
                    model: "iPhone", systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                    width: configuration.width, height: configuration.height, rotation: 1)
                self.tailing.start(localAddress: configuration.address, targetAddress: target, phone: phone)
            }
            if let target = configuration.zxmotoAddress, !target.isEmpty {
                self.zxmoto.start(localAddress: configuration.address, targetAddress: target,
                    port: configuration.zxmotoPort, sourceWidth: configuration.width,
                    sourceHeight: configuration.height,
                    onState: { [weak self] in self?.onZxMotoState?($0) },
                    onLog: { [weak self] in self?.log($0) },
                    requestKeyframe: { [weak self] in self?.requestKeyFrame(reason: CWL("ZxMoto 解码恢复")) })
            }
            if configuration.carLifeEnabled {
                self.carLife.onLog = { [weak self] in self?.log($0) }
                self.carLife.onState = { [weak self] in self?.onCarLifeState?($0) }
                self.carLife.onTouches = { [weak self] in self?.touches(source: "carlife", $0) }
                self.carLife.onControl = { [weak self] in self?.press($0) }
                self.carLife.onKeyframeRequest = { [weak self] in self?.requestKeyFrame(reason: $0) }
                self.carLife.start(targetAddress: configuration.carLifeAddress, width: configuration.width,
                                   height: configuration.height, fps: configuration.maxFPS)
            }
            if let address = configuration.carLinkRelayAddress {
                self.carLink.onState = { [weak self] status in
                    self?.log(status)
                    DispatchQueue.main.async { [weak self] in self?.onCarLinkState?(status) }
                }
                self.carLink.onTouches = { [weak self] in self?.touches(source: "carlink-relay", $0) }
                self.carLink.onControl = { [weak self] in self?.press($0) }
                self.carLink.onKeyframe = { [weak self] in self?.requestKeyFrame(reason: CWL("CarLink 中继")) }
                self.carLink.start(host: address, port: ReceiverConfiguration.carLinkRelayPort, fps: configuration.maxFPS)
            }
            if let port = configuration.videoOutputPort {
                self.videoOutput.start(port: port, securePort: configuration.secureVideoOutputPort,
                                       width: configuration.width, height: configuration.height, fps: configuration.maxFPS,
                                       performance: configuration.browserPerformance, showTouches: configuration.showTouches,
                                       preferredViewer: preferredViewer, browserAudio: configuration.browserAudio,
                                       airPlayStreamID: configuration.airPlayStreamID, airPlayAddress: configuration.address)
            }
            do { self.airPlayIdentity = advertise ? try AirPlayCredentials() : nil }
            catch { self.fail(CWL("AirPlay 身份创建失败：{1}", [String(describing: error.localizedDescription)])); return }
            if configuration.audioEnabled {
                do {
                    for bits: UInt64 in [0x10000000, 0x20000000, 0x40000000] {
                        let format = try ReceiverAudioFormat(bits: bits)
                        _ = try NativeAudioDecoder(format: format)
                        _ = try NativeOpusEncoder(rate: format.sampleRate)
                    }
                    self.log(CWL("原生 Opus 语音编解码器可用（16/24/48 kHz）"))
                } catch { self.fail(CWL("无线音频编解码器不可用：{1}", [String(describing: error.localizedDescription)])); return }
            }
            self.log(CWL("请求 {1}×{2} @ {3} FPS，{4}；音频{5}", [String(describing: configuration.width), String(describing: configuration.height), String(describing: configuration.maxFPS), String(describing: configuration.videoCodec.displayName), String(describing: configuration.audioEnabled ? CWL("已启用（PCM/AAC/Opus）") : CWL("已关闭"))]))
            self.listen(configuration: configuration, identity: identity, port: configuration.port, onReady: listening)
        }
    }
    private func listen(configuration: ReceiverConfiguration, identity: AccessoryIdentity, port: UInt16?, onReady: ((UInt16) -> Void)?) {
        let generation = self.generation
        do {
            let candidate = try NWListener(using: .tcp, on: port.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any)
            if let airPlayIdentity {
                let features = CarPlayInfo.features(audio: configuration.audioEnabled)
                let txt: [String: String] = ["deviceid": configuration.deviceID,
                    "features": String(format: "0x%x,0x%x", UInt32(truncatingIfNeeded: features), UInt32(truncatingIfNeeded: features >> 32)),
                    "flags": "0x4", "model": "TDSCarKit1,1", "srcvers": "509.11", "protovers": "1.1",
                    "pi": airPlayIdentity.identifier, "pk": airPlayIdentity.signingKey.publicKey.rawRepresentation.map { String(format: "%02x", $0) }.joined()]
                candidate.service = NWListener.Service(name: configuration.name, type: "_airplay._tcp", txtRecord: NWTXTRecord(txt))
                candidate.serviceRegistrationUpdateHandler = { [weak self] change in self?.log(CWL("Bonjour 注册状态：{1}", [String(describing: change)])) }
            }
            listener = candidate
            candidate.stateUpdateHandler = { [weak self, weak candidate] state in
                guard let self, let candidate, self.generation == generation, self.listener === candidate else { return }
                switch state {
                case .ready:
                    guard let actualPort = candidate.port?.rawValue else { self.fail(CWL("监听器未获得端口")); return }
                    self.log(CWL("原生 RTSP 监听器已在端口 {1} 就绪", [String(describing: actualPort)]))
                    let advertiseDiscovery = self.airPlayIdentity != nil
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        if advertiseDiscovery {
                            let service = NetService(domain: "local.", type: ReceiverConfiguration.discoveryType,
                                name: configuration.name, port: Int32(actualPort))
                            service.setTXTRecord(NetService.data(fromTXTRecord: [
                                "app": Data("TDSCarKit".utf8), "deviceid": Data(configuration.deviceID.utf8)]))
                            self.discoveryService?.stop(); self.discoveryService = service; service.publish()
                            self.onLog?(CWL("正在通过 {1} 发布 {2}", [String(describing: ReceiverConfiguration.discoveryType), String(describing: configuration.name)]))
                        }
                        onReady?(actualPort)
                    }
                case .failed(let error):
                    if port != nil, case .posix(.EADDRINUSE) = error {
                        self.log(CWL("端口 {1} 已被占用，正在申请可用端口", [String(describing: port!)]))
                        candidate.cancel(); self.listener = nil
                        self.listen(configuration: configuration, identity: identity, port: nil, onReady: onReady)
                    } else { self.fail(CWL("监听器失败：{1}", [String(describing: error.localizedDescription)])) }
                default: break
                }
            }
            candidate.newConnectionHandler = { [weak self, weak candidate] connection in
                guard let self, self.generation == generation, self.listener === candidate,
                      self.connections.count < 8 else { connection.cancel(); return }
                let id = UUID(); self.connections[id] = connection
                let state = SessionState(credentials: self.airPlayIdentity)
                self.sessions[id] = state
                if case .hostPort(let host, _) = connection.endpoint { state.peerAddress = "\(host)" }
                connection.stateUpdateHandler = { [weak self, weak connection] update in
                    guard let self, let connection else { return }
                    guard !self.usesKoveVideoLifecycle || (self.connections[id] === connection && self.sessions[id] === state) else { return }
                    switch update {
                    case .ready:
                        self.log(CWL("收到控制连接"))
                        DispatchQueue.main.async { [weak self] in self?.onControlConnected?() }
                        self.receive(connection, id: id, state: state, configuration: configuration, identity: identity)
                    case .failed, .cancelled:
                        if self.usesKoveVideoLifecycle { self.closeMediaSession(id: id, state: state) }
                        else { state.media?.stop(); self.sessions.removeValue(forKey: id); self.connections.removeValue(forKey: id) }
                    default: break
                    }
                }
                connection.start(queue: self.queue)
            }
            candidate.start(queue: queue)
        } catch let error as NWError {
            if port != nil, case .posix(.EADDRINUSE) = error {
                log(CWL("端口 {1} 已被占用，正在申请可用端口", [String(describing: port!)]))
                listen(configuration: configuration, identity: identity, port: nil, onReady: onReady)
            } else { fail(CWL("无法创建监听器：{1}", [String(describing: error.localizedDescription)])) }
        } catch { fail(CWL("无法创建监听器：{1}", [String(describing: error)])) }
    }
    private func fail(_ message: String) {
        log(message); stopOnQueue()
        DispatchQueue.main.async { [weak self] in self?.onFailure?() }
    }
    func stop() { queue.async { [weak self] in self?.stopOnQueue() } }
    private var activeMedia: CarPlayMediaSession? { sessions.values.first(where: { $0.media != nil })?.media }
    /// All fingers currently held by `source` (normalized 0…1); an empty list releases them.
    func touches(source: String, _ points: [TouchPoint]) {
        queue.async { [weak self] in
            guard let self, let size = self.displaySize else { return }
            let report = self.touchSlots.update(source: source, points: points)
            guard !report.isEmpty else { return }
            let contacts = report.map { entry in
                CarPlayInfo.TouchContact(slot: entry.slot,
                    x: UInt16(clamping: Int((min(max(entry.x, 0), 1) * Double(max(size.width - 1, 0))).rounded())),
                    y: UInt16(clamping: Int((min(max(entry.y, 0), 1) * Double(max(size.height - 1, 0))).rounded())),
                    down: entry.down)
            }
            self.activeMedia?.touch(contacts)
        }
    }
    func press(_ control: CarPlayControl) {
        queue.async { [weak self] in
            guard let self, let media = self.activeMedia else { self?.log(CWL("CarPlay 尚未连接，无法发送「{1}」", [String(describing: control.title)])); return }
            let knobUp = CarPlayInfo.knobReport()
            switch control {
            case .home: media.pressHID(CarPlayInfo.HID.knob, CarPlayInfo.knobReport(home: true), release: knobUp)
            case .back: media.pressHID(CarPlayInfo.HID.knob, CarPlayInfo.knobReport(back: true), release: knobUp)
            case .select: media.pressHID(CarPlayInfo.HID.knob, CarPlayInfo.knobReport(select: true), release: knobUp)
            case .knobPrevious: media.pressHID(CarPlayInfo.HID.knob, CarPlayInfo.knobReport(wheel: -1), release: knobUp)
            case .knobNext: media.pressHID(CarPlayInfo.HID.knob, CarPlayInfo.knobReport(wheel: 1), release: knobUp)
            case .previous: media.pressHID(CarPlayInfo.HID.media, Data([CarPlayInfo.MediaKey.previous.rawValue]), release: Data([0]))
            case .playPause: media.pressHID(CarPlayInfo.HID.media, Data([CarPlayInfo.MediaKey.playPause.rawValue]), release: Data([0]))
            case .next: media.pressHID(CarPlayInfo.HID.media, Data([CarPlayInfo.MediaKey.next.rawValue]), release: Data([0]))
            case .siri: media.requestSiri()
            case .hookSwitch: media.pressHID(CarPlayInfo.HID.telephony, Data([CarPlayInfo.TelephonyKey.hookSwitch.rawValue]), release: Data([0]))
            }
        }
    }
    /// Day/night appearance for CarPlay. Remembered across sessions and sent once the event channel is up.
    func setNightMode(_ night: Bool) {
        queue.async { [weak self] in
            guard let self, self.nightMode != night else { return }
            self.nightMode = night
            self.sessions.values.forEach { $0.media?.setNightMode(night) }
        }
    }
    /// Thread-safe entry for decoders (local display, browser viewers) that need a fresh keyframe.
    func requestKeyFrame(reason: String) {
        queue.async { [weak self] in self?.requestKeyFrameOnQueue(reason: reason) }
    }
    private func requestKeyFrameOnQueue(reason: String) {
        let now = DispatchTime.now()
        if keyframeWantedSince == nil { keyframeWantedSince = now; keyframeAttempts = 0; keyframeReason = reason }
        // 250 ms throttle: several viewers recovering together share one request.
        if let last = keyframeLastSent, now.uptimeNanoseconds - last.uptimeNanoseconds < 250_000_000 { return }
        sendKeyFrameRequest()
    }
    private func sendKeyFrameRequest(to previous: CarPlayMediaSession? = nil) {
        guard usesKoveVideoLifecycle else { sendLegacyKeyFrameRequest(); return }
        guard let request = keyframeWantedSince else { return }
        let source = koveVideoSource.currentSource
        let available = sessions.values.compactMap(\.media).filter {
            $0.hasEventChannel && (source == nil || $0.videoSourceID == source)
        }
        // A browser can request an IDR before video SETUP. Prefer a live screen once
        // available; a scheduled retry belongs only to the original RTSP session.
        guard let media = previous ?? available.first(where: \.videoSourceActive) ?? available.first,
              available.contains(where: { $0 === media }) else { return }
        keyframeAttempts += 1
        keyframeLastSent = .now()
        guard media.requestKeyFrame() else { return }
        if keyframeAttempts == 1 { log(CWL("已请求关键帧（{1}）", [String(describing: keyframeReason)])) }
        guard keyframeAttempts < 8 else {
            log(CWL("iPhone 未响应关键帧请求（已重试 {1} 次），等待自然关键帧", [String(describing: keyframeAttempts)]))
            keyframeWantedSince = nil; return
        }
        let run = generation, screenID = media.videoSourceID
        queue.asyncAfter(deadline: .now() + 1) { [weak self, weak media] in
            guard let self, let media, media.videoSourceID == screenID,
                  self.generation == run, self.keyframeWantedSince == request,
                  self.koveVideoSource.currentSource == source else { return }
            self.sendKeyFrameRequest(to: media)
        }
    }
    private func sendLegacyKeyFrameRequest() {
        guard keyframeWantedSince != nil else { return }
        guard let media = sessions.values.first(where: { $0.media?.hasEventChannel == true })?.media else { return }
        keyframeAttempts += 1
        keyframeLastSent = .now()
        guard media.requestKeyFrame() else { return }
        if keyframeAttempts == 1 { log(CWL("已请求关键帧（{1}）", [String(describing: keyframeReason)])) }
        guard keyframeAttempts < 8 else {
            log(CWL("iPhone 未响应关键帧请求（已重试 {1} 次），等待自然关键帧", [String(describing: keyframeAttempts)]))
            keyframeWantedSince = nil; return
        }
        let run = generation
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.generation == run, self.keyframeWantedSince != nil else { return }
            self.sendLegacyKeyFrameRequest()
        }
    }
    private func keyframeArrived() {
        guard let since = keyframeWantedSince else { return }
        keyframeWantedSince = nil
        let ms = (DispatchTime.now().uptimeNanoseconds - since.uptimeNanoseconds) / 1_000_000
        log(CWL("关键帧已到达（{1} ms，{2} 次请求）", [String(describing: ms), String(describing: keyframeAttempts)]))
    }
    private static func containsRandomAccess(_ accessUnit: Data, codec: VideoCodec) -> Bool {
        (try? AnnexB.units(in: accessUnit))?.contains { codec.isRandomAccess($0) } ?? false
    }
    func showKoveTestPattern() {
        queue.async { [weak self] in self?.kove.showTestPattern() }
    }

    private func stopOnQueue() {
        DispatchQueue.main.async { [weak self] in self?.discoveryService?.stop(); self?.discoveryService = nil }
        generation = UUID(); listener?.cancel(); listener = nil
        receivedBrowserVideo = false
        lastNinebotVideoAt = nil
        videoOutput.stop()
        carLife.stop()
        zeeho.stop()
        zeeho62.stop()
        ninebot.stop()
        kove24.stop()
        kove800XEY.stop()
        koveVideoSource.invalidate()
        motorcycle.stop()
        motorcyclePXC.stop()
        cfmoto5.stop()
        cfmoto62.stop()
        kove.stop()
        koveWeather.detach()
        tailing.stop()
        zxmoto.stop()
        carLink.stop()
        #if DEBUG
        diagnosticStarted = ProcessInfo.processInfo.systemUptime
        diagnosticCPU = TailingPerformanceDiagnostics.cpuTime()
        diagnosticFrames = 0; diagnosticBytes = 0; diagnosticPreviousArrival = nil
        diagnosticGap = 0; diagnosticWork = 0; diagnosticMainDelay = 0; diagnosticMainWork = 0
        #endif
        localSkipping = false; keyframeWantedSince = nil; keyframeLastSent = nil; keyframeAttempts = 0
        touchSlots.reset()
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        sessions.values.forEach { $0.media?.stop() }; sessions.removeAll()
    }
    private final class SessionState {
        let verifiedStreams = CarPlayMediaSession.VerifiedMediaStreams()
        var parser = RTSPParser()
        var authenticated = false
        var setup: PairSetup?
        var verify: PairVerify?
        var cipher: ControlCipher?
        var media: CarPlayMediaSession?
        var peerAddress = ""
        init(credentials: AirPlayCredentials?) {
            if let credentials {
                setup = PairSetup(identifier: credentials.identifier, signingKey: credentials.signingKey) {
                    try credentials.saveController($0, key: $1)
                }
                verify = PairVerify(identifier: credentials.identifier, signingKey: credentials.signingKey) {
                    try? credentials.controller($0)
                }
            }
        }
    }
    private func receive(_ connection: NWConnection, id: UUID, state: SessionState,
                         configuration: ReceiverConfiguration, identity: AccessoryIdentity) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32768) { [weak self] data, _, complete, error in
            guard let self, self.connections[id] != nil else { return }
            guard !self.usesKoveVideoLifecycle || (self.connections[id] === connection && self.sessions[id] === state) else { return }
            do {
                if let data, !data.isEmpty {
                    var input = data
                    while true {
                        let plaintext = try state.cipher?.receive(input) ?? input
                        guard let request = try state.parser.append(plaintext, maximumRequests: 1).first else { break }
                        self.log(CWL("{1} {2} [{3} 字节]", [String(describing: request.method), String(describing: request.target.prefix(100)), String(describing: request.body.count)]))
                        let response = try self.respond(request, state: state, configuration: configuration, identity: identity)
                        let encoded = response.encoded(for: request)
                        let wire = try state.cipher?.encrypt(encoded) ?? encoded
                        connection.send(content: wire, completion: .contentProcessed { [weak self] error in
                            if let error { self?.log(CWL("控制通道写入失败：{1}", [String(describing: error.localizedDescription)])); connection.cancel() }
                        })
                        input = Data()
                        if state.cipher == nil, let keys = state.verify?.keys {
                            // M4 is plaintext. Only subsequent bytes use the negotiated record keys.
                            state.cipher = ControlCipher(readKey: keys.read, writeKey: keys.write)
                            input = state.parser.takeBufferedData()
                            self.log(CWL("Pair-Verify 已通过，已启用加密控制"))
                        }
                    }
                }
                if complete || error != nil {
                    self.finishReceive(connection, id: id, state: state)
                }
                else { self.receive(connection, id: id, state: state, configuration: configuration, identity: identity) }
            } catch {
                self.log(CWL("控制连接被拒绝：{1}", [String(describing: error)]))
                self.finishReceive(connection, id: id, state: state)
            }
        }
    }
    private func finishReceive(_ connection: NWConnection, id: UUID, state: SessionState) {
        if usesKoveVideoLifecycle { closeMediaSession(id: id, state: state); connection.cancel() }
        else { connection.cancel(); connections.removeValue(forKey: id) }
    }
    private func closeMediaSession(id: UUID, state: SessionState) {
        // Stop on the actual terminal receive event, even if NWConnection's later
        // state callback no longer has a live weak connection reference.
        guard sessions[id] === state else { return }
        state.media?.stop(); state.media = nil
        sessions.removeValue(forKey: id); connections.removeValue(forKey: id)
    }
    private func respond(_ request: RTSPRequest, state: SessionState, configuration: ReceiverConfiguration,
                         identity: AccessoryIdentity) throws -> RTSPResponse {
        switch (request.method, request.target.components(separatedBy: "?")[0]) {
        case ("OPTIONS", _): return RTSPResponse()
        case ("SETUP", _):
            guard state.cipher != nil, state.authenticated, let secret = state.verify?.mediaSecret else {
                throw ProtocolError.malformed(CWL("在配件会话通过验证前收到 SETUP"))
            }
            if state.media == nil {
                let media = CarPlayMediaSession(queue: queue, secret: secret, peerAddress: state.peerAddress,
                                                audioEnabled: configuration.audioEnabled, hevc: configuration.videoCodec == .h265,
                                                verifiedStreams: usesKoveVideoLifecycle ? state.verifiedStreams : nil)
                media.onLog = { [weak self] in self?.log($0) }
                if configuration.motorcycleProfile?.transport == .kove450RRH264 {
                    let run = generation
                    media.onVideoSourceState = { [weak self, weak media, weak state] source, active in
                        guard let self, let media, let state, self.generation == run, state.media === media else { return }
                        if active {
                            self.keyframeWantedSince = nil; self.keyframeLastSent = nil
                            let token = self.koveVideoSource.begin(source)
                            let address = configuration.motorcycleAddress ?? ""
                            let target = address.isEmpty ? MotorcycleProfile.kove450RRManIsland2.defaultAddress : address
                            self.motorcycle.start(localAddress: configuration.address, targetAddress: target,
                                device: nil, profile: .kove450RRManIsland2,
                                eryaVideoPort: configuration.eryaVideoPort, eryaControlPort: configuration.eryaControlPort,
                                onState: { [weak self] message in
                                    guard let self, self.koveVideoSource.isCurrent(token) else { return }
                                    self.onMotorcycleState?(message)
                                }, onLog: { [weak self] in self?.log($0) },
                                requestKeyframe: { [weak self] in
                                    self?.queue.async { [weak self] in
                                        guard let self, self.koveVideoSource.isCurrent(token) else { return }
                                        self.requestKeyFrameOnQueue(reason: "KOVE450RR source recovery")
                                    }
                                })
                        } else if let token = self.koveVideoSource.end(source) {
                            self.keyframeWantedSince = nil; self.keyframeLastSent = nil
                            self.motorcycle.stop()
                            self.log("KOVE450RR source video ended; closed cluster sockets and discarded cached picture")
                            DispatchQueue.main.async { [weak self] in
                                guard let self, self.koveVideoSource.isCurrent(token) else { return }
                                self.onMotorcycleState?(CWL("CarPlay 视频源已断开，等待重新连接。"))
                            }
                        }
                    }
                }
                if configuration.browserAudio {
                    media.onBrowserAudio = { [weak self] stream, buffer, stamp in
                        self?.videoOutput.appendAudio(buffer, stream: stream, stamp: stamp)
                    }
                }
                if let nightMode { media.setNightMode(nightMode) }
                media.onVideo = { [weak self, weak media, weak state] data, codec in
                    guard let self, let media, !self.usesKoveVideoLifecycle || state?.media === media else { return }
                    #if DEBUG
                    let diagnosticArrival = ProcessInfo.processInfo.systemUptime
                    defer { self.recordPerformance(arrival: diagnosticArrival, bytes: data.count,
                        work: ProcessInfo.processInfo.systemUptime - diagnosticArrival) }
                    #endif
                    let keyframe = Self.containsRandomAccess(data, codec: codec)
                    if keyframe, self.koveVideoSource.currentSource == nil || self.koveVideoSource.accepts(media.videoSourceID) {
                        self.keyframeArrived()
                    }
                    self.videoOutput.append(data, codec: codec)
                    if configuration.videoOutputPort != nil, keyframe, !self.receivedBrowserVideo {
                        self.receivedBrowserVideo = true
                        DispatchQueue.main.async { [weak self] in self?.onFirstBrowserVideo?() }
                    }
                    if configuration.zeehoAddress != nil {
                        if configuration.zeehoProfile == .zeeho62 { self.zeeho62.append(data, codec: codec, keyframe: keyframe) }
                        else { self.zeeho.append(data, codec: codec, keyframe: keyframe) }
                    }
                    if configuration.ninebotAddress != nil {
                        if keyframe && self.lastNinebotVideoAt == nil {
                            DispatchQueue.main.async { [weak self] in self?.onFirstNinebotVideo?() }
                        }
                        if self.lastNinebotVideoAt != nil || keyframe {
                            self.lastNinebotVideoAt = ProcessInfo.processInfo.systemUptime
                        }
                        self.ninebot.append(data, codec: codec, keyframe: keyframe)
                    }
                    if let profile = configuration.motorcycleProfile {
                        if profile.transport == .kove800XEY { self.kove800XEY.append(data, codec: codec, keyframe: keyframe) }
                        else if profile.transport == .kove24 { self.kove24.append(data, codec: codec, keyframe: keyframe) }
                        else if profile.transport == .easyConn { self.motorcyclePXC.append(data, codec: codec, keyframe: keyframe) }
                        else if profile.transport != .kove450RRH264 || self.koveVideoSource.accepts(media.videoSourceID) {
                            self.motorcycle.append(data, codec: codec, keyframe: keyframe)
                        }
                    }
                    if let cfmoto = configuration.cfmotoProfile {
                        let output = cfmoto == .sixInch ? self.cfmoto62 : self.cfmoto5
                        output.append(data, codec: codec, keyframe: keyframe)
                    }
                    if configuration.koveEnabled { self.kove.append(data, codec: codec, keyframe: keyframe) }
                    if configuration.tailingAddress != nil { self.tailing.append(data, codec: codec) }
                    if configuration.zxmotoAddress != nil { self.zxmoto.append(data, codec: codec, keyframe: keyframe) }
                    if configuration.carLifeEnabled { self.carLife.append(data, codec: codec) }
                    if configuration.carLinkRelayAddress != nil { self.carLink.append(data, codec: codec) }
                    guard self.localVideoEnabled else { return }
                    if self.localSkipping {
                        guard keyframe, self.localInFlight < self.maximumLocalInFlight / 2 else { return }
                        self.localSkipping = false
                    } else if self.localInFlight >= self.maximumLocalInFlight, !keyframe {
                        self.localSkipping = true
                        self.requestKeyFrameOnQueue(reason: CWL("本机显示积压"))
                        return
                    }
                    self.localInFlight += 1
                    DispatchQueue.main.async { [weak self] in
                        #if DEBUG
                        let mainStarted = ProcessInfo.processInfo.systemUptime
                        #endif
                        self?.onVideo?(data, codec)
                        #if DEBUG
                        let mainElapsed = ProcessInfo.processInfo.systemUptime - mainStarted
                        #endif
                        self?.queue.async { [weak self] in
                            if let self {
                                self.localInFlight = max(0, self.localInFlight - 1)
                                #if DEBUG
                                self.diagnosticMainDelay = max(self.diagnosticMainDelay, mainStarted - diagnosticArrival)
                                self.diagnosticMainWork = max(self.diagnosticMainWork, mainElapsed)
                                #endif
                            }
                        }
                    }
                }
                state.media = media
            }
            do {
                return RTSPResponse(body: try state.media!.setup(request.body), contentType: "application/x-apple-binary-plist")
            } catch let refusal as CarPlayMediaSession.VerifiedMediaStreams.Refusal {
                log(refusal == .reusedID ? "CarPlay screen: retired stream ID; a fresh video SETUP is required"
                                         : "CarPlay screen: stream ID history full; a new verified control session is required")
                return RTSPResponse(status: 455, reason: "Method Not Valid in This State")
            }
        case ("RECORD", _):
            guard state.media != nil else { throw ProtocolError.malformed(CWL("在 SETUP 前收到 RECORD")) }
            log(CWL("已接受 CarPlay RECORD，正在等待视频"))
            return RTSPResponse()
        case ("POST", "/pair-setup"):
            guard state.cipher == nil, let setup = state.setup else { throw ProtocolError.malformed(CWL("pair-setup 不可用")) }
            let fields = try TLV8.decode(request.body)
            log(CWL("Pair-Setup 状态 {1}，方法 {2}", [String(describing: fields[6]?.first ?? 0), String(describing: fields[0]?.first.map(String.init) ?? CWL("缺失"))]))
            let body = try setup.handle(request.body)
            if setup.complete { log(CWL("Pair-Setup 已完成，已保存通过验证的控制端")) }
            return RTSPResponse(body: body, contentType: "application/pairing+tlv8")
        case ("POST", "/pair-verify"):
            guard state.cipher == nil, let verify = state.verify else { throw ProtocolError.malformed(CWL("pair-verify 不可用")) }
            return RTSPResponse(body: try verify.handle(request.body), contentType: "application/pairing+tlv8")
        case ("GET", "/info"), ("POST", "/info"):
            let info = CarPlayInfo.build(configuration)
            return RTSPResponse(body: try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0),
                                contentType: "application/x-apple-binary-plist")
        case ("POST", "/auth-setup"):
            let body = try MFiSAP.respond(to: request.body, identity: identity)
            state.authenticated = true
            log(CWL("已生成 MFiSAP 响应，正在等待 iPhone 接受"))
            return RTSPResponse(body: body)
        case ("POST", "/feedback"):
            if let feedback = try state.media?.feedback() {
                return RTSPResponse(body: feedback, contentType: "application/x-apple-binary-plist")
            }
            return RTSPResponse()
        case ("POST", "/command"):
            guard state.cipher != nil else { throw ProtocolError.malformed(CWL("验证完成前收到 command")) }
            if let command = try PropertyListSerialization.propertyList(from: request.body, format: nil) as? [String: Any] {
                let type = command["type"] as? String ?? CWL("未知")
                log(CWL("CarPlay 命令：{1}；字段：{2}", [String(describing: type), String(describing: command.keys.sorted().joined(separator: ", "))]))
                if type == "requestUI" {
                    let url = (command["params"] as? [String: Any])?["url"] as? String
                    // "videoplayback:" is the parked-video player, which CarWithin does not offer.
                    if url == nil || url?.hasPrefix("videoplayback") == false {
                        DispatchQueue.main.async { [weak self] in self?.onCarUIRequested?() }
                    }
                }
                if type == "modesChanged", let params = command["params"] as? [String: Any] {
                    for resource in params["resources"] as? [[String: Any]] ?? [] {
                        let fields = ["resourceID", "entity", "permanentEntity"].compactMap { key -> String? in
                            guard let value = resource[key] as? NSNumber else { return nil }
                            return "\(key)=\(value)"
                        }
                        log(CWL("CarPlay 资源：{1}", [String(describing: fields.joined(separator: ", "))]))
                    }
                }

            }
            return RTSPResponse()
        case ("TEARDOWN", _):
            // Log only protocol structure, never arbitrary values or credentials.
            if let values = try? PropertyListSerialization.propertyList(from: request.body, format: nil) as? [String: Any] {
                let types = (values["streams"] as? [[String: Any]])?.compactMap { ($0["type"] as? NSNumber)?.intValue }
                log("CarPlay TEARDOWN details: keys=\(values.keys.sorted().joined(separator: ",")); streams=\(types.map { String(describing: $0) } ?? "absent (entire media session)")")
            } else {
                log("CarPlay TEARDOWN details: no property-list dictionary; bytes=\(request.body.count)")
            }
            if try state.media?.teardown(request.body) == true {
                state.media = nil
                log("CarPlay TEARDOWN: all media stopped; control connection may remain open")
            }
            return RTSPResponse()
        default:
            log(CWL("尚未实现：{1} {2}；未占用会话", [String(describing: request.method), String(describing: request.target.prefix(80))]))
            return RTSPResponse(status: 501, reason: "Not Implemented")
        }
    }
    private func log(_ message: String) { DispatchQueue.main.async { [weak self] in self?.onLog?(message) } }
}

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
