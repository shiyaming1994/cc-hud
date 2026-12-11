import XCTest
import AppKit
@testable import CCHud
import CCHudCore

/// 通知动画经全屏动画闸门的收尾：每条路径都要让出闸门，漏一条，之后的全屏动画（包括完成动画）全都播不了。
/// 包括放行那一刻不播（开关已关）、排队时动画器被释放，以及和完成动画互相排队、一方 reset 后另一方当场开播。
/// 另有三条守收集窗口：紧挨着到的几条并成一批；窗口期间 reset 不碰闸门；被取消的等待不替新的一批去排闸门。
/// 还有两条守悬停：时间轴停住了，播放循环让画面暂停重画、也不收尾，悬停一结束当场接着画；
/// 鼠标不动时播放循环醒来复核悬停，鼠标已经不在信纸上就改回不悬停（只改这一个方向）。
/// 再有一条守显示链接的收尾：拆窗口时要把它停掉，不然每播一批漏一个。
/// 不等真实的 4 秒播放。会建动画窗口的用例，要么在同一次同步调用里把窗口建了又拆、中间没有 await（完成动画的窗口还设成全透明），
/// 要么用只有几微秒长的时间轴：播放循环第一次醒来就播完，这期间画面最多画到 t = 0.003 毫秒，整封信还是全透明的，什么都看不见。
/// 验悬停的两条用的时间轴从整段动画的末尾起播：整封信已经淡出到全透明，信纸还在，鼠标可以停在上面。
/// 除了专门测收集窗口的三条，其余都把收集窗口设成 0（不等，trigger 当场去排闸门）。
/// tearDown 再核对进程里没有留下可见窗口。
@MainActor
final class NoticeAnimatorTests: XCTestCase {
    private let notice = NoticePayload(id: "t1", title: "闸门收尾", from: "张三",
                                       due: nil, label: nil, urgent: nil, tag: nil)
    /// 只有几微秒长的时间轴：一开播转眼就播完。时间得真的往前走了才算播完；
    /// 画面最多画到 t = 0.003 毫秒，整封信还是全透明的（入场的淡入要 150 毫秒才到头）
    private let instant = NoticeTimeline(revealEnd: 0.001, exitStart: 0.002, total: 0.003)
    /// 从整段动画的末尾起播、也只有几微秒长的时间轴。到了末尾整封信已经淡出到全透明，屏幕上什么都看不见；
    /// 信纸却还在（悬停判定照样算得出它的矩形），鼠标可以「停」在信纸上。要验悬停的用例用它
    private let fadedOut: NoticeTimeline = {
        let end = LetterAlertMotion.total
        return NoticeTimeline(revealEnd: end + 0.001, exitStart: end + 0.002, total: end + 0.003)
            .advanced(by: end, hovering: false)
    }()
    /// 和完成动画交接闸门的两条用例用
    private let completionItem = CompletionItem(name: "pigeon", time: "1:00", task: "闸门交接")
    private var savedEnabled: Any?
    private var savedStyle: Any?

    override func setUp() async throws {
        _ = NSApplication.shared
        // 开关、完成动画的样式都存在 UserDefaults.standard 里：记下原值，tearDown 还原（原来没设就删掉键）
        savedEnabled = UserDefaults.standard.object(forKey: NoticeAnimator.enabledKey)
        NoticeAnimator.setEnabled(true)
        savedStyle = UserDefaults.standard.object(forKey: CompletionAnimator.styleKey)
        UserDefaults.standard.set("a", forKey: CompletionAnimator.styleKey)
    }

    override func tearDown() async throws {
        if let savedEnabled {
            UserDefaults.standard.set(savedEnabled, forKey: NoticeAnimator.enabledKey)
        } else {
            UserDefaults.standard.removeObject(forKey: NoticeAnimator.enabledKey)
        }
        if let savedStyle {
            UserDefaults.standard.set(savedStyle, forKey: CompletionAnimator.styleKey)
        } else {
            UserDefaults.standard.removeObject(forKey: CompletionAnimator.styleKey)
        }
        savedEnabled = nil
        savedStyle = nil
        XCTAssertTrue(NSApp.windows.filter { $0.isVisible }.isEmpty, "用例跑完不许留动画窗口")
    }

