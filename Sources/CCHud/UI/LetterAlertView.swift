import AppKit
import SwiftUI
import CCHudCore

/// 一批通知在信上要画的东西：开播那一刻由通知算好，播放期间不变。
/// 几封一起来时信纸上写第一封，紧不紧急也按第一封算；其余的只在信头右边提一句、在背后露出叠纸。
struct LetterAlertContent: Equatable {
    /// 紧急版：带一根羽毛，冲进来，停留中抖一下
    let urgent: Bool
    /// 信头那几个字
    let headline: String
    /// 紧急版信头旁的红标签；不是紧急版、或没给文字就没有
    let tag: String?
    /// 几封一起来时信头右边的说明
    let countLabel: String?
    /// 标题，最多两行
    let titleLines: [String]
    /// 落款的发件人
    let sender: String?
    /// 名章上的字；发件人不是 2 到 3 个汉字就不盖
    let stampChars: [Character]?
    /// 落款行左边的截止时间
    let dueLabel: String?
    /// 信纸背后露出几张叠纸（最多 2 张）
    let backSheets: Int
    /// 深色信纸
    let paperDark: Bool

    init(notices: [NoticePayload], paperDark: Bool) {
        let first = notices.first
        urgent = first?.urgent == true
        headline = Self.oneLine(first?.label) ?? "新通知"
        tag = urgent ? Self.oneLine(first?.tag) : nil
        countLabel = LetterAlertSpec.countLabel(senders: notices.map(\.from))
        titleLines = LetterAlertSpec.titleLines(Self.oneLine(first?.title) ?? "")
        sender = Self.oneLine(first?.from)
        stampChars = sender.flatMap(LetterAlertSpec.stampChars)
        dueLabel = LetterAlertSpec.dueLabel(first?.due)
        backSheets = min(max(notices.count - 1, 0), 2)
        self.paperDark = paperDark
    }

    /// 落款行（截止时间、发件人）有东西可写才占地方
    var hasSignature: Bool { sender != nil || dueLabel != nil }

    /// 信纸展开后的高度：两行标题 279，一行 235
    var cardHeight: CGFloat {
        Metrics.padTop + Metrics.headerHeight + Metrics.ruleGap + Metrics.ruleHeight
            + Metrics.titleGap + Metrics.titleLineHeight * CGFloat(titleLines.count)
            + (hasSignature ? Metrics.signatureGap + Metrics.signatureHeight : 0) + Metrics.padBottom
    }

    /// 信上每一项只占一行：去掉首尾空白，中间的换行换成空格；空的当成没有
    private static func oneLine(_ s: String?) -> String? {
        guard let s else { return nil }
        let joined = s.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return joined.isEmpty ? nil : joined
    }
}

/// 信纸上的尺寸（pt，照设计稿的数值表）
private enum Metrics {
    static let paperWidth: CGFloat = LetterAlertMotion.paperWidth
    static let padTop: CGFloat = 38, padSide: CGFloat = 46, padBottom: CGFloat = 34
    static let innerWidth: CGFloat = paperWidth - padSide * 2
    static let headerHeight: CGFloat = 24
    static let ruleGap: CGFloat = 16, ruleHeight: CGFloat = 1
    static let titleGap: CGFloat = 20, titleLineHeight: CGFloat = 44
    static let signatureGap: CGFloat = 26, signatureHeight: CGFloat = 32
    static let stamp: CGFloat = 64
    static let seal: CGFloat = 34
    /// 羽毛原图 1 个单位画多少 pt：整根 28×100 个单位，画出来约 65×231
    static let featherUnit: CGFloat = 2.31
    /// 封盖的高（原图 240×92，等比放到信封的宽）
    static let flapHeight: CGFloat = 92 * LetterAlertMotion.envelopeSize.width / 240
}

