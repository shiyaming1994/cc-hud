import Foundation

/// 信封动画的关键帧：给一个时刻 t（毫秒），算出各个部件此刻的位置、角度、透明度。只有数，不画东西。
/// 时间点和数值照设计稿的时间表和两套关键帧（普通信封、紧急版）。
/// 长度单位 pt，原点是信纸最终的中心，x 向右、y 向下；角度是度，顺时针为正；进度都是 0…1。
public struct LetterAlertMotion: Equatable, Sendable {
    // MARK: 时间表和尺寸

    /// 时间表（毫秒）：入场 0–600 · 拆封 600–1600 · 停留 1600–3400 · 退场 3400–4000。
    /// 退场的起点和整段的总长单独立出来：退场的关键帧、播放用的时间轴都从这里取。
    public static let exitStart: Double = 3400
    public static let total: Double = 4000

    /// 信封的宽高，和它落点的中心 y（在信纸最终中心的下方）
    public static let envelopeSize = CGSize(width: 320, height: 208)
    public static let envelopeCenterY: Double = 190
    /// 信纸还在信封里时的宽高
    public static let foldedPaperSize = CGSize(width: 296, height: 180)
    /// 信纸展开后的宽
    public static let paperWidth: Double = 720

    // MARK: 各部件的运动量

    /// 入场：整封信相对落点的位移、转角、缩放、透明度、模糊
    public struct Flight: Equatable, Sendable {
        public let x, y, rotation, scale, opacity, blur: Double
    }
    /// 一块文字的揭开：progress 是从遮罩下方升上来的进度，opacity 是它自己的透明度
    public struct Reveal: Equatable, Sendable {
        public let progress, opacity: Double
    }
    /// 名章：缩放、转角、透明度；ripple 是砸下后外圈墨环散开的进度
    public struct Stamp: Equatable, Sendable {
        public let scale, rotation, opacity, ripple: Double
    }
    /// 退场：整体的透明度、y 位移（上移为负）、缩放、模糊
    public struct Exit: Equatable, Sendable {
        public let opacity, y, scale, blur: Double
    }
    /// 紧急版的速度线：透明度和长度比例
    public struct SpeedLines: Equatable, Sendable {
        public let opacity, stretch: Double
    }
    /// 信纸的中心 y、宽、高、圆角（中心 x 恒为 0）
    public struct PaperFrame: Equatable, Sendable {
        public let centerY, width, height, cornerRadius: Double
    }

    public let flight: Flight
    /// 火漆印裂开前的放大
    public let sealPulse: Double
    /// 火漆印裂开了没有；crack 是两半飞开的进度，crackOpacity 是碎片的透明度
    public let cracked: Bool
    public let crack: Double
    public let crackOpacity: Double
    /// 封盖翻开的角度：0 盖着，180 完全翻到上面
    public let flapAngle: Double
    /// 信纸从信封里抽出的进度
    public let rise: Double
    /// 信纸放大的进度；带轻回弹，途中会略超过 1
    public let grow: Double
    /// 信纸开始放大了没有：从这一刻起信纸从信封里跳到最前面
    public let unfolding: Bool
    /// 信封落下退场的进度
    public let envelopeOut: Double
    /// 多封时后面的信错开的进度
    public let sheets: Double
    /// 三块文字：信头、标题、落款
    public let header: Reveal
    public let title: Reveal
    public let signature: Reveal
    public let stamp: Stamp
    /// 名章砸下时信纸的下沉量
    public let jolt: Double
    public let exit: Exit
    /// 紧急版：羽毛在 24° 斜插之外额外甩动的角度
    public let swing: Double
    /// 紧急版：停留中整封信左右抖动的 x 位移
    public let shake: Double
    public let speedLines: SpeedLines

    /// 放大进度，夹在 0…1 之间（不带回弹）
    public var growClamped: Double { min(max(grow, 0), 1) }
    /// 信纸露出来了没有：开始从信封里往外抽就算
    public var paperShowing: Bool { rise > 0 }