    /// 正在播时 reset（菜单里关掉开关也走这里）：要把闸门让出来。
    func testResetWhilePlayingReleasesGate() throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "没有显示器：拿不到屏幕时通知不播、当场让出闸门，造不出「正在播」")
        let gate = FullscreenGate(); let animator = NoticeAnimator(gate: gate, collectWindow: .zero)
        defer { animator.reset() }   // 兜底：断言失败也不留动画窗口
        animator.trigger(notice)
        XCTAssertEqual(gate.holder, "notice", "闸门空闲：trigger 当场占用、开播")
        animator.reset()
        XCTAssertNil(gate.holder)
    }

    /// 播完自己让出闸门：最常走的一条路。时间轴只给几微秒，播放循环第一次醒来就播完，不等真实的 4 秒。
    func testFinishedPlaybackReleasesGate() async throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "没有显示器：拿不到屏幕时通知不播、当场让出闸门，造不出「正在播」")
        let gate = FullscreenGate()
        let animator = NoticeAnimator(gate: gate, timeline: instant, collectWindow: .zero)
        defer { animator.reset() }   // 兜底：断言失败也不留动画窗口
        animator.trigger(notice)
        XCTAssertEqual(gate.holder, "notice", "闸门空闲：trigger 当场占用、开播")
        let deadline = ContinuousClock.now + .seconds(2)
        while gate.holder != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNil(gate.holder, "播完：拆窗口、让出闸门")
    }

    /// 鼠标停在信纸上、时间轴停住了：播放循环让画面暂停重画（不对着一张不动的画面空转），而且不收尾。
    /// 悬停一结束，当场接着画，然后播完、让出闸门。
    /// 悬停直接给结果。播放循环每次醒来会拿鼠标此刻的位置复核悬停，所以用例给的鼠标位置一直放在信纸上：
    /// 停住期间复核看到鼠标还在信纸上，悬停照旧。悬停结束以后鼠标还留在信纸上（好比信纸长到了一动不动的鼠标底下），
    /// 复核只把「悬停」改成「不悬停」，不会把它改回来，信照常退场。
    func testHoldPausesFramesAndLeavingResumes() async throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "没有显示器：拿不到屏幕时通知不播、当场让出闸门，造不出「正在播」")
        let gate = FullscreenGate(); let animator = NoticeAnimator(gate: gate, timeline: fadedOut, collectWindow: .zero)
        defer { animator.reset() }
        animator.trigger(notice)
        XCTAssertEqual(gate.holder, "notice")
        XCTAssertFalse(animator.framesPaused, "开播：画面跟着屏幕刷新重画")
        let panel = try XCTUnwrap(NSApp.windows.first { $0.isVisible }, "动画窗口")
        let onPaper = try paperCenter(on: panel)
        animator.mouseLocationProvider = { onPaper }
        animator.setHovering(true)
        var deadline = ContinuousClock.now + .seconds(2)
        while !animator.framesPaused, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(animator.framesPaused, "时间轴停住了：播放循环让画面暂停")
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(gate.holder, "notice", "停住期间不收尾（不悬停的话几微秒就播完了）")
        XCTAssertTrue(animator.framesPaused)
        animator.setHovering(false)
        XCTAssertFalse(animator.framesPaused, "悬停结束：当场接着画")
        deadline = ContinuousClock.now + .seconds(2)
        while gate.holder != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNil(gate.holder, "悬停结束后播完，让出闸门：鼠标还在信纸上，复核也没把悬停改回来")
        XCTAssertFalse(animator.framesPaused)
    }

    /// 鼠标停在信纸上不动、信纸自己移走了（比如信纸刚抽出来时盖着信封下半截，接着放大移开）：
    /// 没有鼠标移动事件，悬停判定不会自己变。播放循环每次醒来拿鼠标此刻的位置复核一次，
    /// 已经不在信纸上，就当场改回不悬停：恢复点击穿透，动画接着走、播完让出闸门。
    func testHoverIsRecheckedWhenTheMouseStaysStill() async throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "没有显示器：拿不到屏幕时通知不播、当场让出闸门，造不出「正在播」")
        let gate = FullscreenGate(); let animator = NoticeAnimator(gate: gate, timeline: fadedOut, collectWindow: .zero)
        defer { animator.reset() }
        animator.trigger(notice)
        XCTAssertEqual(gate.holder, "notice")
        let panel = try XCTUnwrap(NSApp.windows.first { $0.isVisible }, "动画窗口")
        var mouse = try paperCenter(on: panel)
        animator.mouseLocationProvider = { mouse }
        animator.updateHover(at: mouse)   // 最后一次鼠标移动事件：鼠标停在信纸上
        XCTAssertFalse(panel.ignoresMouseEvents, "鼠标在信纸上：信纸接住点击")
        var deadline = ContinuousClock.now + .seconds(1)
        while !animator.framesPaused, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(animator.framesPaused, "悬停着：停住了")
        try await Task.sleep(for: .milliseconds(250))   // 播放循环醒来复核了两次：鼠标还在信纸上
        XCTAssertFalse(panel.ignoresMouseEvents, "鼠标还在信纸上：复核以后照旧悬停")
        XCTAssertEqual(gate.holder, "notice", "照旧停住，不收尾")
        // 鼠标此刻已经不在信纸上，但不发移动事件
        mouse = NSPoint(x: panel.frame.minX + 5, y: panel.frame.maxY - 5)
        deadline = ContinuousClock.now + .seconds(1)
        while panel.ignoresMouseEvents == false, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(panel.ignoresMouseEvents, "播放循环醒来复核：鼠标不在信纸上了，改回不悬停、恢复点击穿透")
        deadline = ContinuousClock.now + .seconds(1)
        while gate.holder != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNil(gate.holder, "动画接着走，播完让出闸门")
    }

    /// 动画窗口里信纸此刻的中心，换成屏幕坐标（左下原点）
    private func paperCenter(on panel: NSWindow) throws -> NSPoint {
        let content = LetterAlertContent(notices: [notice], paperDark: false)
        let rect = try XCTUnwrap(LetterAlertView.paperRect(content: content, t: fadedOut.t, in: panel.frame.size),
                                 "整段动画的末尾信纸还在")
        return NSPoint(x: panel.frame.minX + rect.midX, y: panel.frame.maxY - rect.midY)
    }

    /// 拆窗口时要把显示链接停掉、从运行循环上摘下来：播完和 reset 两条路都看。
    /// 没停掉的话运行循环会一直攥着它，它又一直攥着回调对象，每播一批漏一个。
    /// 看法：停掉以后没有谁还引用它，弱引用自己变成 nil。
    func testTeardownStopsDisplayLink() async throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "没有显示器：拿不到屏幕时通知不播，也就不建显示链接")
        let gate = FullscreenGate(); let animator = NoticeAnimator(gate: gate, timeline: instant, collectWindow: .zero)
        defer { animator.reset() }
        // 播完
        animator.trigger(notice)
        weak var finished: CADisplayLink?
        finished = animator.displayLink
        XCTAssertNotNil(finished, "开播就建了显示链接")
        let deadline = ContinuousClock.now + .seconds(2)
        while gate.holder != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNil(gate.holder)
        XCTAssertNil(animator.displayLink, "播完：动画器手里的显示链接清掉了")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(finished, "播完：显示链接停掉了，没有谁还引用它")
        // 正在播时 reset
        animator.trigger(notice)
        weak var interrupted: CADisplayLink?
        interrupted = animator.displayLink
        XCTAssertNotNil(interrupted)
        animator.reset()
        XCTAssertNil(animator.displayLink)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(interrupted, "reset：显示链接停掉了，没有谁还引用它")
    }

    /// 收集窗口里紧挨着来三条（外面连发三次通知就是这样到的）：并成一批，只播这一批。
    /// 不等窗口的话，第一条会自己先播一遍，后两条再合成第二批。
    func testBurstWithinCollectWindowPlaysAsOneBatch() async throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "没有显示器：拿不到屏幕时通知不播，数不出播了几批")
        let gate = FullscreenGate()
        let animator = NoticeAnimator(gate: gate, timeline: instant, collectWindow: .milliseconds(300))
        defer { animator.reset() }
        for _ in 0..<3 {
            animator.trigger(notice)
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(gate.holder, "收集窗口还没到：不去排闸门")
        XCTAssertEqual(animator.batchesPlayed, 0)
        // 等窗口到点、这一批播完（几微秒长的时间轴，播放循环第一次醒来就完）
        var deadline = ContinuousClock.now + .seconds(2)
        while !(animator.batchesPlayed > 0 && gate.holder == nil), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(animator.batchesPlayed, 1)
        XCTAssertEqual(animator.lastBatchSize, 3, "三条并成了一批")
        // 再等过一个窗口：没有第二批
        deadline = ContinuousClock.now + .milliseconds(450)
        while ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(animator.batchesPlayed, 1, "只播一批")
        XCTAssertNil(gate.holder)
    }

    /// 收集窗口期间 reset（菜单里关掉开关也走这里）：这时闸门还没碰过，取消等待、清掉队列就回到空闲。
    /// 等过窗口本该到的时刻：闸门没被占，没有开播，没有窗口出现。
    /// 用几微秒长的时间轴：万一回归让它开播了，也只是一闪而过的全透明窗口，不会真在屏幕上放动画。
    func testResetDuringCollectWindowLeavesGateUntouched() async throws {
        let gate = FullscreenGate()
        let animator = NoticeAnimator(gate: gate, timeline: instant, collectWindow: .milliseconds(100))
        defer { animator.reset() }
        animator.trigger(notice)
        XCTAssertNil(gate.holder, "收集窗口里：还没去排闸门")
        try await Task.sleep(for: .milliseconds(20))
        animator.reset()
        XCTAssertNil(gate.holder)
        try await Task.sleep(for: .milliseconds(250))
        // 这一句只看得出闸门此刻没人占：分不出旧的等待根本没去排闸门，
        // 还是去排了、因为队列已经清空当场让出。有没有开播看下一句
        XCTAssertNil(gate.holder, "窗口原定到点之后闸门没人占（旧等待没去排，或者去排了但队列已空、当场让出）")
        XCTAssertEqual(animator.batchesPlayed, 0, "没有开播")
        XCTAssertTrue(NSApp.windows.filter { $0.isVisible }.isEmpty, "没有窗口出现")
        var otherRan = false
        gate.acquire("other") { otherRan = true }
        XCTAssertTrue(otherRan, "闸门是空的：别的全屏动画能立刻拿到")
        gate.release("other")
    }

    /// 收集窗口期间 reset，紧接着又来一条：新来的这条要等满它自己的窗口。
    /// 旧的等待已经取消了，它不许替新的这一批去排闸门——不管是被取消时当场醒来，还是到了它原定的时刻。
    func testCancelledCollectWaitDoesNotCutIntoNewWindow() async throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "没有显示器：拿不到屏幕时通知不播，数不出播了几批")
        let gate = FullscreenGate()
        let animator = NoticeAnimator(gate: gate, timeline: instant, collectWindow: .milliseconds(600))
        defer { animator.reset() }
        animator.trigger(notice)                        // 旧窗口：原定 600 毫秒时到点
        try await Task.sleep(for: .milliseconds(300))
        animator.reset()
        animator.trigger(notice)                        // 新窗口：从这里再数 600 毫秒，约 900 毫秒时到点
        try await Task.sleep(for: .milliseconds(450))   // 此刻约 750：旧窗口原定的时刻已过，新窗口还没到
        XCTAssertNil(gate.holder, "旧的等待已取消：不许去排闸门")
        XCTAssertEqual(animator.batchesPlayed, 0, "新窗口还没到点：没有开播")
        // 新窗口到点后照常播，里面只有新来的那一条
        let deadline = ContinuousClock.now + .seconds(2)
        while !(animator.batchesPlayed > 0 && gate.holder == nil), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(animator.batchesPlayed, 1)
        XCTAssertEqual(animator.lastBatchSize, 1, "reset 之前的那条已经清掉")
        XCTAssertNil(gate.holder)
    }

    /// 开关关着时 trigger：通知直接丢掉，不占闸门。
    func testTriggerWhileDisabledDoesNotTakeGate() {
        let gate = FullscreenGate(); let animator = NoticeAnimator(gate: gate, collectWindow: .zero)
        defer { animator.reset() }
        NoticeAnimator.setEnabled(false)
        animator.trigger(notice)
        XCTAssertNil(gate.holder, "开关关着：通知直接丢掉，不占闸门")
        var otherRan = false
        gate.acquire("other") { otherRan = true }
        XCTAssertTrue(otherRan, "闸门是空的：别的全屏动画能立刻拿到")
        gate.release("other")
    }

    /// 在别人后面排队时开关被关掉：轮到它时不播、不建窗口，当场让出闸门，别的全屏动画能立刻拿到。
    /// 而且回到了空闲：再打开开关，新来的通知照常开播。
    func testDisabledWhileQueuedReleasesGateAtAdmission() throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "没有显示器：拿不到屏幕时通知不播，后半段造不出「照常开播」")
        let gate = FullscreenGate(); let animator = NoticeAnimator(gate: gate, timeline: instant, collectWindow: .zero)
        defer { animator.reset() }
        gate.acquire("other") {}
        animator.trigger(notice)
        XCTAssertEqual(gate.holder, "other", "别人占着：通知排队")
        NoticeAnimator.setEnabled(false)
        gate.release("other")
        XCTAssertNil(gate.holder, "放行时开关已关：不播，当场让出")
        XCTAssertTrue(NSApp.windows.filter { $0.isVisible }.isEmpty, "没建窗口")
        var thirdRan = false
        gate.acquire("third") { thirdRan = true }
        XCTAssertTrue(thirdRan, "闸门是空的：别的全屏动画能立刻拿到")
        gate.release("third")
        NoticeAnimator.setEnabled(true)
        animator.trigger(notice)
        hideWindows()
        XCTAssertEqual(gate.holder, "notice", "已经回到空闲：再来的通知照常开播")
        animator.reset()
        XCTAssertNil(gate.holder)
    }

    /// 排队等闸门时动画器被释放了：轮到它时没有谁来播，也得当场让出闸门，不然之后的全屏动画全都播不了。
    func testDeallocatedWhileQueuedStillReleasesGate() {
        let gate = FullscreenGate()
        var animator: NoticeAnimator? = NoticeAnimator(gate: gate, timeline: instant, collectWindow: .zero)
        weak var released: NoticeAnimator?
        released = animator
        gate.acquire("other") {}
        animator?.trigger(notice)
        XCTAssertEqual(gate.holder, "other", "别人占着：通知排队")
        animator = nil
        XCTAssertNil(released, "动画器确实已经释放")
        gate.release("other")
        XCTAssertNil(gate.holder, "动画器没了：轮到它时当场让出闸门")
    }

    /// 完成动画在播、通知排在后面：完成动画 reset（比如切预览）让出闸门，通知当场开播。
    /// 完成动画没有可以换短的时间轴：用例同步，窗口建了又拆，建好就设成全透明。
    func testNoticeQueuedBehindCompletionPlaysWhenCompletionResets() throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "没有显示器：拿不到屏幕时通知不播，看不出接没接上")
        let gate = FullscreenGate()
        let completion = CompletionAnimator(gate: gate)
        let animator = NoticeAnimator(gate: gate, timeline: instant, collectWindow: .zero)
        defer { animator.reset(); completion.reset() }
        completion.trigger(completionItem)
        hideWindows()
        XCTAssertEqual(gate.holder, "completion")
        animator.trigger(notice)
        XCTAssertEqual(gate.holder, "completion", "完成动画在播：通知排队")
        completion.reset()
        hideWindows()
        XCTAssertEqual(gate.holder, "notice", "完成动画让出：通知当场开播")
        animator.reset()
        XCTAssertNil(gate.holder)
    }

    /// 反过来：通知在播、完成动画排在后面，通知 reset（菜单里关掉开关也走这里）让出闸门，完成动画当场开播。
    func testCompletionQueuedBehindNoticePlaysWhenNoticeResets() throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "没有显示器：拿不到屏幕时通知不播，造不出「通知在播」")
        let gate = FullscreenGate()
        let completion = CompletionAnimator(gate: gate)
        let animator = NoticeAnimator(gate: gate, timeline: instant, collectWindow: .zero)
        defer { animator.reset(); completion.reset() }
        animator.trigger(notice)
        hideWindows()
        XCTAssertEqual(gate.holder, "notice")
        completion.trigger(completionItem)
        XCTAssertEqual(gate.holder, "notice", "通知在播：完成动画排队")
        animator.reset()
        hideWindows()
        XCTAssertEqual(gate.holder, "completion", "通知让出：完成动画当场开播")
        completion.reset()
        XCTAssertNil(gate.holder)
    }

    /// 把进程里可见的窗口（就是动画窗口）设成全透明：照常建、照常拆，只是万一留了下来，屏幕上也看不见
    private func hideWindows() {
        for window in NSApp.windows where window.isVisible { window.alphaValue = 0 }
    }
}

