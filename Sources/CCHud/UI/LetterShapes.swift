import SwiftUI

// 信封动画里的几样东西：信封（背面、口袋、封盖）、火漆印和它裂开的两半、羽毛、小时钟。
// 路径照设计稿的 SVG 一段段抄；每个形状注明原图画布（viewBox）的大小，画的时候等比放进给的矩形里。

extension Color {
    /// 设计稿里的十六进制颜色 #RRGGBB
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

/// 信封动画的主色：火漆印、名章、羽毛、信头都用它。accent 是主色，hi 是高光，deep 是深色。
struct LetterPalette {
    let accent: Color
    let hi: Color
    let deep: Color

    /// 朱砂
    static let cinnabar = LetterPalette(accent: Color(hex: 0xF2654A), hi: Color(hex: 0xFF9F82), deep: Color(hex: 0xB9402B))

    /// 火漆印、羽毛共用的三段渐变：高光 → 主色 → 深色
    var stops: [Gradient.Stop] {
        [.init(color: hi, location: 0), .init(color: accent, location: 0.55), .init(color: deep, location: 1)]
    }
}

/// 把原图画布上的坐标换到给定的矩形里
private struct ViewBox {
    let rect: CGRect
    let width: CGFloat
    let height: CGFloat

    func callAsFunction(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: rect.minX + x / width * rect.width, y: rect.minY + y / height * rect.height)
    }
}

// MARK: 信封

/// 信封口袋（正面那一片，上沿是 V 形开口）。画布 240×156
struct EnvelopePocketShape: Shape {
    func path(in rect: CGRect) -> Path {
        let v = ViewBox(rect: rect, width: 240, height: 156)
        var p = Path()
        p.move(to: v(0, 10))
        p.addQuadCurve(to: v(9, 4), control: v(0, 0))
        p.addLine(to: v(120, 78))
        p.addLine(to: v(231, 4))
        p.addQuadCurve(to: v(240, 10), control: v(240, 0))
        p.addLine(to: v(240, 146))
        p.addQuadCurve(to: v(230, 156), control: v(240, 156))
        p.addLine(to: v(10, 156))
        p.addQuadCurve(to: v(0, 146), control: v(0, 156))
        p.closeSubpath()
        return p
    }
}

/// 口袋下半的两道折痕。画布 240×156
struct EnvelopeCreaseShape: Shape {
    func path(in rect: CGRect) -> Path {
        let v = ViewBox(rect: rect, width: 240, height: 156)
        var p = Path()
        p.move(to: v(3, 153))
        p.addLine(to: v(120, 92))
        p.addLine(to: v(237, 153))
        return p
    }
}

/// 封盖（尖朝下的三角）。画布 240×92
struct EnvelopeFlapShape: Shape {
    func path(in rect: CGRect) -> Path {
        let v = ViewBox(rect: rect, width: 240, height: 92)
        var p = Path()
        p.move(to: v(0, 8))
        p.addQuadCurve(to: v(8, 0), control: v(0, 0))
        p.addLine(to: v(232, 0))
        p.addQuadCurve(to: v(240, 8), control: v(240, 0))
        p.addLine(to: v(131, 83))
        p.addQuadCurve(to: v(109, 83), control: v(120, 91))
        p.closeSubpath()
        return p
    }
}

/// 信封最底下一层：深色圆角矩形，外圈一道亮边，带投影
struct EnvelopeBack: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 13)
            .fill(Color(hex: 0x1C1C22))
            .shadow(color: .black.opacity(0.40), radius: 16, y: 14)
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
                    .padding(-1)
            }
    }
}

/// 信封口袋：比黑色终端亮一档，靠描边分出轮廓
struct EnvelopePocket: View {
    var body: some View {
        ZStack {
            // 渐变从路径的最高点（左右两个圆角的顶，约 y 2.86）铺到底
            EnvelopePocketShape()
                .fill(LinearGradient(colors: [Color(hex: 0x4C4C57), Color(hex: 0x3B3B45)],
                                     startPoint: UnitPoint(x: 0.5, y: 2.86 / 156), endPoint: .bottom))
            EnvelopePocketShape().stroke(Color.white.opacity(0.24), lineWidth: 1)
            EnvelopeCreaseShape().stroke(Color.white.opacity(0.10), lineWidth: 1)
        }
    }
}