    public init(t: Double, urgent: Bool) {
        let timing = urgent ? Timing.urgent : Timing.plain
        let out = LetterEase.out, easeIn = LetterEase.easeIn, settle = LetterEase.settle, dash = LetterEase.dash

        // 入场
        if urgent {
            // 从更远处冲进来，360 急停并冲过头一点，460 回弹，600 归位
            flight = Flight(
                x: track(t, [Key(0, 560), Key(360, -14, dash), Key(460, 5), Key(600, 0)]),
                y: track(t, [Key(0, -280), Key(360, 7, dash), Key(460, -2), Key(600, 0)]),
                rotation: track(t, [Key(0, 16), Key(360, -4, dash), Key(460, 1.5), Key(600, 0)]),
                scale: 1,
                opacity: track(t, [Key(0, 0), Key(50, 1, out)]),
                blur: track(t, [Key(0, 12), Key(360, 0, dash)]))
        } else {
            // 从右上方滑进来，快到时略冲过头再归位
            flight = Flight(
                x: track(t, [Key(0, 240), Key(504, -5, out), Key(600, 0)]),
                y: track(t, [Key(0, -150), Key(504, 4), Key(600, 0)]),
                rotation: track(t, [Key(0, 12), Key(480, -2, out), Key(600, 0)]),
                scale: track(t, [Key(0, 0.9), Key(600, 1, out)]),
                opacity: track(t, [Key(0, 0), Key(150, 1, out)]),
                blur: track(t, [Key(0, 6), Key(360, 0, out)]))
        }

        // 拆封：裂印、翻盖、抽信、放大，信封落下
        sealPulse = track(t, [Key(timing.pulse.from, 1), Key(timing.pulse.to, 1.15, out)])
        cracked = t >= timing.crack.from
        crack = track(t, [Key(timing.crack.from, 0), Key(timing.crack.to, 1, out)])
        crackOpacity = track(t, [Key(timing.crack.from, 1), Key(timing.crack.to, 0, easeIn)])
        flapAngle = track(t, [Key(timing.flap.from, 0), Key(timing.flap.to, 180)])
        rise = track(t, [Key(timing.rise.from, 0), Key(timing.rise.to, 1, out)])
        grow = track(t, [Key(timing.grow.from, 0), Key(timing.grow.to, 1, settle)])
        unfolding = t >= timing.grow.from
        envelopeOut = track(t, [Key(timing.envelopeOut.from, 0), Key(timing.envelopeOut.to, 1, easeIn)])
        sheets = track(t, [Key(timing.sheets.from, 0), Key(timing.sheets.to, 1, out)])

        // 文字三块依次揭开：每块比上一块晚 80，升起用 420，淡入用 200
        func reveal(_ index: Double) -> Reveal {
            let start = timing.text + index * 80
            return Reveal(progress: track(t, [Key(start, 0), Key(start + 420, 1, out)]),
                          opacity: track(t, [Key(start, 0), Key(start + 200, 1, out)]))
        }
        header = reveal(0)
        title = reveal(1)
        signature = reveal(2)

        // 盖章：120 毫秒砸下，再用 120 毫秒回到原大；砸下那一刻信纸下沉、墨环散开
        let hit = timing.stamp + 120
        stamp = Stamp(
            scale: track(t, [Key(timing.stamp, 1.9), Key(hit, 0.94, easeIn), Key(hit + 120, 1, out)]),
            rotation: track(t, [Key(timing.stamp, -20), Key(hit, -8, easeIn)]),
            opacity: track(t, [Key(timing.stamp, 0), Key(timing.stamp + 60, 1, out)]),
            ripple: track(t, [Key(hit, 0), Key(hit + 360, 1, out)]))
        jolt = track(t, [Key(hit, 0), Key(hit + 50, 3, out), Key(hit + 240, 0)])

        // 退场：模糊晚 300 毫秒才开始
        let exitStart = Self.exitStart, total = Self.total
        exit = Exit(
            opacity: track(t, [Key(exitStart, 1), Key(total, 0, easeIn)]),
            y: track(t, [Key(exitStart, 0), Key(total, -12, easeIn)]),
            scale: track(t, [Key(exitStart, 1), Key(total, 0.98, easeIn)]),
            blur: track(t, [Key(exitStart + 300, 0), Key(total, 4, easeIn)]))

        // 紧急版独有：羽毛甩动（急停后、信纸放大时、停留中各一次），停留中整封抖一下，入场的速度线
        if urgent {
            swing = track(t, [Key(350, 10), Key(430, -20, out), Key(530, 11), Key(630, -6), Key(730, 3), Key(860, 0)])
                + track(t, [Key(timing.grow.from, 0), Key(timing.grow.from + 140, 9, out), Key(timing.grow.to + 100, 0)])
                + track(t, [Key(2400, 0), Key(2500, -12, out), Key(2600, 7), Key(2700, -3), Key(2800, 0)])
            shake = track(t, [Key(2400, 0), Key(2450, -7), Key(2500, 7), Key(2550, -5),
                              Key(2600, 4), Key(2660, -2), Key(2740, 0)])
            speedLines = SpeedLines(
                opacity: track(t, [Key(20, 0), Key(80, 0.85, out), Key(360, 0.5), Key(440, 0)]),
                stretch: track(t, [Key(0, 1), Key(360, 0.45, out), Key(440, 0.2)]))
        } else {
            swing = 0
            shake = 0
            speedLines = SpeedLines(opacity: 0, stretch: 1)
        }
    }

