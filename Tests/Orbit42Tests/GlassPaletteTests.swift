import XCTest
import Orbit42App

/// 12-18 玻璃模式配色跟著桌布走（GlassPalette.analyze）
final class GlassPaletteTests: XCTestCase {
    typealias C = GlassPalette.RGB

    /// 星夜那種：大片深藍＋不少亮藍＋少量金黃 ⇒ 深色玻璃、底色偏藍、強調色是金黃（不是面積大的亮藍）
    func testStarryNightPicksGoldNotBlue() {
        let px = Array(repeating: C(0.04, 0.10, 0.22), count: 600) + Array(repeating: C(0.30, 0.65, 0.90), count: 250) + Array(repeating: C(0.95, 0.80, 0.35), count: 60)
        let p = GlassPalette.analyze(px)
        XCTAssertTrue(p.dark)
        XCTAssertGreaterThan(p.tint.b, p.tint.r, "底色保留桌布的藍")
        XCTAssertLessThan(0.2126 * p.tint.r + 0.7152 * p.tint.g + 0.0722 * p.tint.b, 0.1, "底色要夠暗，淺色字才看得清楚")
        XCTAssertGreaterThan(p.accent.r, p.accent.b, "強調色是金黃")
    }

    /// 淺色桌布 ⇒ 淺色玻璃，強調色壓深（淺底上看得到）
    func testLightWallpaper() {
        let px = Array(repeating: C(0.92, 0.94, 0.97), count: 800) + Array(repeating: C(0.85, 0.25, 0.30), count: 80)
        let p = GlassPalette.analyze(px)
        XCTAssertFalse(p.dark)
        XCTAssertLessThan(0.2126 * p.accent.r + 0.7152 * p.accent.g + 0.0722 * p.accent.b, 0.45)
    }

    /// 全灰沒有顏色 ⇒ 不亂挑，用預設暖白強調
    func testGrayFallsBackToDefaultAccent() {
        let p = GlassPalette.analyze(Array(repeating: C(0.2, 0.2, 0.2), count: 500))
        XCTAssertEqual(p.accent, GlassPalette.fallback.accent)
        XCTAssertEqual(GlassPalette.analyze([]), GlassPalette.fallback)
    }
}
