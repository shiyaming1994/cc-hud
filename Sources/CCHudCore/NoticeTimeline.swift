import Foundation

/// 通知动画的时间轴（单位毫秒）。播放时每帧按真实流逝的时间、鼠标在不在信纸上推进 t，
/// 视图只按 t 画。三个时间点：revealEnd 展开完，exitStart 开始退场，total 播完。
///
/// 悬停保持：展开完以后鼠标停在信纸上，t 就不往前走；退场途中鼠标移回来，
/// t 拉回 exitStart，信纸重新亮起。鼠标离开后接着往下走。
public struct NoticeTimeline: Equatable {
    public let revealEnd: Double
    public let exitStart: Double
    public let total: Double
    public private(set) var t: Double

    public var finished: Bool { t >= total }

    public init(revealEnd: Double, exitStart: Double, total: Double) {
        self.revealEnd = revealEnd
        self.exitStart = exitStart
        self.total = total
        self.t = 0
    }

    public mutating func tick(_ dtMs: Double, hovering: Bool) {
        guard hovering else {
            t = min(t + dtMs, total)
            return
        }
        if t < revealEnd {
            // 还没展开完：不停，但停在展开完的那一刻
            t = min(t + dtMs, revealEnd)
        } else if t > exitStart {
            // 正在退场：拉回退场起点，信纸重新亮起
            t = exitStart
        }
        // 其余情况（展开完、还没退场）：停住不走
    }
}
