import XCTest
import CCHudCore

/// 信封动画的纯逻辑：名章取字、标题折行、屏幕缩放、缓动曲线。
final class LetterAlertSpecTests: XCTestCase {
    func testStampChars() {
        XCTAssertEqual(LetterAlertSpec.stampChars("张三"), ["张", "三"])
        XCTAssertEqual(LetterAlertSpec.stampChars("李小明")?.count, 3)
        XCTAssertNil(LetterAlertSpec.stampChars("研发部 · 张三"))
        XCTAssertNil(LetterAlertSpec.stampChars("some-agent"))
        XCTAssertNil(LetterAlertSpec.stampChars("欧阳文忠"))
    }
    func testTitleLines() {
        XCTAssertEqual(LetterAlertSpec.titleLines("例会改到周四"), ["例会改到周四"])
        let two = LetterAlertSpec.titleLines(String(repeating: "字", count: 24))
        XCTAssertEqual(two.map(\.count), [12, 12])
        let long = LetterAlertSpec.titleLines(String(repeating: "字", count: 45))
        XCTAssertEqual(long.count, 2); XCTAssertTrue(long[1].hasSuffix("…")); XCTAssertTrue(long.allSatisfy { $0.count <= 19 })
    }
    func testScreenScale() {
        XCTAssertEqual(LetterAlertSpec.screenScale(height: 900), 1)
        XCTAssertEqual(LetterAlertSpec.screenScale(height: 1188), 1.1, accuracy: 1e-9)
        XCTAssertEqual(LetterAlertSpec.screenScale(height: 1440), 1.2)
    }
    /// 信纸停下来时上沿离屏幕上边多远：一般让信纸中心在屏高 35% 处，但不少于 s × 207（给紧急版的羽毛留地方）。
    /// 信纸高：一行标题带落款 235，两行标题带落款 279。
    func testPaperTop() {
        // 1080 和更高的屏：35% 算出来的就够低，和它一样
        XCTAssertEqual(LetterAlertSpec.paperTop(screenHeight: 1080, cardHeight: 235), 261, "378 − 117.5 = 260.5")
        XCTAssertEqual(LetterAlertSpec.paperTop(screenHeight: 1080, cardHeight: 279), 239, "378 − 139.5 = 238.5")
        XCTAssertEqual(LetterAlertSpec.paperTop(screenHeight: 1440, cardHeight: 235), 363, "504 − 1.2 × 117.5 = 363")
        XCTAssertEqual(LetterAlertSpec.paperTop(screenHeight: 1440, cardHeight: 279), 337, "504 − 1.2 × 139.5 = 336.6")
        // 两行标题：35% 算出来离上边只有 176、195、199，不到 207，取下限
        XCTAssertEqual(LetterAlertSpec.paperTop(screenHeight: 900, cardHeight: 279), 207, "315 − 139.5 = 175.5")
        XCTAssertEqual(LetterAlertSpec.paperTop(screenHeight: 956, cardHeight: 279), 207, "334.6 − 139.5 = 195.1")
        XCTAssertEqual(LetterAlertSpec.paperTop(screenHeight: 967, cardHeight: 279), 207, "338.45 − 139.5 = 198.95")
        // 一行标题：900 高时 35% 算出来是 198，取下限；956 高时是 217，已经够低，不动
        XCTAssertEqual(LetterAlertSpec.paperTop(screenHeight: 900, cardHeight: 235), 207, "315 − 117.5 = 197.5")
        XCTAssertEqual(LetterAlertSpec.paperTop(screenHeight: 956, cardHeight: 235), 217, "334.6 − 117.5 = 217.1")
    }
    func testEaseEndpointsAndOvershoot() {
        for f in [LetterEase.out, LetterEase.inOut, LetterEase.easeIn, LetterEase.settle, LetterEase.dash] {
            XCTAssertEqual(f(0), 0, accuracy: 1e-6); XCTAssertEqual(f(1), 1, accuracy: 1e-6)
        }
        XCTAssertGreaterThan(stride(from: 0.0, through: 1.0, by: 0.01).map(LetterEase.settle).max()!, 1)
    }
}

