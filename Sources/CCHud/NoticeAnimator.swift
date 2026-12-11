import AppKit
import SwiftUI
import CCHudCore

/// 通知动画调度：外部用 `cc-hud-emit notice` 发来的通知，在焦点屏中央播一段全屏动画。
/// 排队 + 合并（同完成动画）：等闸门期间来的通知并进这一批；播放期间来的先攒着，播完当成下一批接着播。
/// 空闲时来的第一条不马上播，先等一个很短的收集窗口：外面连发几条时它们是一条一条紧挨着到的，等一下才并得成一批。
/// 要播之前先过全屏动画闸门，和完成动画排队，绝不叠在一起。动画窗口按需创建、播完即毁。
/// 不做焦点静默：通知和会话无关，正看着哪个终端都该提示。
///
/// 播放分两头，用的是同一本账（NoticePlaybackModel）、同一条规则（NoticeTimeline）：
/// - 画面跟着动画窗口所在那块屏的刷新走（显示链接）：这块屏每刷新一次，算出下一次刷新那一刻的 t，重画一帧。视图只按 t 画。
/// - 播放循环隔一会儿醒一次，看时间轴停住没有、播完没有。拆窗口、让闸门这些收尾都归它，不靠画面：
///   屏幕不刷新时（屏幕睡了、锁屏）显示链接不回调、画面不重画，循环照样走到播完、让出闸门。
/// 悬停保持：鼠标停在信纸上，演到退场起点就停住不退场；退场途中移回来，拉回去重新亮起。
/// 悬停靠鼠标移动事件判定；鼠标不动时，播放循环每次醒来再拿鼠标此刻的位置复核（只把「悬停」改回「不悬停」）。
///
/// 闸门约定：拿到闸门以后，每条收尾路径都要让出去——播完、reset()（菜单里关掉也走它）、
/// 放行那一刻开关已关 / 没东西可播 / 拿不到屏幕。漏一条，之后的全屏动画（包括完成动画）全都播不了。
/// 收集窗口期间还没碰闸门（没占、没排队），这时被打断只要取消等待、回到空闲。
/// 显示链接约定：它跟窗口同生同灭，建窗口时建、拆窗口时停掉（teardown）。它会一直强引用自己的回调对象，
/// 不停掉就一直挂在运行循环上。
@MainActor
final class NoticeAnimator {
    static let enabledKey = "notice.animationEnabled"
    /// 默认开启
    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static func setEnabled(_ on: Bool) { UserDefaults.standard.set(on, forKey: enabledKey) }

    /// 在闸门里的 owner 名，固定不变
    private static let gateOwner = "notice"
    /// 信封动画的时间轴（毫秒，同设计稿的时间表）：3.4 秒开始退场，4 秒播完。普通版、紧急版共用。
    /// 悬停停住的时刻（revealEnd）和退场起点取同一个：鼠标停在信纸上不会让画面中途停下，一直演到退场起点才停住不退场；
    /// 退场途中移回来，拉回这一刻重新亮起。和额度预警卡一样。
    /// 不取拆封结束的 1.6 秒：那一刻文字还没揭完、名章还在半空，停在那儿是半截画面。
    static let letterTimeline = NoticeTimeline(revealEnd: LetterAlertMotion.exitStart,
                                               exitStart: LetterAlertMotion.exitStart,
                                               total: LetterAlertMotion.total)
    /// 生产用的收集窗口：外面连发几条通知，相邻两条一般只隔几十毫秒
    static let defaultCollectWindow: Duration = .milliseconds(300)
    /// 播放循环多久醒一次，看时间轴走到哪了。画面不归它出（画面跟着显示链接走），不用醒得很密。
    /// 播完到拆窗口最多晚这么久：那时整封信已经退场退到全透明，看不出来
    private static let checkInterval: Duration = .milliseconds(50)
    /// 画面停住时（鼠标停在信纸上）多久醒一次：这时没有要它做的事，只等鼠标移开
    private static let heldInterval: Duration = .milliseconds(100)