/// 播放状态的账本：只在开播和悬停变化时改写，任意时刻的时间轴都从账本按同一条规则现算。
/// 时刻都由用例直接给，不等真实时间，也不建窗口。
@MainActor
final class NoticePlaybackModelTests: XCTestCase {
    private let t0 = SuspendingClock.now
    private func after(_ ms: Int) -> SuspendingClock.Instant { t0.advanced(by: .milliseconds(ms)) }
    private func make() -> NoticePlaybackModel {
        NoticePlaybackModel(timeline: NoticeTimeline(revealEnd: 3400, exitStart: 3400, total: 4000))
    }

    /// 开始计时之前停在 0；开始以后按真实流逝的时间走，到头封顶。
    func testRunsFromStart() {
        let model = make()
        XCTAssertEqual(model.timeline(at: after(500)).t, 0, "还没开始计时")
        model.start(at: after(100))
        XCTAssertEqual(model.timeline(at: after(100)).t, 0)
        XCTAssertEqual(model.timeline(at: after(1100)).t, 1000)
        XCTAssertEqual(model.timeline(at: after(50)).t, 0, "比起点还早的时刻：停在起点")
        XCTAssertTrue(model.timeline(at: after(9000)).finished)
    }

    /// 鼠标移上信纸：之前那一段照原样算，之后演到停住的那一刻就不走了。
    /// 鼠标移开：从停住的地方接着走，停了多久都不算进去。
    func testHoverChangeSettlesAccountFirst() {
        let model = make(); model.start(at: after(0))
        model.setHovering(true, at: after(2000))
        XCTAssertEqual(model.timeline(at: after(2500)).t, 2500, "展开途中悬停：不停")
        XCTAssertEqual(model.timeline(at: after(60_000)).t, 3400, "演到退场起点停住")
        model.setHovering(false, at: after(60_000))
        XCTAssertEqual(model.timeline(at: after(60_000)).t, 3400)
        XCTAssertEqual(model.timeline(at: after(60_300)).t, 3700, "移开后接着走")
        XCTAssertTrue(model.timeline(at: after(60_600)).finished)
    }