/// 舞台：动画铺满整块屏。原点（信纸最终的中心）在屏宽正中；上下由信纸停下来时的上沿定（LetterAlertSpec.paperTop：
/// 一般在屏高 35% 处，矮屏上往下放，给紧急版的羽毛留地方）。1080 以上的大屏整体放大。各部件之间的相对位置不受影响。
/// 悬停判定（LetterAlertView.paperRect）也用这个舞台，信纸画在哪、悬停就按哪算。
private struct LetterAlertStage {
    let origin: CGPoint
    let scale: CGFloat

    init(size: CGSize, cardHeight: CGFloat) {
        let s = LetterAlertSpec.screenScale(height: size.height)
        // 信纸停下来时左上角落在整点上，边线和字不发虚
        let left = (size.width / 2 - s * Metrics.paperWidth / 2).rounded()
        let top = LetterAlertSpec.paperTop(screenHeight: size.height, cardHeight: cardHeight)
        origin = CGPoint(x: left + s * Metrics.paperWidth / 2, y: top + s * cardHeight / 2)
        scale = s
    }

    /// 舞台坐标（原点在信纸最终的中心）→ 窗口坐标（左上原点）
    var transform: CGAffineTransform {
        .zoom(scale, scale).then(.move(origin.x, origin.y))
    }
}

/// 通知动画的正式样式：一封信飞进来，火漆印裂开，信纸抽出放大，文字揭开，盖章，退场；紧急的带一根羽毛。
/// 怎么画只由时刻 t（毫秒）决定：各部件此刻的位置、角度、透明度都取自 LetterAlertMotion，这里只管摆和画。
/// 摆法照设计稿的参考实现：每个部件定好尺寸，再用一次仿射变换放到舞台坐标里（原点 = 信纸最终的中心）。
struct LetterAlertView: View {
    let content: LetterAlertContent
    /// 时间轴当前时刻（毫秒）
    let t: Double

    private let palette = LetterPalette.cinnabar
    private var colors: PaperColors { PaperColors(dark: content.paperDark, palette: palette) }

    var body: some View {
        GeometryReader { geo in
            let stage = LetterAlertStage(size: geo.size, cardHeight: content.cardHeight)
            let motion = LetterAlertMotion(t: t, urgent: content.urgent)
            Layers {
                if motion.speedLines.opacity > 0 { speedLines(motion) }
                letter(motion)
            }
            .transformEffect(stage.transform)
        }
        .ignoresSafeArea()
    }

    /// 信纸此刻在窗口里的矩形（左上原点，同 SwiftUI 全局坐标），悬停判定用；信纸还在信封里时没有。
    static func paperRect(content: LetterAlertContent, t: Double, in size: CGSize) -> CGRect? {
        let motion = LetterAlertMotion(t: t, urgent: content.urgent)
        guard motion.paperShowing else { return nil }
        let paper = motion.paperFrame(cardHeight: content.cardHeight)
        let stage = LetterAlertStage(size: size, cardHeight: content.cardHeight)
        return CGRect(x: -paper.width / 2, y: paper.centerY - paper.height / 2, width: paper.width, height: paper.height)
            .applying(letterTransform(motion).then(stage.transform))
    }

    // MARK: 整封信

    /// 信封、信纸、文字、名章、羽毛摞在一起。入场的飞入和淡入、退场的上浮和淡出、紧急版的抖动都作用在这一整摞上。
    /// 层次：信封背面 1 · 翻开的封盖 2 · 羽毛 3 · 信纸 4 · 口袋 5 · 盖着的封盖 6 · 火漆印 7 · 叠纸 8；
    /// 信纸一开始放大，就连同羽毛、文字跳到最前（9、10、11）。
    private func letter(_ m: LetterAlertMotion) -> some View {
        let paper = m.paperFrame(cardHeight: content.cardHeight)
        return Layers {
            if m.envelopeOut < 1 { envelope(m) }
            if m.sheets > 0 { backSheets(m, paper) }
            if content.urgent { feather(m, paper).zIndex(m.unfolding ? 9 : 3) }
            paperSheet(m, paper).zIndex(m.unfolding ? 10 : 4)
            if m.unfolding { text(m, paper).zIndex(11) }
        }
        .compositingGroup()
        .blur(radius: m.flight.blur + m.exit.blur)
        .opacity(m.flight.opacity * m.exit.opacity)
        .transformEffect(Self.letterTransform(m))
    }