    private let gate: FullscreenGate
    /// 每一批从头走一遍的时间轴。生产用 letterTimeline；测试可以给一个很短的，不用等真实的 4 秒
    private let timeline: NoticeTimeline
    /// 收集窗口：空闲时来了第一条通知，等这么久再去排闸门，这期间来的都并进同一批。0 表示不等，当场去排
    private let collectWindow: Duration
    /// 播过几批、最近一批有几条。只读，给测试核对「紧挨着到的几条并成一批」
    private(set) var batchesPlayed = 0
    private(set) var lastBatchSize = 0
    private var queue: [NoticePayload] = []
    /// 已进入播放流程：在等收集窗口、在等闸门，或正在播。到播完、让出闸门才复位；期间新到的通知只进 queue。
    private var busy = false
    /// 正在等收集窗口的那个等待；不在窗口里时是 nil
    private var collectTask: Task<Void, Never>?
    private var panel: NSPanel?
    private var model: NoticePlaybackModel?
    /// 正在播的这一批画的内容；悬停判定要靠它算信纸此刻在哪
    private var content: LetterAlertContent?
    private var playTask: Task<Void, Never>?
    /// 动画窗口所在那块屏的显示链接：这块屏每刷新一次，它叫画面重画一帧。跟窗口同生同灭。
    /// 外面只能读，给测试核对「拆窗口时把它停掉了」
    private(set) var displayLink: CADisplayLink?
    /// 画面是不是暂停着（时间轴停住时不让显示链接空转）。只读，给测试核对
    var framesPaused: Bool { displayLink?.isPaused ?? false }
    private var hoverMonitors: [Any] = []
    /// 动画播放在哪块屏：闸门放行那一刻采样，跟随用户焦点屏（FocusedScreen.current）
    var screenProvider: () -> NSScreen? = { nil }
    /// 鼠标此刻在屏幕上的位置（左下原点）：播放循环复核悬停时取。用例动不了真鼠标，换成自己给的坐标
    var mouseLocationProvider: () -> NSPoint = { NSEvent.mouseLocation }

    init(gate: FullscreenGate, timeline: NoticeTimeline = NoticeAnimator.letterTimeline,
         collectWindow: Duration = NoticeAnimator.defaultCollectWindow) {
        self.gate = gate
        self.timeline = timeline
        self.collectWindow = collectWindow
    }

    func trigger(_ n: NoticePayload) {
        guard Self.enabled else { return }
        queue.append(n)
        pump(collecting: true)
    }

    /// 中断当前播放 + 撤掉排队的请求 + 取消收集窗口的等待 + 清空队列，立即回到无动画态。菜单里关掉开关也走这里。
    func reset() {
        queue.removeAll()
        collectTask?.cancel()
        collectTask = nil
        teardown()
        busy = false
        // 自己的状态收拾完再动闸门：release 会当场叫起排队的下一个全屏动画。
        // 还在排队就撤掉请求；正占着（在播）就让出去（不是占用者时 release 会被闸门忽略）。
        // 还在收集窗口里的话闸门根本没碰过，这两句什么都不会做。
        gate.cancelPending(Self.gateOwner)
        gate.release(Self.gateOwner)
    }

