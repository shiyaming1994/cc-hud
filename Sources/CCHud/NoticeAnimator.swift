import AppKit
import SwiftUI
import CCHudCore

/// 通知动画调度：外部用 `cc-hud-emit notice` 发来的通知，在焦点屏中央播一段全屏动画。
/// 排队 + 合并（同完成动画）：等闸门期间来的通知并进这一批；播放期间来的先攒着，播完当成下一批接着播。
/// 要播之前先过全屏动画闸门，和完成动画排队，绝不叠在一起。动画窗口按需创建、播完即毁。
/// 不做焦点静默：通知和会话无关，正看着哪个终端都该提示。
///
/// 悬停保持：每帧按真实流逝的毫秒数、鼠标在不在卡片上推进时间轴（NoticeTimeline），视图只按 t 画。
///
/// 闸门约定：拿到闸门以后，每条收尾路径都要让出去——播完、reset()（菜单里关掉也走它）、
/// 放行那一刻开关已关 / 没东西可播 / 拿不到屏幕。漏一条，之后的全屏动画（包括完成动画）全都播不了。
@MainActor
final class NoticeAnimator {
    static let enabledKey = "notice.animationEnabled"
    /// 默认开启
    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static func setEnabled(_ on: Bool) { UserDefaults.standard.set(on, forKey: enabledKey) }

    /// 在闸门里的 owner 名，固定不变
    private static let gateOwner = "notice"
    /// 占位动画的时间轴（毫秒）：0.5 秒展开完，2.2 秒开始退场，2.6 秒播完
    private static let timeline = NoticeTimeline(revealEnd: 500, exitStart: 2200, total: 2600)
    /// 多久醒来推一帧。t 按实际流逝的时间推进，醒得早晚只影响流畅度，不影响播放速度
    private static let frameInterval: Duration = .milliseconds(16)

    private let gate: FullscreenGate
    private var queue: [NoticePayload] = []
    /// 已进入播放流程：在等闸门，或正在播。到播完、让出闸门才复位；期间新到的通知只进 queue。
    private var busy = false
    private var panel: NSPanel?
    private var model: NoticePlaybackModel?
    private var playTask: Task<Void, Never>?
    private var hoverMonitors: [Any] = []
    private var isHovering = false
    /// 动画播放在哪块屏：闸门放行那一刻采样，跟随用户焦点屏（FocusedScreen.current）
    var screenProvider: () -> NSScreen? = { nil }

    init(gate: FullscreenGate) {
        self.gate = gate
    }

    func trigger(_ n: NoticePayload) {
        guard Self.enabled else { return }
        queue.append(n)
        pump()
    }

    /// 中断当前播放 + 撤掉排队的请求 + 清空队列，立即回到无动画态。菜单里关掉开关也走这里。
    func reset() {
        queue.removeAll()
        teardown()
        busy = false
        // 自己的状态收拾完再动闸门：release 会当场叫起排队的下一个全屏动画。
        // 还在排队就撤掉请求；正占着（在播）就让出去（不是占用者时 release 会被闸门忽略）。
        gate.cancelPending(Self.gateOwner)
        gate.release(Self.gateOwner)
    }

    private func pump() {
        guard !busy, !queue.isEmpty else { return }
        guard Self.enabled else { queue.removeAll(); return }
        busy = true
        // 强捕获闸门、弱捕获自己：动画器没了也得把闸门让出去
        let gate = self.gate, owner = Self.gateOwner
        gate.acquire(owner) { [weak self] in
            guard let self else { gate.release(owner); return }
            self.play()
        }
    }

    /// 闸门放行的那一刻才查开关、取屏幕、取走队列：等闸门期间开关可能被关掉、
    /// 又来了几条通知（并进这一批），都以这一刻为准。
    private func play() {
        guard Self.enabled, !queue.isEmpty,
              let screen = screenProvider() ?? NSScreen.main ?? NSScreen.screens.first else {
            // 不播（开关已关 / 没东西可播 / 拿不到屏幕）：清掉队列，当场让出闸门
            queue.removeAll()
            busy = false
            gate.release(Self.gateOwner)
            return
        }
        let notices = queue
        queue.removeAll()
        let model = NoticePlaybackModel(timeline: Self.timeline)
        show(notices, model: model, on: screen)
        playTask = runClock(model)
    }