    /// 入场：绕信封的落点转、缩，再位移。退场和抖动：绕原点缩，再位移。两段不会同时起作用。
    private static func letterTransform(_ m: LetterAlertMotion) -> CGAffineTransform {
        let pivot = LetterAlertMotion.envelopeCenterY
        return CGAffineTransform.move(0, -pivot)
            .then(.zoom(m.flight.scale, m.flight.scale))
            .then(.turn(degrees: m.flight.rotation))
            .then(.move(m.flight.x, m.flight.y + pivot))
            .then(.zoom(m.exit.scale, m.exit.scale))
            .then(.move(m.shake, m.exit.y))
    }

    // MARK: 信封

    /// 信封自己的坐标（左上原点）→ 舞台坐标。落下退场时绕信封中心转 4°、缩到 0.9、下移 80。
    private static func envelopeTransform(_ m: LetterAlertMotion) -> CGAffineTransform {
        let size = LetterAlertMotion.envelopeSize
        let out = m.envelopeOut
        return CGAffineTransform.move(-size.width / 2, -size.height / 2)
            .then(.zoom(1 - 0.1 * out, 1 - 0.1 * out))
            .then(.turn(degrees: 4 * out))
            .then(.move(0, LetterAlertMotion.envelopeCenterY + 80 * out))
    }

    @ViewBuilder
    private func envelope(_ m: LetterAlertMotion) -> some View {
        let size = LetterAlertMotion.envelopeSize
        let place = Self.envelopeTransform(m)
        // 封盖绕上沿翻：0° 盖着，过了 90° 翻到上面、露出里面
        let flapOpen = m.flapAngle > 90
        let flapScale = cos(m.flapAngle * .pi / 180)

        envelopeLayer(EnvelopeBack().frame(width: size.width, height: size.height), m, place)
            .zIndex(1)
        if flapOpen {
            envelopeLayer(EnvelopeFlap(inner: true)
                .frame(width: size.width, height: Metrics.flapHeight)
                .scaleEffect(x: 1, y: flapScale, anchor: .top), m, place)
                .zIndex(2)
        }
        envelopeLayer(EnvelopePocket().frame(width: size.width, height: size.height), m, place)
            .zIndex(5)
        if !flapOpen {
            envelopeLayer(EnvelopeFlap(inner: false)
                .frame(width: size.width, height: Metrics.flapHeight)
                .compositingGroup()
                .shadow(color: .black.opacity(0.35), radius: 3, y: 2)
                .scaleEffect(x: 1, y: flapScale, anchor: .top), m, place)
                .zIndex(6)
        }
        seal(m, place)
    }

    /// 信封的一层：各层共用同一套落下退场的模糊、淡出和变换
    private func envelopeLayer(_ layer: some View, _ m: LetterAlertMotion, _ place: CGAffineTransform) -> some View {
        layer
            .blur(radius: 4 * m.envelopeOut)
            .opacity(1 - m.envelopeOut)
            .transformEffect(place)
    }

