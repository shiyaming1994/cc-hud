import AppKit
import SwiftUI
import CCHudCore

/// 完成动画调度：排队 + 合并（动画播放期间到达的完成累积，播完合并成一条），绝不叠加。
/// 动画窗口按需创建、播完即毁——无动画时零常驻成本。
/// 要播之前先过全屏动画闸门：闸门被别的全屏动画占着就排队等，轮到了才真正播。
@MainActor
final class CompletionAnimator {
    static let styleKey = "completion.style"   // off | a | b | c（默认 a）
    /// 在闸门里的 owner 名，固定不变
    private static let gateOwner = "completion"

    private let gate: FullscreenGate
    private var queue: [CompletionItem] = []
    /// 已进入播放流程：在等闸门，或正在播。到播完、让出闸门才复位；期间新到的完成只进 queue。
    private var busy = false
    private var panel: NSPanel?
    private var model: PlaybackModel?
    private var playTask: Task<Void, Never>?
    /// 动画播放在哪块屏：show() 那一刻采样，跟随用户焦点屏（FocusedScreen.current）
    var screenProvider: () -> NSScreen? = { nil }

    var style: String {
        get { UserDefaults.standard.string(forKey: Self.styleKey) ?? "a" }
        set { UserDefaults.standard.set(newValue, forKey: Self.styleKey) }
    }

    init(gate: FullscreenGate) {
        self.gate = gate
    }

    func trigger(_ item: CompletionItem) {
        guard style != "off" else { return }
        queue.append(item)
        pump()
    }

    /// 切换预览等场景：中断当前播放 + 清空队列，立即回到无动画态（防快速重触发时叠加）
    func reset() {
        playTask?.cancel()
        playTask = nil
        queue.removeAll()
        teardown()
        busy = false
        // 自己的状态收拾完再动闸门：release 会当场叫起排队的下一个全屏动画。
        // 还在排队就撤掉请求；正占着就让出去（不是占用者时 release 会被闸门忽略）。
        // 预览路径是 reset() 后马上 trigger()，这里不让出的话新的一轮永远等不到闸门。
        gate.cancelPending(Self.gateOwner)
        gate.release(Self.gateOwner)
    }

    private func pump() {
        guard !busy, !queue.isEmpty else { return }
        guard style != "off" else { queue.removeAll(); return }
        busy = true
        gate.acquire(Self.gateOwner) { [weak self] in self?.play() }
    }

    /// 闸门放行的那一刻才取样式、算时长、取走队列：等闸门期间样式可能被改掉、
    /// 又来了几条完成（并进这一次播放），都以这一刻为准。
    private func play() {
        let style = self.style
        guard style != "off", !queue.isEmpty else {
            // 没东西可播：立刻把闸门让出去，不然后面排队的动画永远播不了
            queue.removeAll()
            busy = false
            gate.release(Self.gateOwner)
            return
        }
        let items = queue
        queue.removeAll()

        let dur = Self.duration(style: style, items: items)
        let leave = Self.leaveSeconds(style: style)
        show(style: style, items: items)

        playTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int((dur - leave) * 1000)))
            // try? 会吞掉 reset() 的取消，被取消的 task 照样醒来往下跑。reset() 已经收拾好现场，
            // 它的新一轮可能已经开播、占着同名的闸门：这里再往下走，会拆掉新一轮的窗口、让掉它的闸门。
            guard !Task.isCancelled else { return }
            self?.model?.leaving = true
            try? await Task.sleep(for: .milliseconds(Int(leave * 1000) + 60))
            guard !Task.isCancelled else { return }
            self?.teardown()
            self?.busy = false
            self?.gate.release(Self.gateOwner)
            self?.pump()
        }
    }

    private func show(style: String, items: [CompletionItem]) {
        let model = PlaybackModel()
        self.model = model
        let root = Group {
            switch style {
            case "b": AnyView(VarBView(items: items, model: model))
            case "c": AnyView(VarCView(items: items, model: model))
            default: AnyView(VarAView(items: items, model: model))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        let screen = screenProvider() ?? NSScreen.main ?? NSScreen.screens.first
        let frame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panel = NSPanel(contentRect: frame,
                            styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true        // 点击穿透：对正常操作零影响
        panel.hidesOnDeactivate = false
        panel.contentView = NSHostingView(rootView: root)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        self.panel = panel
    }

    private func teardown() {
        panel?.orderOut(nil)
        panel = nil
        model = nil
    }

    // ---- 时长（移植自原型 durationFor / LEAVE_MS）----
    static func duration(style: String, items: [CompletionItem]) -> Double {
        let n = items.count
        switch style {
        case "b":
            let charMs = n > 1 ? 0.016 : 0.026
            let chars = items.reduce(0) { $0 + "✓ \($1.name) · \($1.verb) · \($1.time)".count }
            return min(2.5, 0.48 + Double(chars) * charMs + 0.75 + 0.7)
        case "c":
            return 2.0
        default:
            return n > 1 ? 2.4 : 2.1
        }
    }
    static func leaveSeconds(style: String) -> Double {
        switch style {
        case "b": return 0.78
        case "c": return 0.42
        default: return 0.38
        }
    }
}