/// 封盖。inner 为真是翻开后露出的里面（更暗），否则是盖着时的外面
struct EnvelopeFlap: View {
    let inner: Bool

    var body: some View {
        ZStack {
            // 渐变从上沿铺到尖角的最低点（y 87）
            EnvelopeFlapShape()
                .fill(LinearGradient(colors: inner ? [Color(hex: 0x2A2A31), Color(hex: 0x32323A)]
                                                   : [Color(hex: 0x5A5A66), Color(hex: 0x4A4A55)],
                                     startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 87.0 / 92)))
            EnvelopeFlapShape().stroke(Color.white.opacity(inner ? 0.12 : 0.28), lineWidth: 1)
        }
    }
}

// MARK: 火漆印

/// 火漆印本体（不带投影）：一颗带高光的圆，里外各一圈细线。画布 28×28
struct WaxSealArt: View {
    let palette: LetterPalette
    let size: CGFloat

    var body: some View {
        let u = size / 28
        ZStack {
            Circle()
                .fill(RadialGradient(stops: palette.stops, center: UnitPoint(x: 0.38, y: 0.32),
                                     startRadius: 0, endRadius: 19.5 * u))
                .frame(width: 26 * u, height: 26 * u)
            Circle().stroke(Color.white.opacity(0.38), lineWidth: u).frame(width: 17 * u, height: 17 * u)
            Circle().stroke(Color.black.opacity(0.22), lineWidth: u).frame(width: 25 * u, height: 25 * u)
        }
        .frame(width: size, height: size)
    }
}

/// 完整的火漆印：贴在封盖尖上，带一点投影和主色的光晕
struct WaxSeal: View {
    let palette: LetterPalette
    let size: CGFloat

    var body: some View {
        WaxSealArt(palette: palette, size: size)
            .compositingGroup()
            .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
            .shadow(color: palette.accent.opacity(0.45), radius: 8)
    }
}

/// 火漆印沿裂缝分开的一半。side 为 -1 是左半，1 是右半。画布 28×28
struct WaxSealCrackShape: Shape {
    let side: Int

    func path(in rect: CGRect) -> Path {
        let v = ViewBox(rect: rect, width: 28, height: 28)
        let edge: CGFloat = side < 0 ? -1 : 29
        var p = Path()
        // 从上到下的一道锯齿裂缝，再沿这一半的外框绕回来
        p.move(to: v(14, -1))
        p.addLine(to: v(11, 6))
        p.addLine(to: v(16, 12))
        p.addLine(to: v(12, 18))
        p.addLine(to: v(15, 23))
        p.addLine(to: v(14, 29))
        p.addLine(to: v(edge, 29))
        p.addLine(to: v(edge, -1))
        p.closeSubpath()
        return p
    }
}

/// 裂开后的半颗火漆印
struct WaxSealHalf: View {
    let palette: LetterPalette
    let size: CGFloat
    let side: Int

    var body: some View {
        WaxSealArt(palette: palette, size: size).clipShape(WaxSealCrackShape(side: side))
    }
}

// MARK: 羽毛

/// 羽片的轮廓（左侧中间有一个缺口）。画布 28×100，羽根在下
struct FeatherVaneShape: Shape {
    func path(in rect: CGRect) -> Path {
        let v = ViewBox(rect: rect, width: 28, height: 100)
        var p = Path()
        p.move(to: v(14, 82))
        p.addCurve(to: v(4, 52), control1: v(8, 76), control2: v(4, 64))
        p.addLine(to: v(8.5, 50))
        p.addCurve(to: v(13.5, 3), control1: v(5, 38), control2: v(7, 20))
        p.addCurve(to: v(24, 40), control1: v(20, 14), control2: v(24, 28))
        p.addLine(to: v(20, 43))
        p.addCurve(to: v(14, 82), control1: v(24, 54), control2: v(22, 70))
        p.closeSubpath()
        return p
    }
}