/// 信纸上两行由数据拼出来的字：截止时间、多封时的说明。
final class LetterAlertLabelTests: XCTestCase {
    func testDueLabel() {
        XCTAssertEqual(LetterAlertSpec.dueLabel("2026-12-11"), "截止 12月11日")
        XCTAssertEqual(LetterAlertSpec.dueLabel("2027-01-05"), "截止 1月5日", "月、日不带前导 0")
        XCTAssertEqual(LetterAlertSpec.dueLabel("周五前"), "截止 周五前", "不是 YYYY-MM-DD 的写法显示原文")
        XCTAssertEqual(LetterAlertSpec.dueLabel("2026-1-5"), "截止 2026-1-5")
        XCTAssertEqual(LetterAlertSpec.dueLabel("2026-13-40"), "截止 2026-13-40", "形状对但不是日期，也显示原文")
        XCTAssertEqual(LetterAlertSpec.dueLabel(" 2026-12-11\n"), "截止 12月11日")
        XCTAssertNil(LetterAlertSpec.dueLabel(nil))
        XCTAssertNil(LetterAlertSpec.dueLabel("  "))
    }
    func testCountLabel() {
        XCTAssertNil(LetterAlertSpec.countLabel(senders: ["张三"]), "只有一封：不写封数")
        XCTAssertEqual(LetterAlertSpec.countLabel(senders: ["张三", "李四"]), "共 2 封 · 另有 李四")
        XCTAssertEqual(LetterAlertSpec.countLabel(senders: ["张三", "李四", "王五"]), "共 3 封 · 另有 李四、王五")
        XCTAssertEqual(LetterAlertSpec.countLabel(senders: ["张三", "李四", "王五", "赵六"]), "共 4 封 · 另有 李四、王五 等")
        XCTAssertEqual(LetterAlertSpec.countLabel(senders: ["张三", nil, " "]), "共 3 封", "第 2、3 封都没写发件人：只写封数")
        XCTAssertEqual(LetterAlertSpec.countLabel(senders: [nil, nil, "王五", "赵六"]), "共 4 封 · 另有 王五 等")
    }
}

/// 信封动画的关键帧：时刻（毫秒）→ 各部件的位置、角度、透明度。期望值取自设计稿的时间表和两套关键帧。
final class LetterAlertMotionTests: XCTestCase {
    private func plain(_ t: Double) -> LetterAlertMotion { LetterAlertMotion(t: t, urgent: false) }
    private func urgent(_ t: Double) -> LetterAlertMotion { LetterAlertMotion(t: t, urgent: true) }
    private let eps = 1e-6

    /// 普通信封：0 时在右上方（x +240、y −150、转 12°、缩到 0.9、全透明、模糊 6），600 归位
    func testPlainFlight() {
        let start = plain(0).flight
        XCTAssertEqual(start.x, 240, accuracy: eps); XCTAssertEqual(start.y, -150, accuracy: eps)
        XCTAssertEqual(start.rotation, 12, accuracy: eps); XCTAssertEqual(start.scale, 0.9, accuracy: eps)
        XCTAssertEqual(start.opacity, 0, accuracy: eps); XCTAssertEqual(start.blur, 6, accuracy: eps)
        let landed = plain(600).flight
        XCTAssertEqual(landed.x, 0, accuracy: eps); XCTAssertEqual(landed.y, 0, accuracy: eps)
        XCTAssertEqual(landed.rotation, 0, accuracy: eps); XCTAssertEqual(landed.scale, 1, accuracy: eps)
        XCTAssertEqual(landed.opacity, 1, accuracy: eps); XCTAssertEqual(landed.blur, 0, accuracy: eps)
        XCTAssertEqual(plain(300).speedLines.opacity, 0, "普通信封没有速度线")
    }

    /// 紧急版：从更远处冲进来，360 急停冲过头（x −14、y +7），460 回弹到 x +5，600 归位；速度线只在 20–440 之间
    func testUrgentFlight() {
        let start = urgent(0).flight
        XCTAssertEqual(start.x, 560, accuracy: eps); XCTAssertEqual(start.y, -280, accuracy: eps)
        XCTAssertEqual(start.rotation, 16, accuracy: eps); XCTAssertEqual(start.blur, 12, accuracy: eps)
        XCTAssertEqual(start.opacity, 0, accuracy: eps)
        XCTAssertEqual(urgent(360).flight.x, -14, accuracy: eps); XCTAssertEqual(urgent(360).flight.y, 7, accuracy: eps)
        XCTAssertEqual(urgent(360).flight.blur, 0, accuracy: eps)
        XCTAssertEqual(urgent(460).flight.x, 5, accuracy: eps)
        XCTAssertEqual(urgent(600).flight.x, 0, accuracy: eps); XCTAssertEqual(urgent(600).flight.y, 0, accuracy: eps)
        XCTAssertEqual(urgent(20).speedLines.opacity, 0, accuracy: eps)
        XCTAssertGreaterThan(urgent(200).speedLines.opacity, 0.4)
        XCTAssertEqual(urgent(440).speedLines.opacity, 0, accuracy: eps)
    }