    /// 退场途中移回来：拉回退场起点并停住；再移开，重新走完整段退场。
    func testHoverDuringExitPullsBack() {
        let model = make(); model.start(at: after(0))
        XCTAssertEqual(model.timeline(at: after(3700)).t, 3700)
        model.setHovering(true, at: after(3700))
        XCTAssertEqual(model.timeline(at: after(3700)).t, 3400)
        XCTAssertEqual(model.timeline(at: after(9000)).t, 3400)
        model.setHovering(false, at: after(9000))
        XCTAssertEqual(model.timeline(at: after(9300)).t, 3700)
        XCTAssertFalse(model.timeline(at: after(9300)).finished)
    }

    /// 屏幕每刷新一次，画面画的就是那一次刷新时刻的 t：照常走时跟着走，悬停着不越过停住的那一刻，移开接着走。
    func testFrameShowsTheTimelineAtRefresh() {
        let model = make()
        model.drawFrame(at: after(700))
        XCTAssertEqual(model.frameT, 0, "还没开始计时：画 t = 0")
        model.start(at: after(0))
        model.drawFrame(at: after(1000)); XCTAssertEqual(model.frameT, 1000)
        model.drawFrame(at: after(1008)); XCTAssertEqual(model.frameT, 1008)
        XCTAssertTrue(model.setHovering(true, at: after(2000)), "悬停变了")
        XCTAssertFalse(model.setHovering(true, at: after(2500)), "悬停没变")
        model.drawFrame(at: after(9000)); XCTAssertEqual(model.frameT, 3400, "悬停着：停在退场起点")
        XCTAssertTrue(model.setHovering(false, at: after(9000)))
        model.drawFrame(at: after(9100)); XCTAssertEqual(model.frameT, 3500, "移开：接着走")
    }
}