    /// 空闲且有通知要播：进入播放流程。
    /// - collecting 为真（外面刚来的通知）：先等一个收集窗口，让紧挨着到的几条并成一批，窗口到了再去排闸门。
    /// - collecting 为假（上一批播放期间攒下的）：它们已经等了一阵，直接去排闸门。
    private func pump(collecting: Bool) {
        guard !busy, !queue.isEmpty else { return }
        guard Self.enabled else { queue.removeAll(); return }
        busy = true
        guard collecting, collectWindow > .zero else { requestGate(); return }
        let window = collectWindow
        collectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: window)
            // try? 会吞掉 reset() 的取消，被取消的等待照样醒来。reset() 已经回到空闲，之后可能又来了通知、
            // 开了新的收集窗口：这里再往下走，就是抢在新窗口到点之前去排闸门。
            // 动画器没了也直接走：闸门还没碰过，没有要让的。
            guard !Task.isCancelled, let self else { return }
            self.collectTask = nil
            // 窗口期间开关被关了：闸门还没碰过，清掉队列、回到空闲就行
            guard Self.enabled else {
                self.queue.removeAll()
                self.busy = false
                return
            }
            self.requestGate()
        }
    }

    /// 去排闸门，轮到了就播。
    private func requestGate() {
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
        batchesPlayed += 1
        lastBatchSize = notices.count
        let model = NoticePlaybackModel(timeline: timeline)
        show(notices, model: model, on: screen)
        // 窗口建好才开始计时：建窗口花的那点时间不算进动画里
        model.start()
        playTask = runClock(model)
    }

    /// 播放循环：隔一会儿醒一次，看时间轴走到哪了。停住了就让画面暂停，播完了就收尾。
    /// 它不出画面，也不改画面要读的账；账只在开播和悬停变化时改写（NoticePlaybackModel）。
    private func runClock(_ model: NoticePlaybackModel) -> Task<Void, Never> {
        // 强捕获闸门和显示链接、弱捕获自己：动画器没了也得把闸门让出去、把显示链接停掉
        let gate = self.gate, owner = Self.gateOwner, link = displayLink
        return Task { @MainActor [weak self] in
            // 上一次醒来时的时间轴。这一次和它一样，就是停住了（鼠标停在信纸上、已经演到退场起点）
            var last = model.now
            var held = false
            while true {
                try? await Task.sleep(for: held ? Self.heldInterval : Self.checkInterval)
                // try? 会吞掉 reset() 的取消，被取消的 task 照样醒来往下跑。reset() 已经收拾好现场，
                // 新一轮可能已经开播、占着同名的闸门：这里再往下走，会拆掉新一轮的窗口、让掉它的闸门。
                guard !Task.isCancelled else { return }
                guard let self else { link?.invalidate(); gate.release(owner); return }
                // 悬停平时只在鼠标移动时判定。鼠标停着不动、信纸自己移走了，没人改它：每次醒来先复核一次
                let mouseLeft = self.recheckHover()
                let timeline = model.now
                if timeline.finished {
                    self.finishBatch()
                    return
                }
                // 停住时把显示链接暂停：画面不动了，不用它每次屏幕刷新都来叫一次。悬停一变会恢复（setHovering）。
                // 刚复核出鼠标已经离开的，从这一刻起接着走，不算停住
                held = !mouseLeft && timeline == last
                self.displayLink?.isPaused = held
                last = timeline
            }
        }
    }

    /// 这一批播完：拆窗口 → 让出闸门 → 播放期间攒下的通知重新排闸门，当成下一批播。
    private func finishBatch() {
        // 这里就跑在播放 Task 里。先把它摘下来，teardown 才不会把正在跑的自己取消掉——
        // 不然下面 release 当场叫起的下一个全屏动画，就是在一个已取消的 Task 里开播的
        playTask = nil
        teardown()
        busy = false
        gate.release(Self.gateOwner)
        pump(collecting: false)
    }

    private func show(_ notices: [NoticePayload], model: NoticePlaybackModel, on screen: NSScreen) {
        // 信纸深浅跟系统走，开播这一刻定下来，播放中途系统换了外观也不跟着变
        let paperDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let content = LetterAlertContent(notices: notices, paperDark: paperDark)
        let root = NoticeStage(content: content, model: model)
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
        // 不要系统自带的窗口出现 / 消失动画（约 0.25 秒的整窗缩放）：信封头 0.25 秒正在飞，会被它带着缩一下
        panel.animationBehavior = .none
        panel.ignoresMouseEvents = true        // 初始穿透；鼠标移到信纸上时临时关掉(见 updateHover)，让信纸吃点击、不漏到后面
        panel.acceptsMouseMovedEvents = true   // 关穿透后仍要收到 mouseMoved，才能检测"离开信纸"
        panel.hidesOnDeactivate = false
        let hosting = NSHostingView(rootView: root)
        panel.contentView = hosting
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        self.panel = panel
        self.model = model
        self.content = content

        // 画面的驱动：从动画窗口的视图上要一个显示链接，它跟的就是这个视图所在的那块屏（不是主屏）。
        // 挂在 common 模式上：菜单开着、别处在拖动时照样回调。
        let link = hosting.displayLink(target: NoticeFrameTarget(model), selector: #selector(NoticeFrameTarget.step(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link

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

    /// 鼠标移动了：看它是否停在信纸上（paperContains）。
    /// 不标 private（同 HUDPanel.updateHover）：用例里动不了真鼠标，要验悬停只能直接喂屏幕坐标。
    func updateHover(at point: NSPoint) {
        guard let onPaper = paperContains(point) else { return }
        setHovering(onPaper)
    }

    /// 播放循环醒来时复核悬停。悬停平时只在鼠标移动时判定；鼠标停着不动、信纸自己移走了
    /// （比如信纸刚抽出来时盖着信封下半截，鼠标在那儿停住，接着信纸放大移开），判定就一直停在「悬停」：
    /// 信停在退场起点不走，整块屏的点击被透明窗口吃掉，直到鼠标再动一下。这里拿鼠标此刻的位置再看一次。
    /// 只把「悬停」改成「不悬停」，不反过来：不然一动不动的鼠标正好在屏幕中间时，信纸长到它底下，信就冻住了。
    /// 返回这一次是不是改回了不悬停。
    private func recheckHover() -> Bool {
        guard let model, model.hovering, paperContains(mouseLocationProvider()) == false else { return false }
        setHovering(false)   // 走 setHovering：点击穿透跟着恢复
        return true
    }

    /// 屏幕上这一点此刻在不在信纸上；没在播是 nil。
    /// 屏幕坐标(左下原点) → SwiftUI 全局坐标(左上原点)，和信纸此刻的矩形比。
    /// 全屏面板 origin = 屏 origin，与 BurnoutAlertController.updateHover 同法。
    /// 信纸的矩形按此刻的 t 现算（它在抽出、放大、抖动、上浮），不靠视图上报；还在信封里时没有矩形，不算在信纸上。
    private func paperContains(_ point: NSPoint) -> Bool? {
        guard let panel, let model, let content else { return nil }
        let rect = LetterAlertView.paperRect(content: content, t: model.now.t, in: panel.frame.size)
        return rect?.contains(panel.frame.windowContentPoint(fromScreen: point)) ?? false
    }

    /// 鼠标在不在信纸上，判定好了交到这里（移动事件、播放循环的复核都走它）。不标 private：用例可以不走坐标判定，直接给结果。
    func setHovering(_ hovering: Bool) {
        guard let panel, let model else { return }
        // 悬停一变，时间轴的走法就变了，画面要接着动：移开后往下走；退场途中移回来要拉回去重新亮起
        if model.setHovering(hovering) { displayLink?.isPaused = false }
        panel.ignoresMouseEvents = !hovering   // 停在信纸上→信纸吃点击(不穿透到后面)；离开→恢复穿透
    }

    private func teardown() {
        playTask?.cancel()
        playTask = nil
        // 显示链接停掉、从运行循环上摘下来。之后它不再回调，也不再引用回调对象
        displayLink?.invalidate()
        displayLink = nil
        for m in hoverMonitors { NSEvent.removeMonitor(m) }
        hoverMonitors.removeAll()
        panel?.orderOut(nil)
        panel = nil
        model = nil
        content = nil
    }
}

/// 一批通知的播放状态，也就是时间轴的账本。
/// 时间轴不逐帧存。只记一个起点：since 那一刻的时间轴（origin），和那一刻以后鼠标在不在信纸上（hovering）。
/// 任意时刻的时间轴都从起点按 NoticeTimeline 的规则现算。画面和播放循环用的是同一个算法，不会算出两样。
/// 起点只在开播和悬停变化时改写，而且不走观察：改它不会叫画面重画。
/// 时刻用挂起时钟：机器睡眠期间不计时，合盖再打开接着播剩下的，不会一醒来就跳到结尾。
@MainActor @Observable final class NoticePlaybackModel {
    @ObservationIgnored private var origin: NoticeTimeline
    /// 起点的时刻；还没开始计时是 nil（这时停在 origin，也就是 t = 0）
    @ObservationIgnored private var since: SuspendingClock.Instant?
    /// 鼠标此刻算不算停在信纸上。外面只能读（播放循环复核悬停时看它），改要走 setHovering
    @ObservationIgnored private(set) var hovering = false
    /// 画面此刻画的是时间轴的哪一刻（毫秒）。只有它走观察：显示链接每回调一次改它一次，画面跟着重画一帧。
    private(set) var frameT: Double = 0

    init(timeline: NoticeTimeline) {
        self.origin = timeline
    }

    /// 开始计时。
    func start(at instant: SuspendingClock.Instant = .now) {
        since = instant
    }

    /// 此刻的时间轴。
    var now: NoticeTimeline { timeline(at: .now) }

    /// instant 那一刻的时间轴。比起点还早的时刻按起点算。
    func timeline(at instant: SuspendingClock.Instant) -> NoticeTimeline {
        guard let since else { return origin }
        return origin.advanced(by: (instant - since).milliseconds, hovering: hovering)
    }

    /// 画一帧：instant 是这一帧要上屏的时刻（下一次屏幕刷新），画的就是那一刻的 t。
    func drawFrame(at instant: SuspendingClock.Instant) {
        let t = timeline(at: instant).t
        // t 没变就不写：写一次画面就重算一次
        if t != frameT { frameT = t }
    }

    /// 鼠标移上、移开信纸。先把账记到这一刻（之前那一段按原来的走法算），再换走法。返回悬停变了没有。
    @discardableResult
    func setHovering(_ on: Bool, at instant: SuspendingClock.Instant = .now) -> Bool {
        guard on != hovering else { return false }
        origin = timeline(at: instant)
        if since != nil { since = instant }
        hovering = on
        return true
    }
}

/// 显示链接的回调对象。屏幕每刷新一次，显示链接叫它一次，它让播放状态画下一帧。
/// 显示链接会一直强引用它，所以它只弱引用播放状态，不形成环；
/// 万一这一批的播放状态已经没了它还被叫到（窗口没经过 teardown 就没了），它自己把显示链接停掉。
@MainActor private final class NoticeFrameTarget: NSObject {
    private weak var model: NoticePlaybackModel?

    init(_ model: NoticePlaybackModel) {
        self.model = model
    }

    @objc func step(_ link: CADisplayLink) {
        guard let model else { link.invalidate(); return }
        // 显示链接给的是「下一次刷新」的时刻，和 CACurrentMediaTime 同一个钟；账是按挂起时钟记的。
        // 两个钟都是机器睡眠时不走的，用「下一次刷新离现在多远」换过去。
        let lead = link.targetTimestamp - CACurrentMediaTime()
        model.drawFrame(at: SuspendingClock.now.advanced(by: .seconds(lead)))
    }
}

/// 信封动画的舞台：播放状态画到哪一刻，就按那一刻的 t 画。动画本身只是内容和 t 的函数。
private struct NoticeStage: View {
    let content: LetterAlertContent
    var model: NoticePlaybackModel

    var body: some View {
        LetterAlertView(content: content, t: model.frameT)
    }
}

private extension Duration {
    var milliseconds: Double {
        let c = components
        return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
    }
}
