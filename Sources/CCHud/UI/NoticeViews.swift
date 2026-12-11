import SwiftUI
import CCHudCore

/// 通知动画的占位样式：屏幕正中一张深色卡片，三行字。
/// 怎么画只由 t 决定：0–300 毫秒淡入，到 exitStart 之前不透明，exitStart 到 total 淡出。
/// 卡片在全局坐标里的矩形写进 model.cardRect，供悬停判定。
/// 纯色背景——会淡出的视图垫毛玻璃会泛白（既往踩坑），故用常量深色（色板同额度燃尽预警卡）。
struct NoticeCardView: View {
    let notices: [NoticePayload]
    /// 时间轴当前时刻（毫秒）
    let t: Double
    var model: NoticePlaybackModel

    /// 淡入时长（毫秒）
    static let fadeInMs: Double = 300
    /// 标题最多显示几个字，超出截断加「…」
    static let titleLimit = 24

    private let cardBase = Color(red: 0x18/255, green: 0x1A/255, blue: 0x1F/255)
    private let ink = Color(red: 0xF4/255, green: 0xF4/255, blue: 0xF6/255)
    private let inkDim = Color(red: 0x98/255, green: 0x9A/255, blue: 0xA3/255)
    private let ring = Color.white.opacity(0.07)

    var body: some View {
        card
            .opacity(Self.opacity(at: t, exitStart: model.timeline.exitStart, total: model.timeline.total))
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { model.cardRect = $0 }
            .frame(maxWidth: .infinity, maxHeight: .infinity)   // 屏幕正中
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(Self.headline(notices))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(inkDim)
            if let first = notices.first {
                Text(Self.subject(first))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                if let due = Self.dueLine(first.due) {
                    Text(due)
                        .font(.system(size: 12))
                        .foregroundStyle(inkDim)
                }
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 18)
        .frame(minWidth: 320, alignment: .leading)
        .background(cardBase)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(ring, lineWidth: 1))
        .shadow(color: .black.opacity(0.55), radius: 24, y: 18)
    }

    /// 透明度：0–300 毫秒淡入，到 exitStart 之前不透明，exitStart 到 total 淡出
    static func opacity(at t: Double, exitStart: Double, total: Double) -> Double {
        let fadeIn = min(1, t / fadeInMs)
        let fadeOut = t <= exitStart ? 1 : (total - t) / (total - exitStart)
        return max(0, min(fadeIn, fadeOut))
    }

    /// 第一行：第一条的 label，没有就用「新通知」；多于一条时后面加「 · N 条」
    static func headline(_ notices: [NoticePayload]) -> String {
        let label = notices.first?.label ?? ""
        let head = label.isEmpty ? "新通知" : label
        return notices.count > 1 ? "\(head) · \(notices.count) 条" : head
    }

    /// 第二行：发送人加标题；标题超过 24 个字截断加「…」
    static func subject(_ n: NoticePayload) -> String {
        let title = n.title.count > titleLimit ? String(n.title.prefix(titleLimit)) + "…" : n.title
        guard let from = n.from, !from.isEmpty else { return title }
        return "\(from)：\(title)"
    }

    /// 第三行：有截止时间才显示。YYYY-MM-DD 写成「截止 MM-DD」，别的写法原样跟在「截止 」后面
    static func dueLine(_ due: String?) -> String? {
        guard let due, !due.isEmpty else { return nil }
        if due.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil {
            return "截止 \(due.suffix(5))"
        }
        return "截止 \(due)"
    }
}