    /// 600→680 火漆印放大到 1.15；680→920 裂开淡出；680→960 封盖翻开
    func testUnsealing() {
        XCTAssertEqual(plain(600).sealPulse, 1, accuracy: eps); XCTAssertEqual(plain(680).sealPulse, 1.15, accuracy: eps)
        XCTAssertFalse(plain(679).cracked); XCTAssertTrue(plain(680).cracked)
        XCTAssertEqual(plain(680).crack, 0, accuracy: eps); XCTAssertEqual(plain(920).crack, 1, accuracy: eps)
        XCTAssertEqual(plain(680).crackOpacity, 1, accuracy: eps); XCTAssertEqual(plain(920).crackOpacity, 0, accuracy: eps)
        XCTAssertEqual(plain(680).flapAngle, 0, accuracy: eps); XCTAssertEqual(plain(960).flapAngle, 180, accuracy: eps)
    }

    /// 800→1100 信纸（296×180）从信封里抽出；1020→1400 放大到 720 宽、内容高、圆角 14、中心回到原点，中途轻回弹
    func testPaperRisesThenGrows() {
        let folded = plain(800).paperFrame(cardHeight: 279)
        XCTAssertEqual(folded.width, 296, accuracy: eps); XCTAssertEqual(folded.height, 180, accuracy: eps)
        XCTAssertEqual(folded.cornerRadius, 6, accuracy: eps)
        XCTAssertEqual(folded.centerY, 188, accuracy: eps, "还在信封里：信封中心在 y 190，信纸上沿比信封上沿低 12")
        XCTAssertFalse(plain(800).paperShowing); XCTAssertTrue(plain(801).paperShowing)
        XCTAssertLessThan(plain(1019).paperFrame(cardHeight: 279).centerY, 0, "放大前已经整张抽到信封上方")
        XCTAssertEqual(plain(1019).paperFrame(cardHeight: 279).width, 296, accuracy: eps)
        XCTAssertFalse(plain(1019).unfolding); XCTAssertTrue(plain(1020).unfolding)
        let open = plain(1400).paperFrame(cardHeight: 279)
        XCTAssertEqual(open.width, 720, accuracy: eps); XCTAssertEqual(open.height, 279, accuracy: eps)
        XCTAssertEqual(open.cornerRadius, 14, accuracy: eps); XCTAssertEqual(open.centerY, 0, accuracy: eps)
        let widest = stride(from: 1020.0, through: 1400.0, by: 5).map { plain($0).paperFrame(cardHeight: 279).width }.max()!
        XCTAssertGreaterThan(widest, 720, "settle：放大途中略超过再落回")
        XCTAssertLessThan(widest, 740)
    }

    /// 1050→1400 信封落下退场；多封时 1320→1580 后面的信错开
    func testEnvelopeLeavesAndSheetsFan() {
        XCTAssertEqual(plain(1050).envelopeOut, 0, accuracy: eps); XCTAssertEqual(plain(1400).envelopeOut, 1, accuracy: eps)
        XCTAssertEqual(plain(1320).sheets, 0, accuracy: eps); XCTAssertEqual(plain(1580).sheets, 1, accuracy: eps)
    }

    /// 文字三块依次揭开：信头 1300、标题 1380、落款 1460，每块 420
    func testTextRevealsInOrder() {
        XCTAssertEqual(plain(1300).header.progress, 0, accuracy: eps); XCTAssertEqual(plain(1720).header.progress, 1, accuracy: eps)
        XCTAssertEqual(plain(1380).title.progress, 0, accuracy: eps); XCTAssertEqual(plain(1800).title.progress, 1, accuracy: eps)
        XCTAssertEqual(plain(1460).signature.progress, 0, accuracy: eps); XCTAssertEqual(plain(1880).signature.progress, 1, accuracy: eps)
        XCTAssertGreaterThan(plain(1500).header.progress, plain(1500).title.progress)
        XCTAssertGreaterThan(plain(1500).title.progress, plain(1500).signature.progress)
        XCTAssertEqual(plain(1300).header.opacity, 0, accuracy: eps); XCTAssertEqual(plain(1500).header.opacity, 1, accuracy: eps)
    }

