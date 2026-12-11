import Foundation

/// 信封动画用的五条缓动曲线（三次贝塞尔，控制点照设计稿）。输入、输出都是 0…1 的进度；
/// settle 中途会略超过 1（轻回弹）。
public enum LetterEase {
    public static func out(_ x: Double) -> Double { outCurve.value(at: x) }
    public static func inOut(_ x: Double) -> Double { inOutCurve.value(at: x) }
    public static func easeIn(_ x: Double) -> Double { easeInCurve.value(at: x) }
    public static func settle(_ x: Double) -> Double { settleCurve.value(at: x) }
    public static func dash(_ x: Double) -> Double { dashCurve.value(at: x) }

    private static let outCurve = CubicBezier(0.33, 1, 0.68, 1)
    private static let inOutCurve = CubicBezier(0.65, 0, 0.35, 1)
    private static let easeInCurve = CubicBezier(0.32, 0, 0.67, 0)
    private static let settleCurve = CubicBezier(0.34, 1.3, 0.64, 1)
    private static let dashCurve = CubicBezier(0.16, 1, 0.3, 1)
}

/// 起点 (0,0)、终点 (1,1) 的三次贝塞尔缓动，同 CSS 的 cubic-bezier(x1, y1, x2, y2)。
private struct CubicBezier: Sendable {
    private let ax, bx, cx, ay, by, cy: Double

    init(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) {
        cx = 3 * x1; bx = 3 * (x2 - x1) - cx; ax = 1 - cx - bx
        cy = 3 * y1; by = 3 * (y2 - y1) - cy; ay = 1 - cy - by
    }

    /// 进度 x 对应的输出。x 的两个控制点都在 0…1 之间，x(s) 单调，二分就能解出参数 s。
    func value(at x: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        var lo = 0.0, hi = 1.0, s = x
        for _ in 0..<40 {
            let v = ((ax * s + bx) * s + cx) * s
            if abs(v - x) < 1e-9 { break }
            if v < x { lo = s } else { hi = s }
            s = (lo + hi) / 2
        }
        return ((ay * s + by) * s + cy) * s
    }
}

/// 信封动画里不涉及画图的规则：名章取字、标题折行、屏幕缩放。
public enum LetterAlertSpec {
    /// 名章上的字：发件人去掉首尾空白后正好是 2 到 3 个汉字就盖章，返回这几个字；
    /// 「部门 · 姓名」、英文代号、四个字以上的都不盖，返回 nil。
    public static func stampChars(_ sender: String) -> [Character]? {
        let chars = Array(sender.trimmingCharacters(in: .whitespacesAndNewlines))
        guard (2...3).contains(chars.count), chars.allSatisfy(isHan) else { return nil }
        return chars
    }

    /// 汉字 = CJK 统一表意文字（后面可以带异体字选择符）
    private static func isHan(_ c: Character) -> Bool {
        guard let first = c.unicodeScalars.first, first.properties.isUnifiedIdeograph else { return false }
        return c.unicodeScalars.dropFirst().allSatisfy { $0.properties.isVariationSelector }
    }

    /// 标题最多两行，每行最多 perLine 个字。
    /// - 不超过 perLine 个字：一行。
    /// - 超过：两行，尽量一样长，第一行取 ceil(n / 2) 个字。
    /// - 两行还放不下：第一行放满，第二行截到 perLine - 1 个字，末尾加「…」。
    public static func titleLines(_ title: String, perLine: Int = 19) -> [String] {
        let chars = Array(title)
        guard chars.count > perLine else { return [title] }
        guard chars.count > perLine * 2 else {
            let head = (chars.count + 1) / 2
            return [String(chars[..<head]), String(chars[head...])]
        }
        return [String(chars[..<perLine]), String(chars[perLine..<(perLine * 2 - 1)]) + "…"]
    }

    /// 整段动画的缩放：按屏高算，1080 高及以下不放大，再大的屏最多放大到 1.2 倍。
    public static func screenScale(height: Double) -> Double {
        min(max(height / 1080, 1), 1.2)
    }

    /// 信纸停下来时上沿离屏幕上边多远（pt）。cardHeight 是信纸展开后的高度（没乘缩放）。
    /// 画面摆信纸、悬停判定算信纸在哪，都用这一个结果，两边才对得上。取整：信纸停下来时边线和字不发虚。
    /// - 一般让信纸的中心落在屏高 35% 处。设计稿是 40%；真机上看，开头的信封落在下半屏、显得偏下，所以整体上移了 5%。
    /// - 但上沿离屏幕上边不少于 s × 207（s 是 screenScale）。紧急版停留中羽毛往回甩到最高时，羽尖比信纸上沿
    ///   高约 198.6（再乘 s），207 是它再留约 8 的余量。1080 以下的屏、标题又是两行时，按 35% 放羽尖会顶出屏幕上沿，
    ///   这时把信纸往下放。普通版没有羽毛，也按同一个规则放：两种版本的信纸停在同一个位置。
    public static func paperTop(screenHeight: Double, cardHeight: Double) -> Double {
        let s = screenScale(height: screenHeight)
        return max(screenHeight * 0.35 - s * cardHeight / 2, s * 207).rounded()
    }

    /// 落款行左边的截止时间。YYYY-MM-DD 写成「截止 M月D日」，别的写法原样跟在「截止 」后面；没有就不显示。
    public static func dueLabel(_ due: String?) -> String? {
        guard let due = due?.trimmingCharacters(in: .whitespacesAndNewlines), !due.isEmpty else { return nil }
        if let m = due.wholeMatch(of: /[0-9]{4}-([0-9]{2})-([0-9]{2})/),
           let month = Int(m.1), let day = Int(m.2), (1...12).contains(month), (1...31).contains(day) {
            return "截止 \(month)月\(day)日"
        }
        return "截止 \(due)"
    }

    /// 几封一起来时信头右边的说明：「共 N 封 · 另有 X、Y 等」。X、Y 是第 2、3 封的发件人，
    /// 超过 3 封才加「等」；这两封都没写发件人就只写封数。只有一封时不显示。
    public static func countLabel(senders: [String?]) -> String? {
        guard senders.count > 1 else { return nil }
        let names = senders[1..<min(senders.count, 3)]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !names.isEmpty else { return "共 \(senders.count) 封" }
        return "共 \(senders.count) 封 · 另有 \(names.joined(separator: "、"))\(senders.count > 3 ? " 等" : "")"
    }
}
