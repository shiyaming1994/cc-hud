import XCTest
@testable import CCHudCore

/// 全屏动画闸门：同一时间只放行一个，其余按先来后到排队。
@MainActor final class FullscreenGateTests: XCTestCase {
    func testAcquireWhenIdleRunsImmediately() {
        let g = FullscreenGate(); var ran = false
        g.acquire("a") { ran = true }
        XCTAssertTrue(ran); XCTAssertEqual(g.holder, "a")
    }
    func testSecondAcquireWaitsUntilRelease() {
        let g = FullscreenGate(); var order: [String] = []
        g.acquire("a") { order.append("a") }
        g.acquire("b") { order.append("b") }
        XCTAssertEqual(order, ["a"])
        g.release("a")
        XCTAssertEqual(order, ["a", "b"]); XCTAssertEqual(g.holder, "b")
    }
    func testReleaseByNonHolderIsIgnored() {
        let g = FullscreenGate()
        g.acquire("a") {}
        g.release("b")
        XCTAssertEqual(g.holder, "a")
    }
    func testCancelPendingDropsQueued() {
        let g = FullscreenGate(); var ranB = false
        g.acquire("a") {}
        g.acquire("b") { ranB = true }
        g.cancelPending("b"); g.release("a")
        XCTAssertFalse(ranB); XCTAssertNil(g.holder)
    }
    func testWaitersRunInFifoOrder() {
        let g = FullscreenGate(); var order: [String] = []
        g.acquire("a") {}
        g.acquire("b") { order.append("b") }
        g.acquire("c") { order.append("c") }
        g.release("a"); g.release("b")
        XCTAssertEqual(order, ["b", "c"])
    }

    // 下面两条钉「可重入」：生产代码会在放行的闭包里当场 release（放行后发现没东西可播）。
    // 闸门要先把 holder、等待队列改好再执行闭包，闭包里调回来才不会错。
    func testReleaseInsideBodyOfIdleAcquire() {
        let g = FullscreenGate(); var ran = false
        g.acquire("a") { g.release("a") }
        XCTAssertNil(g.holder)
        g.acquire("b") { ran = true }
        XCTAssertTrue(ran); XCTAssertEqual(g.holder, "b")
    }
    func testReleaseInsideAdmittedBodyChainsToNextWaiter() {
        let g = FullscreenGate(); var order: [String] = []
        g.acquire("a") {}
        g.acquire("b") { order.append("b"); g.release("b") }
        g.acquire("c") { order.append("c") }
        g.release("a")
        XCTAssertEqual(order, ["b", "c"]); XCTAssertEqual(g.holder, "c")
    }
}