    /// 火漆印贴在封盖尖上：先放大一下，再裂成两半飞开淡出，溅出四粒碎屑
    @ViewBuilder
    private func seal(_ m: LetterAlertMotion, _ place: CGAffineTransform) -> some View {
        let size = Metrics.seal
        let center = CGPoint(x: LetterAlertMotion.envelopeSize.width / 2, y: 80 * LetterAlertMotion.envelopeSize.width / 240)
        if !m.cracked {
            WaxSeal(palette: palette, size: size)
                .transformEffect(CGAffineTransform.move(-size / 2, -size / 2)
                    .then(.zoom(m.sealPulse, m.sealPulse))
                    .then(.move(center.x, center.y))
                    .then(place))
                .zIndex(7)
        } else if m.crackOpacity > 0 {
            ForEach([-1, 1], id: \.self) { side in
                let s = CGFloat(side)
                WaxSealHalf(palette: palette, size: size, side: side)
                    .transformEffect(CGAffineTransform.move(-size / 2, -size / 2)
                        .then(.zoom(1.15, 1.15))
                        .then(.turn(degrees: 28 * s * m.crack))
                        .then(.move(center.x + 20 * s * m.crack, center.y + 18 * m.crack))
                        .then(place))
                    .opacity(m.crackOpacity)
                    .zIndex(7)
            }
            ForEach(Self.crumbs.indices, id: \.self) { i in
                let crumb = Self.crumbs[i]
                let angle = crumb.angle * .pi / 180
                Circle().fill(palette.hi)
                    .frame(width: crumb.radius * 2, height: crumb.radius * 2)
                    .transformEffect(CGAffineTransform
                        .move(center.x + cos(angle) * crumb.distance * m.crack - crumb.radius,
                              center.y + sin(angle) * crumb.distance * m.crack - crumb.radius)
                        .then(place))
                    .opacity(m.crackOpacity)
                    .zIndex(7)
            }
        }
    }

    /// 碎屑飞出去的方向（度）、距离、半径
    private static let crumbs: [(angle: CGFloat, distance: CGFloat, radius: CGFloat)] =
        [(-150, 26, 2.5), (-105, 32, 2), (-60, 30, 2.5), (-15, 24, 2)]

    // MARK: 信纸

    /// 信纸：在信封里时是一张只有示意横线的小纸；放大时宽高逐帧变（不是缩放），横线淡掉，阴影加深
    private func paperSheet(_ m: LetterAlertMotion, _ paper: LetterAlertMotion.PaperFrame) -> some View {
        let shape = RoundedRectangle(cornerRadius: paper.cornerRadius)
        let hint = min(max(1 - m.grow * 2.2, 0), 1)
        return shape.fill(colors.paper)
            .overlay(alignment: .topLeading) {
                if hint > 0 {
                    placeholderLines(width: paper.width - 44).offset(x: 22, y: 26).opacity(hint)
                }
            }
            .overlay { shape.strokeBorder(colors.ring, lineWidth: 1) }
            // 两层阴影各算各的（一层大而淡、一层小而实），所以各垫一张同样的纸，不串着加
            .background {
                shape.fill(colors.paper).shadow(color: .black.opacity(0.3 * m.growClamped), radius: 45, y: 34)
            }
            .background {
                shape.fill(colors.paper).shadow(color: .black.opacity(0.08 + 0.1 * m.growClamped), radius: 7, y: 4)
            }
            .frame(width: paper.width, height: paper.height)
            .transformEffect(.move(-paper.width / 2, paper.centerY - paper.height / 2))
    }

