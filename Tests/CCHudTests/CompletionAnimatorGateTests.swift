import XCTest
import AppKit
@testable import CCHud
import CCHudCore

/// 完成动画经全屏动画闸门的接线。
/// 全部同步、不等真实播放：唯一会建动画窗口的用例，也在同一次同步调用里把窗口建了又拆，
/// 中间没有 await，窗口来不及画到屏幕上；tearDown 再核对进程里没有留下可见窗口。
@MainActor
final class CompletionAnimatorGateTests: XCTestCase {
    private let item = CompletionItem(name: "pigeon", time: "2:34", task: "闸门接线")
    private var savedStyle: Any?

    override func setUp() async throws {
        _ = NSApplication.shared
        // 样式存在 UserDefaults.standard 里：记下原值，tearDown 还原（原来没设就删掉键）
        savedStyle = UserDefaults.standard.object(forKey: CompletionAnimator.styleKey)
        UserDefaults.standard.set("a", forKey: CompletionAnimator.styleKey)
    }

    override func tearDown() async throws {
        if let savedStyle {
            UserDefaults.standard.set(savedStyle, forKey: CompletionAnimator.styleKey)
        } else {
            UserDefaults.standard.removeObject(forKey: CompletionAnimator.styleKey)
        }
        savedStyle = nil
        XCTAssertTrue(NSApp.windows.filter { $0.isVisible }.isEmpty, "用例跑完不许留动画窗口")
    }

    /// 正在播时 reset：要把闸门让出来。不让的话，预览（reset 后马上 trigger）等不到闸门，
    /// 排在后面的全屏动画也永远播不了。
    func testResetWhilePlayingReleasesGate() {
        let gate = FullscreenGate(); let animator = CompletionAnimator(gate: gate)
        defer { animator.reset() }   // 兜底：断言失败也不留动画窗口
        animator.trigger(item)
        XCTAssertEqual(gate.holder, "completion", "闸门空闲：trigger 当场占用、开播")
        animator.reset()
        XCTAssertNil(gate.holder)
    }

    /// 在别人后面排队时 reset：排队的请求被撤掉，别人让出闸门后不会轮到完成动画。
    func testResetWhileQueuedWithdrawsRequest() {
        let gate = FullscreenGate(); let animator = CompletionAnimator(gate: gate)
        defer { animator.reset() }
        gate.acquire("other") {}
        animator.trigger(item)
        XCTAssertEqual(gate.holder, "other", "别人占着：完成动画排队，不抢")
        animator.reset()
        gate.release("other")
        XCTAssertNil(gate.holder, "请求已撤掉，轮不到它")
    }

    /// 排队期间样式被改成 off：轮到它时不播，当场把闸门让出去。
    /// 漏了这一步，排在后面的动画永远播不了。
    func testStyleOffWhileQueuedReleasesGateWithoutPlaying() {
        let gate = FullscreenGate(); let animator = CompletionAnimator(gate: gate)
        defer { animator.reset() }
        gate.acquire("other") {}
        animator.trigger(item)
        animator.style = "off"
        gate.release("other")
        XCTAssertNil(gate.holder, "轮到它时样式已是 off：不播，当场让出")
        var thirdRan = false
        gate.acquire("third") { thirdRan = true }
        XCTAssertTrue(thirdRan, "闸门是空的：第三方能立刻拿到")
        gate.release("third")
    }
}