    /// 信纸此刻的位置和大小。cardHeight 是信纸展开后的高度（随标题行数变）。
    /// 先在信封里（上沿比信封上沿低 12），抽出后下沿比信封上沿高 4，放大时移回原点。
    public func paperFrame(cardHeight: Double) -> PaperFrame {
        let envelopeTop = Self.envelopeCenterY - Self.envelopeSize.height / 2
        let folded = Self.foldedPaperSize
        let inside = envelopeTop + 12 + folded.height / 2
        let pulled = envelopeTop - 4 - folded.height / 2
        return PaperFrame(
            centerY: inside + (pulled - inside) * rise + (0 - pulled) * grow + jolt,
            width: folded.width + (Self.paperWidth - folded.width) * grow,
            height: folded.height + (cardHeight - folded.height) * grow,
            cornerRadius: 6 + 8 * growClamped)
    }
}

/// 拆封阶段各个动作的起止时刻（毫秒）。紧急版整体提前约 60 毫秒。
private struct Timing {
    let pulse, crack, flap, rise, grow, envelopeOut, sheets: (from: Double, to: Double)
    /// 信头开始揭开、名章出现的时刻
    let text, stamp: Double

    static let plain = Timing(pulse: (600, 680), crack: (680, 920), flap: (680, 960), rise: (800, 1100),
                              grow: (1020, 1400), envelopeOut: (1050, 1400), sheets: (1320, 1580),
                              text: 1300, stamp: 1520)
    static let urgent = Timing(pulse: (600, 660), crack: (660, 880), flap: (660, 920), rise: (760, 1040),
                               grow: (980, 1340), envelopeOut: (1000, 1340), sheets: (1260, 1520),
                               text: 1240, stamp: 1460)
}

/// 关键帧曲线上的一个点：到 at（毫秒）时取 value；ease 是「上一个点到这个点」这一段的缓动。
private struct Key {
    let at: Double
    let value: Double
    let ease: (Double) -> Double

    init(_ at: Double, _ value: Double, _ ease: @escaping (Double) -> Double = LetterEase.inOut) {
        self.at = at
        self.value = value
        self.ease = ease
    }
}

/// 曲线在 t 时刻的值：第一个点之前取第一个值，最后一个点之后取最后一个值，中间按那一段的缓动插值。
private func track(_ t: Double, _ keys: [Key]) -> Double {
    guard let first = keys.first, let last = keys.last else { return 0 }
    if t <= first.at { return first.value }
    for (prev, next) in zip(keys, keys.dropFirst()) where t < next.at {
        let u = (t - prev.at) / (next.at - prev.at)
        return prev.value + (next.value - prev.value) * next.ease(u)
    }
    return last.value
}