    /// 小纸上的示意：一道主色短杠，四条长短不一的横线
    private func placeholderLines(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Capsule().fill(palette.accent.opacity(0.55)).frame(width: 64, height: 6)
            ForEach(Array([1, 0.86, 1, 0.62].enumerated()), id: \.offset) { _, fraction in
                Rectangle().fill(colors.lines).frame(width: width * fraction, height: 1.5)
            }
        }
    }

    /// 多封时信纸背后错开的一两张：和信纸同样大小，各自偏一点、转一点
    @ViewBuilder
    private func backSheets(_ m: LetterAlertMotion, _ paper: LetterAlertMotion.PaperFrame) -> some View {
        let shape = RoundedRectangle(cornerRadius: paper.cornerRadius)
        // 偏得远的那张先画，压在下面
        ForEach((0..<content.backSheets).reversed(), id: \.self) { i in
            let fan = Self.sheetFan[i]
            shape.fill(colors.backSheet)
                .shadow(color: .black.opacity(0.22), radius: 17, y: 14)
                .overlay { shape.strokeBorder(colors.ring, lineWidth: 1) }
                .frame(width: paper.width, height: paper.height)
                .transformEffect(CGAffineTransform.move(-paper.width / 2, -paper.height / 2)
                    .then(.turn(degrees: fan.angle * m.sheets))
                    .then(.move(fan.x * m.sheets, paper.centerY + fan.y * m.sheets)))
                .opacity(m.sheets)
                .zIndex(8)
        }
    }

    /// 两张叠纸最终错开的位移和角度
    private static let sheetFan: [(x: CGFloat, y: CGFloat, angle: CGFloat)] = [(-16, 10, -3.5), (18, 16, 3)]

    // MARK: 文字和名章

    /// 信纸上的字：信头、细线、标题、落款，按最终的版式排好就不再动，只各自从遮罩下升起；名章最后砸上去。
    /// 这一层始终是展开后的大小，跟着信纸的中心走，字不缩放。
    private func text(_ m: LetterAlertMotion, _ paper: LetterAlertMotion.PaperFrame) -> some View {
        let height = content.cardHeight
        return VStack(alignment: .leading, spacing: 0) {
            header.modifier(Reveal(reveal: m.header, height: Metrics.headerHeight))
            Rectangle().fill(colors.rule)
                .frame(width: Metrics.innerWidth * m.header.progress, height: Metrics.ruleHeight)
                .padding(.top, Metrics.ruleGap)
            title.modifier(Reveal(reveal: m.title, height: Metrics.titleLineHeight * CGFloat(content.titleLines.count)))
                .padding(.top, Metrics.titleGap)
            if content.hasSignature {
                signature.modifier(Reveal(reveal: m.signature, height: Metrics.signatureHeight))
                    .padding(.top, Metrics.signatureGap)
            }
        }
        .padding(EdgeInsets(top: Metrics.padTop, leading: Metrics.padSide, bottom: Metrics.padBottom, trailing: Metrics.padSide))
        .frame(width: Metrics.paperWidth, height: height, alignment: .topLeading)
        .overlay(alignment: .topLeading) {
            if let chars = content.stampChars { stamp(m, chars) }
        }
        .transformEffect(.move(-Metrics.paperWidth / 2, paper.centerY - height / 2))
    }

    /// 信头：主色圆点 + 那几个字，紧急版多一个红标签；几封一起来时右边写封数
    private var header: some View {
        HStack(spacing: 10) {
            Circle().fill(palette.accent).frame(width: 8, height: 8)
            Text(content.headline)
                .font(LetterFont.headline).tracking(2.8)
                .foregroundStyle(colors.accent)
                .lineLimit(1)
            if let tag = content.tag {
                Text(tag)
                    .font(LetterFont.tag).tracking(0.96)
                    .foregroundStyle(.white)
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(palette.deep, in: Capsule())
            }
            Spacer(minLength: 0)
            if let count = content.countLabel {
                Text(count)
                    .font(LetterFont.count)
                    .foregroundStyle(colors.ink2)
                    .lineLimit(1)
            }
        }
    }

    /// 标题：折行已经算好，一行一个 44 高的行盒
    private var title: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(content.titleLines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(LetterFont.title).tracking(0.32)
                    .foregroundStyle(colors.ink)
                    .lineLimit(1)
                    .frame(height: Metrics.titleLineHeight)
            }
        }
    }

    /// 落款行：左边截止时间，右边短横 + 发件人。要盖章时发件人右边留出名章的位置
    private var signature: some View {
        HStack(spacing: 16) {
            if let due = content.dueLabel {
                HStack(spacing: 7) {
                    ClockShape()
                        .stroke(colors.accent, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                        .frame(width: 14, height: 14)
                    Text(due).font(LetterFont.due).foregroundStyle(colors.accent)
                }
                .fixedSize()
            }
            Spacer(minLength: 0)
            if let sender = content.sender {
                HStack(spacing: 10) {
                    Rectangle().fill(colors.ink2).frame(width: 22, height: 1.5)
                    Text(sender)
                        .font(LetterFont.sender).tracking(1.32)
                        .foregroundStyle(colors.ink)
                        .lineLimit(1)
                }
                .padding(.trailing, content.stampChars == nil ? 0 : 60)
            }
        }
    }

    /// 名章：中心距信纸右边 66、底边 52，紧跟在名字后面。从 1.9 倍砸下来，落下那一刻外圈一道墨环散开
    private func stamp(_ m: LetterAlertMotion, _ chars: [Character]) -> some View {
        let center = CGPoint(x: Metrics.paperWidth - Metrics.padSide - 20, y: content.cardHeight - Metrics.padBottom - 18)
        let ring = Metrics.stamp + 2   // 墨环 2 宽，贴着名章的外沿
        return Layers {
            if m.stamp.ripple > 0, m.stamp.ripple < 1 {
                Circle().stroke(palette.accent.opacity(0.6), lineWidth: 2)
                    .frame(width: ring, height: ring)
                    .transformEffect(CGAffineTransform.move(-ring / 2, -ring / 2)
                        .then(.zoom(1 + 0.9 * m.stamp.ripple, 1 + 0.9 * m.stamp.ripple))
                        .then(.move(center.x, center.y)))
                    .opacity(0.6 * (1 - m.stamp.ripple))
            }
            if m.stamp.opacity > 0 {
                NameStamp(chars: chars, palette: palette, paper: colors.paper)
                    .transformEffect(CGAffineTransform.move(-Metrics.stamp / 2, -Metrics.stamp / 2)
                        .then(.zoom(m.stamp.scale, m.stamp.scale))
                        .then(.turn(degrees: m.stamp.rotation))
                        .then(.move(center.x, center.y)))
                    .opacity(m.stamp.opacity)
            }
        }
    }

    // MARK: 紧急版

    /// 羽毛：插在信纸右上，羽根距信纸右边 78、上边 14，向右斜 24°，绕羽根甩动。
    /// 信在信封里时从封口露出一大截；信纸放大后跟着移到右上角，在信纸背后斜出。
    private func feather(_ m: LetterAlertMotion, _ paper: LetterAlertMotion.PaperFrame) -> some View {
        let unit = Metrics.featherUnit
        return Feather(palette: palette, unit: unit)
            .transformEffect(CGAffineTransform.move(-14 * unit, -97 * unit)
                .then(.turn(degrees: 24 + m.swing))
                .then(.move(paper.width / 2 - 78, paper.centerY - paper.height / 2 + 14)))
    }

    /// 速度线：四条，拖在信封来的方向（右上，斜率 1:2），随急停缩短淡出。不跟着信封转。
    private func speedLines(_ m: LetterAlertMotion) -> some View {
        Layers {
            ForEach(Self.streaks.indices, id: \.self) { i in
                let streak = Self.streaks[i]
                Capsule()
                    .fill(LinearGradient(colors: [palette.hi.opacity(0.95), palette.accent.opacity(0)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: streak.length, height: 3)
                    .transformEffect(CGAffineTransform.zoom(m.speedLines.stretch, 1).then(.move(150, streak.offset - 1.5)))
            }
        }
        .opacity(m.speedLines.opacity)
        .transformEffect(CGAffineTransform(rotationAngle: -atan(0.5))
            .then(.move(m.flight.x, LetterAlertMotion.envelopeCenterY + m.flight.y)))
    }

    /// 四条速度线：离信封中心线的偏移、长度
    private static let streaks: [(offset: CGFloat, length: CGFloat)] = [(-58, 260), (-14, 220), (26, 180), (62, 140)]
}

/// 信纸的配色：深色、浅色两套，跟系统深浅色走
private struct PaperColors {
    let paper: Color
    let backSheet: Color
    let ink: Color
    let ink2: Color
    let rule: Color
    let lines: Color
    /// 信头和截止时间的字色：深纸用高光色，浅纸用深色
    let accent: Color
    /// 信纸边上一圈极淡的内描边
    let ring: Color

    init(dark: Bool, palette: LetterPalette) {
        if dark {
            paper = Color(hex: 0x26262C)
            backSheet = Color(hex: 0x1E1E23)
            ink = .white.opacity(0.94)
            ink2 = .white.opacity(0.55)
            rule = .white.opacity(0.10)
            lines = .white.opacity(0.08)
            accent = palette.hi
            ring = .white.opacity(0.10)
        } else {
            paper = Color(hex: 0xF6F3EE)
            backSheet = Color(hex: 0xE6E1D8)
            ink = Color(hex: 0x1C1C20)
            ink2 = Color(hex: 0x1C1C20, opacity: 0.55)
            rule = Color(hex: 0x1C1C20, opacity: 0.12)
            lines = Color(hex: 0x1C1C20, opacity: 0.08)
            accent = palette.deep
            ring = .black.opacity(0.04)
        }
    }
}

/// 信纸上的字体：西文和数字用系统字体，汉字指定用苹方（PingFang SC）。
/// 设计稿是按苹方排的：最粗只到中粗，一个字正好占一个字号宽。系统字体默认回退的是另一套界面用的苹方，
/// 笔画更粗、字更窄，照它排出来标题的宽度、名字和名章的间距都和设计稿对不上，所以这里把回退字体指明。
private enum LetterFont {
    static let headline = make(14, .bold)
    static let tag = make(12, .bold)
    static let count = make(13, .medium, han: "PingFangSC-Medium")
    static let title = make(32, .bold)
    static let due = make(14, .semibold)
    static let sender = make(22, .semibold)
    static let stampLarge = make(20, .bold)
    static let stampSmall = make(15, .bold)

    private static func make(_ size: CGFloat, _ weight: NSFont.Weight, han: String = "PingFangSC-Semibold") -> Font {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        let descriptor = base.fontDescriptor.addingAttributes([.cascadeList: [NSFontDescriptor(fontAttributes: [.name: han])]])
        return Font(NSFont(descriptor: descriptor, size: size) ?? base)
    }
}

/// 一摞绝对定位的图层：每层的左上角都对在这一摞的原点上，各自再用仿射变换摆到位。
private struct Layers<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ZStack(alignment: .topLeading) { content }
            .frame(width: 0, height: 0, alignment: .topLeading)
    }
}

