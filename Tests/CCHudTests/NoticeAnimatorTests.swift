import XCTest
import AppKit
@testable import CCHud
import CCHudCore

/// 通知动画经全屏动画闸门的收尾：每条路径都要让出闸门，漏一条，之后的全屏动画（包括完成动画）全都播不了。
/// 全部同步、不等真实播放：唯一会建动画窗口的用例，也在同一次同步调用里把窗口建了又拆，
/// 中间没有 await；而且 t = 0 时卡片透明度是 0，窗口就算被合成了一帧也什么都看不见。
/// tearDown 再核对进程里没有留下可见窗口。
@MainActor
final class NoticeAnimatorTests: XCTestCase {
    private let notice = NoticePayload(id: "t1", title: "闸门收尾", from: "张三",
                                       due: nil, label: nil, urgent: nil, tag: nil)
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
        let gate = FullscreenGate(); let animator = NoticeAnimator(gate: gate)
        defer { animator.reset() }   // 兜底：断言失败也不留动画窗口
        animator.trigger(notice)
        XCTAssertEqual(gate.holder, "notice", "闸门空闲：trigger 当场占用、开播")
        animator.reset()
        XCTAssertNil(gate.holder)
    }

    /// 开关关着时 trigger：通知直接丢掉，不占闸门。
    func testTriggerWhileDisabledDoesNotTakeGate() {
        let gate = FullscreenGate(); let animator = NoticeAnimator(gate: gate)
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
