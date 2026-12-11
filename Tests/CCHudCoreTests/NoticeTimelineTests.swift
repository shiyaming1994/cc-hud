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

    // ---- advanced(by:hovering:)：从这一刻往前推一段时间，算出那时的时间轴，不改自己 ----

    /// 悬停停住的时刻和退场起点是同一个（信封动画用的就是这种）
    func makeHoldAtExit() -> NoticeTimeline { NoticeTimeline(revealEnd: 3400, exitStart: 3400, total: 4000) }
    /// 先不悬停走到 start
    func at(_ start: Double, _ tl: NoticeTimeline) -> NoticeTimeline { tl.advanced(by: start, hovering: false) }

    /// 一步推到位，和一小步一小步 tick 过去的结果一样：画面每帧现算的 t 和一路记账记下来的 t 是同一个数
    func testAdvancedMatchesRepeatedTicks() {
        let step = 1000.0 / 120   // 按 120 帧/秒的间隔一小步一小步走
        for base in [make(), makeHoldAtExit()] {
            for hovering in [false, true] {
                for start in [0.0, 900, 1590, 1600, 2500, 3390, 3400, 3700, 3990] {
                    for steps in [12, 84, 600] {   // 0.1 秒、0.7 秒、5 秒
                        var origin = base; origin.tick(start, hovering: false)
                        var stepped = origin
                        for _ in 0..<steps { stepped.tick(step, hovering: hovering) }
                        XCTAssertEqual(origin.advanced(by: step * Double(steps), hovering: hovering).t, stepped.t, accuracy: 1e-6,
                                       "从 \(start) 起、hovering=\(hovering)、\(steps) 步、revealEnd=\(base.revealEnd)")
                    }
                }
            }
        }
    }
    /// 悬停着：推多久都不越过停住的那一刻
    func testAdvancedHoveringNeverPassesHoldPoint() {
        XCTAssertEqual(at(1000, make()).advanced(by: 60_000, hovering: true).t, 1600)
        XCTAssertEqual(at(2000, make()).advanced(by: 60_000, hovering: true).t, 2000)
        XCTAssertEqual(at(2000, makeHoldAtExit()).advanced(by: 1000, hovering: true).t, 3000)
        XCTAssertEqual(at(2000, makeHoldAtExit()).advanced(by: 60_000, hovering: true).t, 3400)
        XCTAssertEqual(at(3400, makeHoldAtExit()).advanced(by: 60_000, hovering: true).t, 3400)
        XCTAssertFalse(at(3400, makeHoldAtExit()).advanced(by: 60_000, hovering: true).finished)
    }
    /// 退场途中悬停：拉回退场起点，推多久都停在那儿
    func testAdvancedHoveringDuringExitPullsBack() {
        for dt in [0.0, 16, 60_000] {
            XCTAssertEqual(at(3700, make()).advanced(by: dt, hovering: true).t, 3400)
            XCTAssertEqual(at(3700, makeHoldAtExit()).advanced(by: dt, hovering: true).t, 3400)
        }
    }
    /// 没悬停：照常走，到 total 封顶
    func testAdvancedCapsAtTotal() {
        XCTAssertEqual(at(3900, make()).advanced(by: 50, hovering: false).t, 3950)
        let end = at(3900, make()).advanced(by: 5000, hovering: false)
        XCTAssertEqual(end.t, 4000); XCTAssertTrue(end.finished)
    }
    /// 不改自己；只往前推，给负数当 0（这一帧的时刻比起点还早一点点时，画面就停在起点）
    func testAdvancedLeavesOriginalAndIgnoresNegative() {
        let tl = at(1000, make())
        XCTAssertEqual(tl.advanced(by: 500, hovering: false).t, 1500)
        XCTAssertEqual(tl.t, 1000, "原来的值没变")
        XCTAssertEqual(tl.advanced(by: -50, hovering: false), tl)
        XCTAssertEqual(make().advanced(by: -50, hovering: true).t, 0)
    }
}