/// 文字揭开：一块字从自己的遮罩下方升上来。遮罩就是这块字自己的框，字号不变。
private struct Reveal: ViewModifier {
    let reveal: LetterAlertMotion.Reveal
    let height: CGFloat

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: height)
            .offset(y: (1 - reveal.progress) * height)
            .opacity(reveal.opacity)
            .clipped()
    }
}

/// 朱砂名章：圆角方章，离边 4 处一圈纸色细线，姓名竖排（2 个字 20 号，3 个字 15 号）
private struct NameStamp: View {
    let chars: [Character]
    let palette: LetterPalette
    /// 纸色：字和细线用
    let paper: Color

    var body: some View {
        let small = chars.count > 2
        let fontSize: CGFloat = small ? 15 : 20
        ZStack {
            RoundedRectangle(cornerRadius: 9).fill(palette.accent.opacity(0.92))
            RoundedRectangle(cornerRadius: 9).strokeBorder(palette.accent, lineWidth: 4)
            RoundedRectangle(cornerRadius: 4.25).stroke(paper.opacity(0.85), lineWidth: 1.5).padding(4.75)
            VStack(spacing: 1) {
                ForEach(Array(chars.enumerated()), id: \.offset) { _, char in
                    Text(String(char))
                        .font(small ? LetterFont.stampSmall : LetterFont.stampLarge)
                        .frame(height: fontSize + 2)
                }
            }
            .foregroundStyle(paper)
        }
        .frame(width: Metrics.stamp, height: Metrics.stamp)
        .compositingGroup()
    }
}

private extension CGAffineTransform {
    static func move(_ x: CGFloat, _ y: CGFloat) -> CGAffineTransform { CGAffineTransform(translationX: x, y: y) }
    static func zoom(_ x: CGFloat, _ y: CGFloat) -> CGAffineTransform { CGAffineTransform(scaleX: x, y: y) }
    /// 顺时针转（屏幕坐标 y 向下）
    static func turn(degrees: CGFloat) -> CGAffineTransform { CGAffineTransform(rotationAngle: degrees * .pi / 180) }
    /// 先做自己，再做 next
    func then(_ next: CGAffineTransform) -> CGAffineTransform { concatenating(next) }
}
