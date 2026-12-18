#if canImport(AppKit)
import AppKit
#endif
import Foundation
import CoreGraphics
import ImageIO

/// 12-18 玻璃模式配色跟著桌布走（Mac 和 iPhone App 共用這一份，iPhone 由 ios/project.yml 直接編進去）：讀桌布縮成小圖，算出
/// - dark：桌布整體偏暗 ⇒ 深色玻璃＋淺色字；偏亮才用淺色玻璃
/// - tint：玻璃底色（桌布暗部的平均色，壓到很暗／很亮，保留色相 ⇒ 星夜就是深藍）
/// - accent：強調色（桌布裡又亮又飽和、跟底色色相差最多的那一群 ⇒ 星夜就是金黃），取代原本的紅／綠
public struct GlassPalette: Equatable, Sendable {
    public var dark: Bool
    public var tint: RGB
    public var accent: RGB
    public struct RGB: Equatable, Sendable {
        public var r: Double, g: Double, b: Double
        public init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
        public var hex: String { String(format: "#%02x%02x%02x", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())) }
        #if canImport(AppKit)
        public var ns: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
        public func ns(_ a: Double) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
        #endif
        var lum: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
        /// 色相（0–1）、飽和度、亮度（HSV）
        var hsv: (h: Double, s: Double, v: Double) {
            let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
            var h = 0.0
            if d > 0 {
                if mx == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) }
                else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
                h /= 6; if h < 0 { h += 1 }
            }
            return (h, mx == 0 ? 0 : d / mx, mx)
        }
        /// 保留色相，把亮度拉到 target（0–1）
        func withLum(_ target: Double) -> RGB {
            let l = max(lum, 0.001), k = target / l
            var c = RGB(min(1, r * k), min(1, g * k), min(1, b * k))
            if c.lum < target - 0.02 { let t = (target - c.lum) / max(0.001, 1 - c.lum); c = RGB(c.r + (1 - c.r) * t, c.g + (1 - c.g) * t, c.b + (1 - c.b) * t) }
            return c
        }
    }

    /// 沒有桌布／讀不到：中性深色（跟原本的黑底差不多）＋暖白強調
    public static let fallback = GlassPalette(dark: true, tint: RGB(0.06, 0.06, 0.07), accent: RGB(0.95, 0.85, 0.62))

    /// 純函式（好測）：像素是 sRGB 0–1
    public static func analyze(_ px: [RGB]) -> GlassPalette {
        guard !px.isEmpty else { return fallback }
        let avgLum = px.map(\.lum).reduce(0, +) / Double(px.count)
        let dark = avgLum < 0.5
        // 底色：暗的那一半（深色桌布）／亮的那一半（淺色桌布）的平均
        let sorted = px.sorted { $0.lum < $1.lum }
        let half = dark ? sorted.prefix(max(1, sorted.count / 2)) : sorted.suffix(max(1, sorted.count / 2))
        let n = Double(half.count)
        let mean = RGB(half.map(\.r).reduce(0, +) / n, half.map(\.g).reduce(0, +) / n, half.map(\.b).reduce(0, +) / n)
        let tint = mean.withLum(dark ? 0.06 : 0.90)
        // 強調色：色相分 12 格，只算夠亮夠飽和的像素；權重＝飽和×亮度×跟底色色相的距離（星夜：藍很多但跟底色同色相，金黃勝出）
        let th = mean.hsv.h
        var weight = [Double](repeating: 0, count: 12), sum = [RGB](repeating: RGB(0, 0, 0), count: 12)
        for p in px {
            let (h, s, v) = p.hsv
            guard s > 0.30, v > 0.45 else { continue }
            var dh = abs(h - th); dh = min(dh, 1 - dh) * 2          // 0（同色相）～1（對面）
            let w = s * v * (0.15 + 0.85 * dh)
            let i = min(11, Int(h * 12))
            weight[i] += w; sum[i] = RGB(sum[i].r + p.r * w, sum[i].g + p.g * w, sum[i].b + p.b * w)
        }
        // 先在「跟底色差 60° 以上」的色相格裡挑（星夜的藍面積大，只靠權重會挑到淺藍，跟底色同一色就不像強調色）；沒有夠份量的才全部一起挑
        let enough = Double(px.count) * 0.002
        func hueGap(_ i: Int) -> Double { let c = (Double(i) + 0.5) / 12; var d = abs(c - th); d = min(d, 1 - d); return d }
        let far = weight.indices.filter { hueGap($0) >= 1.0 / 6 && weight[$0] > enough }
        let pick = (far.isEmpty ? Array(weight.indices) : far).max(by: { weight[$0] < weight[$1] })
        guard let best = pick, weight[best] > enough else {
            return GlassPalette(dark: dark, tint: tint, accent: fallback.accent)
        }
        let w = weight[best]
        var acc = RGB(sum[best].r / w, sum[best].g / w, sum[best].b / w)
        acc = acc.withLum(dark ? max(0.70, acc.lum) : min(0.38, acc.lum))      // 深色玻璃上要夠亮、淺色玻璃上要夠深
        return GlassPalette(dark: dark, tint: tint, accent: acc)
    }

    /// 讀一張圖（縮到 64×36 再算，夠準又快）
    public static func analyze(image: CGImage) -> GlassPalette {
        let w = 64, h = 36
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return fallback }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var px: [RGB] = []; px.reserveCapacity(w * h)
        for i in stride(from: 0, to: buf.count, by: 4) { px.append(RGB(Double(buf[i]) / 255, Double(buf[i + 1]) / 255, Double(buf[i + 2]) / 255)) }
        return analyze(px)
    }

    public static func analyze(url: URL) -> GlassPalette {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 256] as CFDictionary)
        else { return fallback }
        return analyze(image: img)
    }
}