/// 羽片上从羽轴斜出去的六道纹路。画布 28×100
struct FeatherBarbsShape: Shape {
    func path(in rect: CGRect) -> Path {
        let v = ViewBox(rect: rect, width: 28, height: 100)
        let barbs: [(CGPoint, CGPoint)] = [
            (v(13.7, 34), v(7.5, 26)), (v(13.7, 48), v(6, 40)), (v(13.8, 64), v(7, 57)),
            (v(14.3, 28), v(21, 20)), (v(14.3, 46), v(22.5, 38)), (v(14.2, 62), v(21.5, 55)),
        ]
        var p = Path()
        for (from, to) in barbs {
            p.move(to: from)
            p.addLine(to: to)
        }
        return p
    }
}

/// 羽轴：从羽根一直到羽尖。画布 28×100
struct FeatherShaftShape: Shape {
    func path(in rect: CGRect) -> Path {
        let v = ViewBox(rect: rect, width: 28, height: 100)
        var p = Path()
        p.move(to: v(14, 97))
        p.addCurve(to: v(13.5, 4), control1: v(14, 80), control2: v(13.8, 40))
        return p
    }
}

/// 羽根两侧的四根绒毛。画布 28×100
struct FeatherDownShape: Shape {
    func path(in rect: CGRect) -> Path {
        let v = ViewBox(rect: rect, width: 28, height: 100)
        let curves: [(CGPoint, CGPoint, CGPoint, CGPoint)] = [
            (v(13.8, 84), v(10, 82), v(7.5, 79), v(6, 75)),
            (v(13.8, 88), v(10.5, 87), v(8, 85), v(6.5, 82)),
            (v(14.2, 84), v(18, 82), v(20.5, 79), v(22, 75)),
            (v(14.2, 87), v(17.5, 86), v(20, 84), v(21.5, 81)),
        ]
        var p = Path()
        for (from, c1, c2, to) in curves {
            p.move(to: from)
            p.addCurve(to: to, control1: c1, control2: c2)
        }
        return p
    }
}

/// 一根羽毛，羽根在下、羽尖在上。unit 是原图 1 个单位画多少 pt（整根占 28×100 个单位）
struct Feather: View {
    let palette: LetterPalette
    let unit: CGFloat

    var body: some View {
        ZStack {
            // 渐变从羽尖（y 3）铺到羽片的最低点（y 82）
            FeatherVaneShape()
                .fill(LinearGradient(stops: palette.stops,
                                     startPoint: UnitPoint(x: 0.5, y: 0.03), endPoint: UnitPoint(x: 0.5, y: 0.82)))
            FeatherBarbsShape().stroke(Color.white.opacity(0.22), style: StrokeStyle(lineWidth: 0.8 * unit, lineCap: .round))
            FeatherShaftShape().stroke(palette.hi, style: StrokeStyle(lineWidth: 1.3 * unit, lineCap: .round))
            FeatherDownShape().stroke(palette.hi.opacity(0.7), style: StrokeStyle(lineWidth: unit, lineCap: .round))
        }
        .frame(width: 28 * unit, height: 100 * unit)
        .compositingGroup()
        .shadow(color: .black.opacity(0.28), radius: 8, y: 4)
    }
}

// MARK: 时钟

/// 截止时间前面的小时钟：一个圈加两根指针。画布 12×12
struct ClockShape: Shape {
    func path(in rect: CGRect) -> Path {
        let v = ViewBox(rect: rect, width: 12, height: 12)
        var p = Path()
        p.addEllipse(in: CGRect(origin: v(1, 1), size: CGSize(width: rect.width * 10 / 12, height: rect.height * 10 / 12)))
        p.move(to: v(6, 3.3))
        p.addLine(to: v(6, 6))
        p.addLine(to: v(7.8, 7.2))
        return p
    }
}
