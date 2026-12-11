import XCTest
import AppKit
@testable import CCHud
import CCHudCore

/// 通知动画经全屏动画闸门的收尾：每条路径都要让出闸门，漏一条，之后的全屏动画（包括完成动画）全都播不了。
/// 另有三条守收集窗口：紧挨着到的几条并成一批；窗口期间 reset 不碰闸门；被取消的等待不替新的一批去排闸门。
/// 还有一条守悬停停住：时间轴停住了，播放循环让画面暂停重画、也不收尾；鼠标一移开当场接着画。
/// 再有一条守显示链接的收尾：拆窗口时要把它停掉，不然每播一批漏一个。
/// 不等真实的 4 秒播放。会建动画窗口的用例，要么在同一次同步调用里把窗口建了又拆、中间没有 await，
/// 要么用只有几微秒长的时间轴：播放循环第一次醒来就播完，这期间画面最多画到 t = 0.003 毫秒，整封信还是全透明的，什么都看不见。
/// 除了专门测收集窗口的三条，其余都把收集窗口设成 0（不等，trigger 当场去排闸门）。
/// tearDown 再核对进程里没有留下可见窗口。
@MainActor
final class NoticeAnimatorTests: XCTestCase {
    private let notice = NoticePayload(id: "t1", title: "闸门收尾", from: "张三",
                                       due: nil, label: nil, urgent: nil, tag: nil)
    /// 只有几微秒长的时间轴：一开播转眼就播完。时间得真的往前走了才算播完；
    /// 画面最多画到 t = 0.003 毫秒，整封信还是全透明的（入场的淡入要 150 毫秒才到头）
    private let instant = NoticeTimeline(revealEnd: 0.001, exitStart: 0.002, total: 0.003)
    private var savedEnabled: Any?

    override func setUp() async throws {
        _ = NSApplication.shared
        // 开关存在 UserDefaults.standard 里：记下原值，tearDown 还原（原来没设就删掉键）
        savedEnabled = UserDefaults.standard.object(forKey: NoticeAnimator.enabledKey)
        NoticeAnimator.setEnabled(true)
    }

    override func tearDown() async throws {
        if let savedEnabled {
            UserDefaults.standard.set(savedEnabled, forKey: NoticeAnimator.enabledKey)
        } else {
            UserDefaults.standard.removeObject(forKey: NoticeAnimator.enabledKey)
        }
        savedEnabled = nil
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
    /// 鼠标一移开，当场接着画，然后播完、让出闸门。
    /// 悬停不走坐标判定，直接给结果：时间轴只有几微秒长，信纸还没出来，没有可以悬停的地方。
    func testHoldPausesFramesAndLeavingResumes() async throws {
        try XCTSkipIf(NSScreen.screens.isEmpty, "没有显示器：拿不到屏幕时通知不播、当场让出闸门，造不出「正在播」")
        let gate = FullscreenGate(); let animator = NoticeAnimator(gate: gate, timeline: instant, collectWindow: .zero)
        defer { animator.reset() }
        animator.trigger(notice)
        XCTAssertEqual(gate.holder, "notice")
        XCTAssertFalse(animator.framesPaused, "开播：画面跟着屏幕刷新重画")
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
        XCTAssertFalse(animator.framesPaused, "鼠标移开：当场接着画")
        deadline = ContinuousClock.now + .seconds(2)
        while gate.holder != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertNil(gate.holder, "移开后播完，让出闸门")
        XCTAssertFalse(animator.framesPaused)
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
        weak let finished = animator.displayLink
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
        weak let interrupted = animator.displayLink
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
    func testResetDuringCollectWindowLeavesGateUntouched() async throws {
        let gate = FullscreenGate()
        let animator = NoticeAnimator(gate: gate, collectWindow: .milliseconds(100))
        defer { animator.reset() }
        animator.trigger(notice)
        XCTAssertNil(gate.holder, "收集窗口里：还没去排闸门")
        try await Task.sleep(for: .milliseconds(20))
        animator.reset()
        XCTAssertNil(gate.holder)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertNil(gate.holder, "等待已取消：窗口到点也不去排闸门")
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
