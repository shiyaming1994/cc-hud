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

    /// 从这一刻再过 dtMs 毫秒（这段时间里鼠标一直在、或者一直不在信纸上），时间轴走到哪。
    /// 不改自己；规则就是 tick 那一条，所以一步推到位和一小步一小步 tick 过去是同一个结果。
    /// 只往前推：dtMs 给负数当 0。
    public func advanced(by dtMs: Double, hovering: Bool) -> NoticeTimeline {
        var next = self
        next.tick(max(dtMs, 0), hovering: hovering)
        return next
    }
}