/// 悬停判定用的信纸矩形（窗口内容坐标，左上原点）：只由内容、时刻 t、屏的大小决定，不建窗口。
@MainActor
final class LetterAlertPaperRectTests: XCTestCase {
    private func content(title: String) -> LetterAlertContent {
        LetterAlertContent(notices: [NoticePayload(id: "r1", title: title, from: "张三", due: nil, label: nil, urgent: nil, tag: nil)],
                           paperDark: false)
    }
    private let fullHD = CGSize(width: 1920, height: 1080)

    /// t = 800：信纸还在信封里（800 才开始往外抽），没有可以悬停的地方
    func testNoRectWhilePaperIsInsideEnvelope() {
        XCTAssertNil(LetterAlertView.paperRect(content: content(title: "闸门收尾"), t: 800, in: fullHD))
    }

    /// 停留中（t = 3400）信纸停在最终的位置。一行标题、有落款，信纸 720×235；1920×1080 不放大：
    /// 左边 (1920 − 720) / 2 = 600，上沿 1080 × 35% − 235 / 2 = 260.5，取整 261
    func testRestingRectOnFullHD() {
        let one = content(title: "闸门收尾")
        XCTAssertEqual(one.cardHeight, 235)
        XCTAssertEqual(LetterAlertView.paperRect(content: one, t: 3400, in: fullHD), CGRect(x: 600, y: 261, width: 720, height: 235))
    }

    /// 矮屏上信纸往下放（LetterAlertSpec.paperTop 的下限），悬停判定跟画面用的是同一个上沿。
    /// 1440×900、两行标题、有落款（信纸高 279）：按 35% 算上沿是 175.5，取下限 207；左边 (1440 − 720) / 2 = 360
    func testShortScreenRectUsesTheSameTopAsTheStage() {
        let two = content(title: String(repeating: "字", count: 24))
        XCTAssertEqual(two.cardHeight, 279)
        XCTAssertEqual(LetterAlertView.paperRect(content: two, t: 3400, in: CGSize(width: 1440, height: 900)),
                       CGRect(x: 360, y: 207, width: 720, height: 279))
    }
}