    /// 逐帧推进时间轴，播完收尾。
    private func runClock(_ model: NoticePlaybackModel) -> Task<Void, Never> {
        // 强捕获闸门、弱捕获自己：动画器没了也得把闸门让出去
        let gate = self.gate, owner = Self.gateOwner, interval = Self.frameInterval
        return Task { @MainActor [weak self] in
            // 挂起时钟：机器睡眠期间不计时，合盖再打开接着播剩下的，不会一醒来就跳到结尾
            let clock = SuspendingClock()
            var last = clock.now
            while true {
                try? await Task.sleep(for: interval)
                // try? 会吞掉 reset() 的取消，被取消的 task 照样醒来往下跑。reset() 已经收拾好现场，
                // 新一轮可能已经开播、占着同名的闸门：这里再往下走，会拆掉新一轮的窗口、让掉它的闸门。
                guard !Task.isCancelled else { return }
                guard let self else { gate.release(owner); return }
                let now = clock.now
                var timeline = model.timeline
                timeline.tick((now - last).milliseconds, hovering: self.isHovering)
                last = now
                // 悬停停住时 t 不变：不写回，免得每帧白白触发重画
                if timeline != model.timeline { model.timeline = timeline }
                if timeline.finished {
                    self.finishBatch()
                    return
                }
            }
        }
    }

    /// 这一批播完：拆窗口 → 让出闸门 → 播放期间攒下的通知重新排闸门，当成下一批播。
    private func finishBatch() {
        teardown()
        busy = false
        gate.release(Self.gateOwner)
        pump()
    }

    private func show(_ notices: [NoticePayload], model: NoticePlaybackModel, on screen: NSScreen) {
        let root = NoticeStage(notices: notices, model: model)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        let frame = screen.frame
        let panel = NSPanel(contentRect: frame,
                            styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true        // 初始穿透；鼠标移到卡片上时临时关掉(见 updateHover)，让卡片吃点击、不漏到后面
        panel.acceptsMouseMovedEvents = true   // 关穿透后仍要收到 mouseMoved，才能检测"离开卡片"
        panel.hidesOnDeactivate = false
        panel.contentView = NSHostingView(rootView: root)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        self.panel = panel
        self.model = model

        // 悬停保持：全局+本地监听鼠标移动（同 BurnoutAlertController——只判定位置、不抢事件，保持点击穿透）
        let mask: NSEvent.EventTypeMask = [.mouseMoved]
        let gMon = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateHover(at: NSEvent.mouseLocation) }
        }
        let lMon = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] e in
            MainActor.assumeIsolated { self?.updateHover(at: NSEvent.mouseLocation) }
            return e
        }
        if let gMon { hoverMonitors.append(gMon) }
        if let lMon { hoverMonitors.append(lMon) }
    }

    /// 鼠标是否停在卡片上：屏幕坐标(左下原点) → SwiftUI 全局坐标(左上原点，即 cardRect 所在系)。
    /// 全屏面板 origin = 屏 origin，与 BurnoutAlertController.updateHover 同法。
    private func updateHover(at point: NSPoint) {
        guard let panel, let rect = model?.cardRect, rect != .zero else { isHovering = false; return }
        isHovering = rect.contains(panel.frame.windowContentPoint(fromScreen: point))
        panel.ignoresMouseEvents = !isHovering   // 停在卡片上→卡片吃点击(不穿透到后面)；离开→恢复穿透
    }

    private func teardown() {
        playTask?.cancel()
        playTask = nil
        for m in hoverMonitors { NSEvent.removeMonitor(m) }
        hoverMonitors.removeAll()
        isHovering = false
        panel?.orderOut(nil)
        panel = nil
        model = nil
    }
}

/// 播放状态（@Observable）：animator 每帧推进 timeline、视图按 t 画；视图把卡片矩形写回 cardRect。
@MainActor @Observable final class NoticePlaybackModel {
    /// 这一批的时间轴
    var timeline: NoticeTimeline
    /// 卡片在 SwiftUI 全局坐标（左上原点）的矩形，由卡片上报，供 animator 做悬停命中判定
    var cardRect: CGRect = .zero

    init(timeline: NoticeTimeline) {
        self.timeline = timeline
    }
}

/// 把模型里的 t 接给卡片：t 每帧在变，这一层跟着重算；卡片本身只是 t 的函数
private struct NoticeStage: View {
    let notices: [NoticePayload]
    var model: NoticePlaybackModel

    var body: some View {
        NoticeCardView(notices: notices, t: model.timeline.t, model: model)
    }
}

private extension Duration {
    var milliseconds: Double {
        let c = components
        return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
    }
}