    /// 盖章：1520 出现（1.9 倍、−20°），120 毫秒砸到 0.94 倍、−8°，再回到 1；砸下那一刻信纸下沉 3 再弹回，墨环 360 毫秒散开
    func testStampSlam() {
        XCTAssertEqual(plain(1520).stamp.opacity, 0, accuracy: eps)
        XCTAssertEqual(plain(1520).stamp.scale, 1.9, accuracy: eps); XCTAssertEqual(plain(1520).stamp.rotation, -20, accuracy: eps)
        XCTAssertEqual(plain(1640).stamp.scale, 0.94, accuracy: eps); XCTAssertEqual(plain(1640).stamp.rotation, -8, accuracy: eps)
        XCTAssertEqual(plain(1640).stamp.opacity, 1, accuracy: eps)
        XCTAssertEqual(plain(1760).stamp.scale, 1, accuracy: eps)
        XCTAssertEqual(plain(1640).jolt, 0, accuracy: eps); XCTAssertEqual(plain(1690).jolt, 3, accuracy: eps)
        XCTAssertEqual(plain(1880).jolt, 0, accuracy: eps)
        XCTAssertEqual(plain(1640).stamp.ripple, 0, accuracy: eps); XCTAssertEqual(plain(2000).stamp.ripple, 1, accuracy: eps)
        XCTAssertEqual(plain(1690).paperFrame(cardHeight: 279).centerY, 3, accuracy: eps, "信纸跟着下沉")
    }

    /// 3400→4000 淡出、上移 12、缩到 0.98；模糊从 3700 才开始，到 4
    func testExit() {
        let before = plain(3400).exit
        XCTAssertEqual(before.opacity, 1, accuracy: eps); XCTAssertEqual(before.y, 0, accuracy: eps)
        XCTAssertEqual(before.scale, 1, accuracy: eps); XCTAssertEqual(before.blur, 0, accuracy: eps)
        XCTAssertEqual(plain(3700).exit.blur, 0, accuracy: eps)
        XCTAssertLessThan(plain(3700).exit.opacity, 1); XCTAssertGreaterThan(plain(3700).exit.opacity, 0.5, "3.7 秒前还没有明显变淡")
        let gone = plain(4000).exit
        XCTAssertEqual(gone.opacity, 0, accuracy: eps); XCTAssertEqual(gone.y, -12, accuracy: eps)
        XCTAssertEqual(gone.scale, 0.98, accuracy: eps); XCTAssertEqual(gone.blur, 4, accuracy: eps)
    }

    /// 紧急版的拆封动作整体提前约 60 毫秒：抽信 760、放大 980→1340、文字 1240、盖章 1460
    func testUrgentUnsealsSixtyMsEarlier() {
        XCTAssertFalse(urgent(760).paperShowing); XCTAssertTrue(urgent(761).paperShowing)
        XCTAssertFalse(urgent(979).unfolding); XCTAssertTrue(urgent(980).unfolding)
        XCTAssertEqual(urgent(1340).paperFrame(cardHeight: 279).width, 720, accuracy: eps)
        XCTAssertNotEqual(plain(1340).grow, 1, accuracy: 1e-3, "普通版这时还在回弹途中")
        XCTAssertEqual(urgent(1240).header.progress, 0, accuracy: eps); XCTAssertEqual(urgent(1660).header.progress, 1, accuracy: eps)
        XCTAssertEqual(urgent(1460).stamp.opacity, 0, accuracy: eps); XCTAssertEqual(urgent(1580).stamp.scale, 0.94, accuracy: eps)
    }

    /// 紧急版停留中 2400→2740 整封左右抖：−7、+7、−5、+4、−2、0；羽毛急停后甩几下，860 归位。普通信封都没有
    func testUrgentShakeAndFeatherSwing() {
        let shake: [(Double, Double)] = [(2400, 0), (2450, -7), (2500, 7), (2550, -5), (2600, 4), (2660, -2), (2740, 0)]
        for (t, x) in shake { XCTAssertEqual(urgent(t).shake, x, accuracy: eps, "t=\(t)") }
        let swing: [(Double, Double)] = [(300, 10), (430, -20), (530, 11), (630, -6), (730, 3), (860, 0), (1120, 9), (2500, -12), (2800, 0)]
        for (t, a) in swing { XCTAssertEqual(urgent(t).swing, a, accuracy: eps, "t=\(t)") }
        for t in stride(from: 0.0, through: 4000.0, by: 50) {
            XCTAssertEqual(plain(t).shake, 0); XCTAssertEqual(plain(t).swing, 0)
        }
    }
}
