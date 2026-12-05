import UIKit

/// 凯越定制的日志页增强：2000 行 + 暂停自动滚动。
///
/// 设计原则：**不改上游 `ReceiverViewController`**。上游的 `log(_:)` 只保留 200 条并
/// 每次强制滚到底部，这两点都在上游文件里。这里用运行时方法替换（swizzle）
/// 接管 `log(_:)`，自己维护一份 2000 条缓冲并控制滚动，上游其余行为
/// （`LocalDiagnosticLog`、`NSLog`）保持不动。
enum KoveLogStore {
    nonisolated(unsafe) private(set) static var lines: [String] = []
    nonisolated(unsafe) private static let limit = 2000

    static func append(_ line: String) {
        lines.append(line)
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
    }

    static var joined: String { lines.joined(separator: "\n") }
}

/// 日志页自动滚动的暂停控制。
/// 只在日志页可见时生效，不影响其他页面。
final class KoveLogScrollPause: NSObject {
    nonisolated(unsafe) static var isPaused = false
    nonisolated(unsafe) private static weak var activeView: UITextView?

    private static func install() {
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { _ in isPaused = false }
    }

    /// 一次性安装：交换 `log(_:)` + 准备暂停手势。由 App 启动时调用。
    static func installIfNeeded() {
        guard !isInstalled else { return }
        isInstalled = true
        install()

        // 上游 log(_:) 是 private，无法用 #selector，只能按 Objective-C 选择器名取
        let originalName = Selector(("log:"))
        let replacementName = Selector(("koveLog:"))
        guard let original = class_getInstanceMethod(ReceiverViewController.self, originalName),
              let replacement = class_getInstanceMethod(ReceiverViewController.self, replacementName)
        else { return }
        method_exchangeImplementations(original, replacement)
    }

    nonisolated(unsafe) private static var isInstalled = false

    /// 绑定当前显示的日志视图（由日志页在 onAppear 时调用）。
    static func bind(_ view: UITextView) {
        activeView = view
        isPaused = false
        attachGestures(to: view)
    }

    private static func attachGestures(to view: UITextView) {
        let longPress = UILongPressGestureRecognizer(target: KoveLogScrollPause.self,
                                                     action: #selector(KoveLogScrollPause.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.25
        longPress.cancelsTouchesInView = false
        view.addGestureRecognizer(longPress)

        let tap = UITapGestureRecognizer(target: KoveLogScrollPause.self, action: #selector(KoveLogScrollPause.handleTap(_:)))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
    }

    @objc private class func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        isPaused = true
        toast("已暂停滚动，松开手指后可点一下恢复")
    }

    @objc private class func handleTap(_ gesture: UITapGestureRecognizer) {
        guard isPaused else { return }
        isPaused = false
        refreshIfVisible()
    }

    /// 有新日志时调用：未暂停才滚到底部。
    static func refreshIfVisible() {
        guard let view = activeView, view.window != nil, !isPaused else { return }
        guard let text = view.text, !text.isEmpty else { return }
        view.scrollRangeToVisible(NSRange(location: text.utf16.count - 1, length: 1))
    }

    private static func toast(_ text: String) {
        guard let view = activeView, let host = view.window?.rootViewController else { return }
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .white
        label.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        label.textAlignment = .center
        label.numberOfLines = 0
        label.layer.cornerRadius = 8
        label.clipsToBounds = true
        label.alpha = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        host.view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: host.view.centerXAnchor),
            label.bottomAnchor.constraint(equalTo: host.view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
            label.widthAnchor.constraint(lessThanOrEqualTo: host.view.widthAnchor, multiplier: 0.85)
        ])
        UIView.animate(withDuration: 0.2) { label.alpha = 1 } completion: { _ in
            UIView.animate(withDuration: 0.3, delay: 1.2) { label.alpha = 0 } completion: { _ in label.removeFromSuperview() }
        }
    }
}

extension ReceiverViewController {
    /// 运行时接管 `log(_:)`：仍调用上游原实现，但额外把整行写进 2000 条缓冲，
    /// 并只在未暂停时滚到底部。App 启动时调用一次即可。
    @objc fileprivate dynamic func koveLog(_ message: String) {
        koveLog(message)                       // 交换后此行调用上游原实现
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        KoveLogStore.append("\(stamp)  \(message)")
        KoveLogScrollPause.refreshIfVisible()
    }
}
