import XCTest
import CCHudCore

/// 通知动画的时间轴：没悬停照常走；悬停时展开完就停住，退场途中移回来重新亮起。
final class NoticeTimelineTests: XCTestCase {
    func make() -> NoticeTimeline { NoticeTimeline(revealEnd: 1600, exitStart: 3400, total: 4000) }
    func testAdvancesWithoutHover() {
        var tl = make(); tl.tick(1000, hovering: false); XCTAssertEqual(tl.t, 1000)
        tl.tick(5000, hovering: false); XCTAssertEqual(tl.t, 4000); XCTAssertTrue(tl.finished)
    }
    func testHoverBeforeRevealKeepsGoingButStopsAtReveal() {
        var tl = make(); tl.tick(1000, hovering: true); XCTAssertEqual(tl.t, 1000)
        tl.tick(1000, hovering: true); XCTAssertEqual(tl.t, 1600)
    }
    func testHoverAfterRevealHolds() {
        var tl = make(); tl.tick(2000, hovering: false); tl.tick(60_000, hovering: true)
        XCTAssertEqual(tl.t, 2000); XCTAssertFalse(tl.finished)
    }
    func testHoverDuringExitRevives() {
        var tl = make(); tl.tick(3700, hovering: false); tl.tick(16, hovering: true); XCTAssertEqual(tl.t, 3400)
    }
    func testLeaveContinues() {
        var tl = make(); tl.tick(2000, hovering: false); tl.tick(9000, hovering: true); tl.tick(500, hovering: false)
        XCTAssertEqual(tl.t, 2500)
    }
}
