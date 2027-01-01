import Network
import UIKit

extension ReceiverViewController {

    // MARK: 凯越输出设置

    func koveInt(_ field: UITextField, default fallback: Int) -> Int {
        Int((field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? fallback
    }

    func koveCanvasSize() -> (width: Int, height: Int) {
        let w = min(2560, max(320, koveInt(koveCanvasWidthField, default: 592)))
        let h = min(2560, max(320, koveInt(koveCanvasHeightField, default: 800)))
        return (w & ~1, h & ~1)
    }

    func koveSafeHeightValue() -> Int {
        let canvas = koveCanvasSize()
        return min(canvas.height, max(240, koveInt(koveSafeHeightField, default: min(770, canvas.height))))
    }

    func configureKoveSettings() {
        let defaults = UserDefaults.standard
        koveCanvasWidthField.text = String(defaults.object(forKey: "koveCanvasWidth") as? Int ?? 592)
        koveCanvasHeightField.text = String(defaults.object(forKey: "koveCanvasHeight") as? Int ?? 800)
        koveSafeHeightField.text = String(defaults.object(forKey: "koveSafeHeight") as? Int ?? 770)
        koveWeatherSwitch.isOn = defaults.object(forKey: "koveWeatherEnabled") as? Bool ?? true
        koveAutoStartSwitch.isOn = defaults.object(forKey: "koveAutoStart") as? Bool ?? false
        koveAutoStopSwitch.isOn = defaults.object(forKey: "koveAutoStop") as? Bool ?? false
        for field in [koveCanvasWidthField, koveCanvasHeightField, koveSafeHeightField] {
            field.keyboardType = .numberPad
            field.addTarget(self, action: #selector(koveSettingsChanged), for: .editingDidEnd)
        }
        koveSafePreset.addTarget(self, action: #selector(koveSafePresetChanged), for: .valueChanged)
        koveWeatherSwitch.addTarget(self, action: #selector(koveWeatherChanged), for: .valueChanged)
        koveAutoStartSwitch.addTarget(self, action: #selector(koveAutoStartChanged), for: .valueChanged)
        koveAutoStopSwitch.addTarget(self, action: #selector(koveAutoStopChanged), for: .valueChanged)
        koveWarningLabel.font = .preferredFont(forTextStyle: .footnote)
        koveWarningLabel.textColor = .systemOrange
        koveWarningLabel.numberOfLines = 0
        let safe = koveSafeHeightValue()
        koveSafePreset.selectedSegmentIndex = safe == 800 ? 0 : (safe == 770 ? 1 : 2)
        koveSafeHeightField.isEnabled = koveSafePreset.selectedSegmentIndex == 2
        updateKoveWarning()
    }

    func updateKoveWarning() {
        let size = koveCanvasSize()
        let safe = koveSafeHeightValue()
        if size.width != 592 || size.height != 800 {
            koveWarningLabel.text = CWL("⚠ 凯越 800X 应保持 592×800；改动画布可能与车机 OK 不一致，出现拉伸/裁切。")
        } else if safe != 770 {
            koveWarningLabel.text = CWL("安全区高 {1}；车机底部状态栏约 30px，推荐 770。", [String(describing: safe)])
        } else {
            koveWarningLabel.text = CWL("画布 592×800，CarPlay 可视区 592×770。")
        }
    }

    @objc func koveSafePresetChanged() {
        switch koveSafePreset.selectedSegmentIndex {
        case 0: koveSafeHeightField.text = String(koveCanvasSize().height)
        case 1: koveSafeHeightField.text = String(min(770, koveCanvasSize().height))
        default:
            // 自定义：先让用户输入，不立即按 770 回弹到预设。
            koveSafeHeightField.isEnabled = true
            return
        }
        koveSafeHeightField.isEnabled = false
        saveKoveSettings()
    }

    @objc func koveSettingsChanged() { saveKoveSettings() }

    @objc func koveWeatherChanged() {
        UserDefaults.standard.set(koveWeatherSwitch.isOn, forKey: "koveWeatherEnabled")
        if running { statusLabel.text = CWL("天气/海拔开关将在重启 CarPlay 后生效。") }
        reloadVisibleSettings()
    }

    func saveKoveSettings() {
        let size = koveCanvasSize()
        let preset = koveSafePreset.selectedSegmentIndex
        if preset == 0 { koveSafeHeightField.text = String(size.height) }
        if preset == 1 { koveSafeHeightField.text = String(min(770, size.height)) }
        let safe = koveSafeHeightValue()
        koveCanvasWidthField.text = String(size.width)
        koveCanvasHeightField.text = String(size.height)
        koveSafeHeightField.text = String(safe)
        koveSafePreset.selectedSegmentIndex = preset
        koveSafeHeightField.isEnabled = preset == 2
        let defaults = UserDefaults.standard
        defaults.set(size.width, forKey: "koveCanvasWidth")
        defaults.set(size.height, forKey: "koveCanvasHeight")
        defaults.set(safe, forKey: "koveSafeHeight")
        defaults.set(koveWeatherSwitch.isOn, forKey: "koveWeatherEnabled")
        defaults.set(koveAutoStartSwitch.isOn, forKey: "koveAutoStart")
        defaults.set(koveAutoStopSwitch.isOn, forKey: "koveAutoStop")
        updateKoveWarning()
        if running {
            statusLabel.text = CWL("凯越输出设置已保存；重启 CarPlay 后生效。")
        } else {
            updateVideoAspect()
        }
        reloadVisibleSettings()
    }

    // MARK: 凯越自动化

    @objc func koveAutoStartChanged() {
        saveKoveSettings()
        if koveAutoStartSwitch.isOn {
            koveAutoStartSuppressed = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.attemptKoveAutoStart(reason: "自动启动开关打开")
            }
        }
    }

    @objc func koveAutoStopChanged() {
        saveKoveSettings()
        if !koveAutoStopSwitch.isOn { koveAutoStopFailures = 0 }
    }

    func isKoveSubnet() -> Bool {
        guard let ip = ReceiverConfiguration.wifiIPv4Address() else { return false }
        return ip.hasPrefix("192.168.13.")
    }

    func attemptKoveAutoStart(reason: String) {
        guard koveAutoStartSwitch.isOn, outputMode == .kove, modeControl.selectedSegmentIndex == 1,
              !running, !waitingForNetwork, !koveAutoStartInFlight, !koveAutoStartSuppressed,
              UIApplication.shared.applicationState == .active, identity != nil,
              Date().timeIntervalSince(koveAutoStartLastAttempt) >= 3,
              isKoveSubnet() else { return }
        koveAutoStartLastAttempt = Date()
        koveAutoStartInFlight = true
        log(CWL("自动启动：检测到 192.168.13.x（{1}），探测车机…", [String(describing: reason)]))
        probeKove { [weak self] reachable in
            guard let self else { return }
            self.koveAutoStartInFlight = false
            guard reachable else {
                self.log(CWL("自动启动：11113 无响应，先不启动"))
                return
            }
            guard self.koveAutoStartSwitch.isOn, !self.koveAutoStartSuppressed,
                  !self.running, !self.waitingForNetwork,
                  self.outputMode == .kove, self.modeControl.selectedSegmentIndex == 1 else { return }
            self.loadWiFiPassword()
            if self.needsNetworkDetails, !self.openNetworkSwitch.isOn,
               (self.passwordField.text ?? "").isEmpty {
                self.log(CWL("自动启动跳过：没有可用的 Wi-Fi 密码"))
                return
            }
            self.log(CWL("自动启动：车机 Wi-Fi 已确认，启动本机 CarPlay"))
            self.toggleReceiver()
        }
    }

    func probeKove(timeout: TimeInterval = 1.5, completion: @escaping (Bool) -> Void) {
        guard let port = NWEndpoint.Port(rawValue: 11113) else { completion(false); return }
        let connection = NWConnection(host: NWEndpoint.Host("192.168.13.1"), port: port, using: .tcp)
        let lock = NSLock()
        var finished = false
        func finish(_ ok: Bool) {
            lock.lock()
            if finished { lock.unlock(); return }
            finished = true
            lock.unlock()
            connection.cancel()
            DispatchQueue.main.async { completion(ok) }
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: finish(true)
            case .failed, .cancelled: finish(false)
            default: break
            }
        }
        connection.start(queue: DispatchQueue(label: "CarWithin.koveProbe"))
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(false) }
    }

    func stopKoveForNetworkLossIfNeeded() {
        guard running, outputMode == .kove, modeControl.selectedSegmentIndex == 1,
              koveAutoStopSwitch.isOn else { return }
        log(CWL("自动停止：车机 Wi-Fi 已断开"))
        stop()
    }

    func checkKoveNetworkWhileRunning() {
        guard running, outputMode == .kove, modeControl.selectedSegmentIndex == 1,
              koveAutoStopSwitch.isOn else {
            koveAutoStopFailures = 0
            return
        }
        if isKoveSubnet() {
            koveAutoStopFailures = 0
            return
        }
        koveAutoStopFailures += 1
        log(CWL("自动停止检查：本机 IP 已离开 192.168.13.x（{1}/2）", [String(describing: koveAutoStopFailures)]))
        if koveAutoStopFailures >= 2 {
            log(CWL("自动停止：车机 Wi-Fi 已断开"))
            stop()
        }
    }

    func koveOutputSections() -> [SettingsSection] {
        let size = koveCanvasSize()
        let safe = koveSafeHeightValue()
        return [
            SettingsSection(CWL("画面"), footer: CWL("编码画布必须与车机 OK 参数一致；CarPlay 安全区只影响系统 UI 的可用高度。"), [
                .field(CWL("编码画布宽"), koveCanvasWidthField, placeholder: "592"),
                .field(CWL("编码画布高"), koveCanvasHeightField, placeholder: "800"),
                .note(koveWarningLabel),
                .control(CWL("CarPlay 安全区"), koveSafePreset),
                .field(CWL("安全区高"), koveSafeHeightField, placeholder: "770"),
                .info(CWL("CarPlay 可视区"), "\(size.width)×\(safe)")
            ]),
            SettingsSection(CWL("天气/海拔"), footer: CWL("定位每分钟一次、天气每 15 分钟查询一次，每分钟向车机推送一次最新海拔与天气；关闭后不再发送。"), [
                .control(CWL("发送天气/海拔"), koveWeatherSwitch)
            ]),
            SettingsSection(CWL("自动化"), footer: CWL("仅本机 CarPlay + 凯越输出、App 在前台时生效。通过 192.168.13.x 和 11113 探测车机，不依赖 SSID。"), [
                .control(CWL("连接车机 Wi-Fi 自动启动"), koveAutoStartSwitch),
                .control(CWL("断开后自动停止"), koveAutoStopSwitch)
            ]),
            SettingsSection(CWL("工具"), [
                .page(CWL("查看日志"), icon: ("doc.text.magnifyingglass", .systemBlue)) { [unowned self] in self.logPage() },
                .action(CWL("导出日志"), icon: ("square.and.arrow.up", .systemTeal)) { [unowned self] in self.exportLog() },
                .action(CWL("显示测试图"), icon: ("rectangle.grid.2x2", .systemPurple)) { [unowned self] in self.showKoveTestPattern() },
                .action(CWL("恢复默认"), icon: ("arrow.counterclockwise", .systemOrange), destructive: true) { [unowned self] in self.restoreKoveDefaults() }
            ])
        ]
    }

    func showKoveTestPattern() {
        guard running, outputMode == .kove else { alert(CWL("请先启动凯越输出"), CWL("测试图需要车机已连接并收到 OK 参数。")); return }
        receiver.showKoveTestPattern()
        statusLabel.text = CWL("已发送 10 秒测试图：592×800，安全区 770。")
    }

    func exportLog() {
        let text = KoveLogStore.lines.isEmpty ? lines.joined(separator: "\n") : KoveLogStore.joined
        guard !text.isEmpty else { alert(CWL("暂无日志"), CWL("启动一次 CarPlay 后再导出。")); return }
        let controller = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        if let popover = controller.popoverPresentationController { popover.sourceView = view; popover.sourceRect = view.bounds }
        present(controller, animated: true)
    }

    func restoreKoveDefaults() {
        koveCanvasWidthField.text = "592"
        koveCanvasHeightField.text = "800"
        koveSafeHeightField.text = "770"
        koveSafePreset.selectedSegmentIndex = 1
        koveSafeHeightField.isEnabled = false
        koveWeatherSwitch.isOn = true
        koveAutoStartSwitch.isOn = false
        koveAutoStopSwitch.isOn = false
        saveKoveSettings()
        alert(CWL("已恢复默认"), running ? CWL("重启 CarPlay 后使用 592×800 / 可视区 592×770。") : CWL("画布 592×800，CarPlay 可视区 592×770。"))
    }
}
