import WebKit
import Orbit42App
import AppKit
import Orbit42Core

/// A satellite's terminal as a small window inside Orbit42: title bar you can drag, macOS-style
/// traffic lights in Okle42 colors (red = end, gray = tuck away, white = fill the screen),
/// resize from the bottom-right corner, rounded corners and a shadow. Frame is remembered.
@MainActor
final class TermWindowView: NSView {
    let content: NSView
    let titleLabel = NSTextField(labelWithString: "")
    var onClose: () -> Void = {}
    private static var seqN = 0
    let seq: Int = { TermWindowView.seqN += 1; return TermWindowView.seqN }()     // 打開的先後（斜對角排的順序）
    var onResized: (NSSize) -> Void = { _ in }     // 11-23：拉右下角改大小 ⇒ 其他衛星跟著變一樣大
    var onMinimize: () -> Void = {}
    /// 11-25：自己拖過／改過大小：自動重排不動它，按「自動排版」才歸位
    var userMoved = false
    var zoomed: Bool { zoomedFrom != nil }
    /// 浮層不在、球體自己畫答案卡時：被蓋到的衛星讓位（淡掉、點擊穿過去）
    var yieldingToAsk = false
    /// T1201224543（Keng「點左右切換會變成別的衛星終端機放大了，又或者是全部收起」）：浮起時外框（含標題列上緣、三顆燈）畫在 frame 外面一圈，
    /// AppKit 只把 frame 裡的點擊送進來 ⇒ 那圈的點擊穿到底下：別顆的標題列（雙擊＝放大）、球體空白（點空白＝全部收起）。
    /// 現在看得到的外框都算自己的：先照常找，找不到而且在外框裡 ⇒ 交給畫在那裡的子視圖（標題列、燈），都沒有就自己接
    override func hitTest(_ p: NSPoint) -> NSView? {
        if yieldingToAsk { return nil }
        if let v = super.hitTest(p) { return v }
        guard !isHidden, alphaValue > 0.01, raised, visibleFrame.contains(p) else { return nil }
        let local = convert(p, from: superview)
        for s in subviews.reversed() where !s.isHidden { if let v = s.hitTest(local) { return v } }
        return self
    }
    /// 畫面上看得到的範圍：浮起時比 frame 每邊多 liftOutset（滑過／點哪顆都照這個判斷）
    var visibleFrame: NSRect { let o = liftOutset; return frame.insetBy(dx: -o.width, dy: -o.height) }
    var wantShown = false                 // 目前該不該顯示（收起動畫跑到一半又被打開時用）
    private let bar = NSView()
    private let clip = NSView()
    private let glass = NSVisualEffectView()
    private let glassTint = NSView()
    private let lights: [TrafficLight]
    private var zoomedFrom: NSRect?
    static let barHeight: CGFloat = 34
    private static let key = "orbit.term.frame"

    init(content: NSView) {
        self.content = content
        lights = [TrafficLight(kind: .close), TrafficLight(kind: .minimize), TrafficLight(kind: .zoom)]
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = false
        shadow = NSShadow()
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.45
        layer?.shadowRadius = 24
        layer?.shadowOffset = CGSize(width: 0, height: -8)

        // rounded clip for the bar + terminal
        clip.wantsLayer = true
        clip.layer?.cornerRadius = 12
        clip.layer?.masksToBounds = true
        clip.layer?.borderWidth = 1
        clip.autoresizingMask = [.width, .height]
        clip.autoresizesSubviews = false       // 11-28：裡面全部由 layout() 擺（外框放大時終端機不能被跟著拉大）
        addSubview(clip)

        // 11-23 Keng「衛星終端機也要毛玻璃半透明」：最底層是 macOS 原生模糊材質，透出後面的球體；標題列和終端機底色都半透明
        glass.blendingMode = GlassMode.blurBehindWindow ? .behindWindow : .withinWindow      // 12-18 玻璃模式：主視窗透明 ⇒ 直接模糊桌布（全螢幕時模糊視窗裡畫的桌布）
        glass.material = .popover          // 11-23：hudWindow 太霧，popover 比較透
        NotificationCenter.default.addObserver(forName: GlassMode.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.glass.blendingMode = GlassMode.blurBehindWindow ? .behindWindow : .withinWindow; self?.applyColors() }
        }
        glass.state = .active
        glass.autoresizingMask = [.width, .height]
        clip.addSubview(glass)
        glassTint.wantsLayer = true; clip.addSubview(glassTint)      // 12-18 玻璃模式：毛玻璃上疊一層桌布底色（星夜＝深海軍藍）

        bar.wantsLayer = true
        bar.autoresizingMask = [.width, .minYMargin]
        clip.addSubview(bar)
        clip.addSubview(content)
        content.autoresizingMask = [.width, .height]

        for (i, l) in lights.enumerated() {
            l.frame = NSRect(x: 14 + CGFloat(i) * 20, y: 11, width: 12, height: 12)
            l.target = self; l.action = #selector(light(_:))
            bar.addSubview(l)
        }
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.autoresizingMask = [.width]
        bar.addSubview(titleLabel)

        let grip = ResizeGrip()
        grip.onDrag = { [weak self] dx, dy in self?.resizeBy(dx: dx, dy: dy) }
        grip.autoresizingMask = [.minXMargin, .maxYMargin]
        addSubview(grip)
        self.grip = grip
        buildSecretary()
        shade.wantsLayer = true; shade.layer?.cornerRadius = 12; shade.layer?.backgroundColor = NSColor(white: 0, alpha: 1).cgColor; shade.layer?.opacity = 0
        shade.autoresizingMask = [.width, .height]; addSubview(shade)
        applyColors()
    }
    required init?(coder: NSCoder) { fatalError() }
    private var grip: ResizeGrip!
    // 11-28 Keng「選到的那一個終端機視窗要浮上來，並放大一點點」→「外框放大、字不動」：
    // 外框（毛玻璃、標題列、邊框、影子）往四周多長 3%，終端機大小和位置完全不動 ⇒ 字維持原尺寸、不糊、不重排。
    // frame 也不變 ⇒ 排版、拖曳、記住的大小、滑鼠判斷都照原本範圍（多出來那圈不搶鄰居露出的那條）
    static let liftGrow: CGFloat = 0.03, liftDuration = 0.22
    private(set) var raised = false
    /// 外框每邊多長多少（寬高各 3% ⇒ 每邊 1.5%）
    var liftOutset: NSSize { raised ? NSSize(width: (bounds.width * Self.liftGrow / 2).rounded(), height: (bounds.height * Self.liftGrow / 2).rounded()) : .zero }
    /// 測試用：外框畫面上現在的寬度、整顆的透明度（動畫中途）
    var chromeNow: (width: CGFloat, opacity: Float) { (clip.layer?.presentation()?.bounds.width ?? clip.frame.width, layer?.presentation()?.opacity ?? 1) }
    func setRaised(_ on: Bool, animate: Bool) {
        guard on != raised else { return }
        raised = on
        // 11-28 Keng「閃一下」：原本浮上來時從 72% 透明淡進來 ⇒ 逐格量到正在看的那顆字先暗 20% 再亮回來（約 0.2 秒），看起來就是閃 ⇒ 拿掉，只留外框長大＋影子
        if animate {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Self.liftDuration; ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)     // 11-28：原本的曲線前 40 毫秒就走完 95%，看起來像瞬間 ⇒ 慢慢開始、慢慢停
                ctx.allowsImplicitAnimation = true
                needsLayout = true; layoutSubtreeIfNeeded()
            }
        } else { needsLayout = true }
        CATransaction.begin(); CATransaction.setDisableActions(!animate); CATransaction.setAnimationDuration(Self.liftDuration)
        layer?.shadowRadius = on ? 34 : 24; layer?.shadowOffset = CGSize(width: 0, height: on ? -14 : -8)       // 浮起來：影子拉長一點
        CATransaction.commit()
    }

    // 11-25 滑過浮起：別顆浮起時這顆稍微變暗；正在打字的那顆不變暗、多一圈強調色
    private let shade = PassView()
    private(set) var dimmed = false, typingMark = false
    func setLift(dim: Bool, typing: Bool, animate: Bool) {
        guard dim != dimmed || typing != typingMark else { return }
        dimmed = dim; typingMark = typing
        CATransaction.begin(); CATransaction.setDisableActions(!animate); CATransaction.setAnimationDuration(0.16)
        shade.layer?.opacity = !dim ? 0 : effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 0.28 : 0.12
        layer?.borderWidth = typing ? 2 : 0; layer?.borderColor = typing ? accent(alpha: 0.9) : nil
        CATransaction.commit()
    }

    // MARK: 檢視面板（11-24 Keng「用衛星終端機把 3D 視窗吃掉」）：3D／圖片直接開在這顆衛星裡
    // 視窗夠寬＝左終端機、右檢視；窄＝上檢視、下終端機。中間那條線可以拖
    private(set) var pane: NSView?
    private let splitter = SplitBar()
    var paneShare: CGFloat = 0.55                // 檢視面板佔多少
    var sideBySide: Bool { bounds.width >= 900 }
    func setPane(_ v: NSView?) {
        pane?.removeFromSuperview(); splitter.removeFromSuperview()
        pane = v
        if let v {
            clip.addSubview(v); clip.addSubview(splitter)
            splitter.onDrag = { [weak self] p in
                guard let self else { return }
                let b = NSSize(width: self.bounds.width, height: self.bounds.height - Self.barHeight)
                let s = self.sideBySide ? (b.width - p.x) / b.width : (b.height - p.y) / b.height
                self.paneShare = min(max(s, 0.25), 0.75); self.needsLayout = true
            }
        }
        needsLayout = true
    }

    // 11-23 Keng「這個終端機的字還是好糊」：拖動／調大小用的是滑鼠的小數位移，小視窗常停在 x=186.5 這種半個像素上，
    // 1x 螢幕會把整個視窗內容（終端機的字）內插拉糊。位置和大小一律對齊到整數像素
    override func setFrameOrigin(_ p: NSPoint) { super.setFrameOrigin(NSPoint(x: p.x.rounded(), y: p.y.rounded())) }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(NSSize(width: s.width.rounded(), height: s.height.rounded())) }

    /// 11-23 Keng「怎麼還有紅色」：強調色跟三顆燈一致＝深色護眼綠、淺色紅（閃框、拖檔外框都用這個）
    func accent(alpha: CGFloat = 1) -> CGColor {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return (dark ? NSColor(white: 1, alpha: alpha)      /* 11-24 深色綠白對調：呼吸光原本綠 ⇒ 白 */ : NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: alpha)).cgColor
    }

    /// 11-23 Keng：打開時邊框亮一下紅光（跟 Orbit42 光暈同一個感覺），0.9 秒淡掉
    func flash() {
        guard let clip = clip.layer, let me = layer else { return }
        if secretary {
            let w = CAKeyframeAnimation(keyPath: "lineWidth"); w.values = [5, 5, 3]; w.keyTimes = [0, 0.35, 1]; w.duration = 0.9
            stroke.add(w, forKey: "flashW"); return
        }
        let red = accent()   // 深色＝護眼綠、淺色＝紅
        let base = clip.borderColor
        let border = CAKeyframeAnimation(keyPath: "borderColor")
        border.values = [red, red, base as Any]; border.keyTimes = [0, 0.35, 1]
        let width = CAKeyframeAnimation(keyPath: "borderWidth")
        width.values = [2.5, 2.5, 1]; width.keyTimes = [0, 0.35, 1]
        for a in [border, width] { a.duration = 0.9; a.timingFunction = CAMediaTimingFunction(name: .easeOut) }
        clip.add(border, forKey: "flashBorder"); clip.add(width, forKey: "flashWidth")
        let glow = CAKeyframeAnimation(keyPath: "shadowColor")
        glow.values = [red, red, NSColor.black.cgColor]; glow.keyTimes = [0, 0.35, 1]; glow.duration = 0.9
        let gr = CAKeyframeAnimation(keyPath: "shadowRadius")
        gr.values = [14, 14, 24]; gr.keyTimes = [0, 0.35, 1]; gr.duration = 0.9
        me.add(glow, forKey: "flashGlow"); me.add(gr, forKey: "flashGlowR")
    }

    /// 11-23 Keng：衛星在工作（有輸出）時邊框紅色呼吸光，停下來熄掉
    private var breathing = false
    func setBreathing(_ on: Bool) {
        guard on != breathing, let clip = clip.layer else { return }
        breathing = on
        if secretary {                        // 秘書：只有一層框，呼吸就是框變粗，不疊白／灰邊
            if on {
                let w = CABasicAnimation(keyPath: "lineWidth"); w.fromValue = 3; w.toValue = 4.2
                w.duration = 1.4; w.autoreverses = true; w.repeatCount = .infinity; w.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                stroke.add(w, forKey: "breathW")
            } else { stroke.removeAnimation(forKey: "breathW") }
            return
        }
        if on {
            // 11-23 Keng 第四輪「陰影跟黑光打架，陰影立體感比較好」：不再動陰影（維持原本柔和的下方陰影），
            // 呼吸只在邊框：深灰邊線變深變淡、稍微變粗
            // 11-23 Keng「深色模式應該是白光」：深色＝白邊呼吸、淺色＝深灰邊呼吸（跟底色反過來才看得到）
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let border = CABasicAnimation(keyPath: "borderColor")
            border.fromValue = (dark ? NSColor(white: 1, alpha: 0.18) : NSColor(white: 0.3, alpha: 0.25)).cgColor
            border.toValue = (dark ? NSColor(white: 1, alpha: 0.85) : NSColor(white: 0.2, alpha: 0.9)).cgColor
            let width = CABasicAnimation(keyPath: "borderWidth"); width.fromValue = 1; width.toValue = 1.6
            for a in [border, width] {
                a.duration = 1.4; a.autoreverses = true; a.repeatCount = .infinity
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            }
            clip.add(border, forKey: "breathB"); clip.add(width, forKey: "breathW")
        } else {
            for k in ["breathB", "breathW"] { clip.removeAnimation(forKey: k) }
        }
    }

    // MARK: 秘書（11-24 Keng 選 B：3px 框＋光暈＋「秘書」小標；深色護眼綠 #4fc36a、淺色紅 #d7261b，跟著深淺即時換）
    static func secretaryColor(_ dark: Bool) -> NSColor {
        dark ? Palette.green : Palette.red
    }
    private let stroke = CAShapeLayer()
    private let badgeText = NSTextField(labelWithString: Nicknames.captainTitle)
    private func paintSecretary(_ dark: Bool) {
        let glassAcc = GlassMode.on ? GlassMode.palette.accent : nil
        let c = glassAcc?.ns ?? Self.secretaryColor(dark)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        stroke.strokeColor = c.cgColor; badge.layer?.backgroundColor = c.cgColor
        glow.layer?.contents = glassAcc.map { Self.glassGlow($0) } ?? (dark ? Self.glowDark : Self.glowLight)
        CATransaction.commit()
        badgeText.textColor = dark ? NSColor(white: 0.05, alpha: 1) : .white       // 綠底白字對比只有 2.2，用深字
    }
    static let glowPad: CGFloat = 40
    private let ring = PassView(), glow = PassView(), badge = PassView()
    var secretary = false {
        didSet {
            guard secretary != oldValue else { return }
            let was = breathing
            if was { secretary.toggle(); setBreathing(false); secretary.toggle() }      // 先停掉原本那種呼吸
            clip.layer?.borderWidth = secretary ? 0 : 1
            if secretary { clip.layer?.removeAnimation(forKey: "flashBorder"); clip.layer?.removeAnimation(forKey: "flashWidth") }
            for v in [ring, glow, badge] { v.isHidden = !secretary }
            needsLayout = true
            if was { setBreathing(true) }
        }
    }
    private func buildSecretary() {
        ring.wantsLayer = true
        stroke.fillColor = nil; stroke.lineWidth = 3; ring.layer?.addSublayer(stroke)     // 向量描邊：圓角內外緣都有反鋸齒（layer 邊框的內緣會有階梯）
        ring.autoresizingMask = [.width, .height]
        addSubview(ring)                                              // 蓋在內容上面，點擊穿過
        glow.wantsLayer = true
        glow.layer?.contentsScale = 2
        glow.layer?.contentsCenter = CGRect(x: 0.495, y: 0.495, width: 0.01, height: 0.01)      // 九宮格：改大小不用重畫
        glow.autoresizingMask = [.width, .height]
        addSubview(glow, positioned: .below, relativeTo: clip)
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 9
        let t = badgeText
        t.font = .systemFont(ofSize: 11, weight: .semibold); t.alignment = .center
        t.frame = NSRect(x: 0, y: 1, width: 38, height: 15)
        badge.addSubview(t); bar.addSubview(badge)
        for v in [ring, glow, badge] { v.isHidden = true }
    }
    /// 光暈：只畫框外（不把毛玻璃內部染紅）
    private static let glowDark = glowImage(secretaryColor(true)), glowLight = glowImage(secretaryColor(false))
    /// 12-18 玻璃模式：秘書框的光暈用桌布強調色（換桌布才重畫）
    private static var glassGlowCache: (String, CGImage?)?
    private static func glassGlow(_ c: GlassPalette.RGB) -> CGImage? {
        if let g = glassGlowCache, g.0 == c.hex { return g.1 }
        let img = glowImage(c.ns); glassGlowCache = (c.hex, img); return img
    }
    private static func glowImage(_ color: NSColor) -> CGImage? {
        let side: CGFloat = 200, k: CGFloat = 2
        guard let c = CGContext(data: nil, width: Int(side * k), height: Int(side * k), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.scaleBy(x: k, y: k)
        let all = CGRect(x: 0, y: 0, width: side, height: side)
        let path = CGPath(roundedRect: all.insetBy(dx: glowPad, dy: glowPad), cornerWidth: 12, cornerHeight: 12, transform: nil)
        c.addRect(all); c.addPath(path); c.clip(using: .evenOdd)
        c.setShadow(offset: .zero, blur: 26, color: color.withAlphaComponent(0.75).cgColor)      // blur 用底圖像素算：預覽也是 2 倍圖
        c.addPath(path); c.setFillColor(color.cgColor); c.fillPath()
        return c.makeImage()
    }

    // MARK: 拖檔案／截圖進來（11-23 Keng）：像 Ghostty 一樣把路徑貼進終端機（空白等特殊字元加反斜線），Claude Code 會把圖片當附件
    var onDropPaths: ([String]) -> Void = { _ in }
    func acceptFileDrops() {
        // 11-23 修：之前只在小視窗註冊、把網頁的拖放取消，但 WKWebView 會自己重新註冊、搶在前面 ⇒ 檔案拖進來沒反應
        // ⇒ 網頁視圖（DropWebView）自己接檔案，轉給這裡；小視窗本身（標題列）也照樣接
        registerForDraggedTypes([.fileURL])
        if let w = content as? DropWebView {
            w.onFiles = { [weak self] urls in self?.dropped(urls, via: "終端機") }
            w.onHover = { [weak self] on in
                self?.dropHover(on)
            }
        }
    }
    private func dropHover(_ on: Bool) {
        if secretary { stroke.lineWidth = on ? 5 : 3; return }
        layer?.borderWidth = on ? 2 : 0; layer?.borderColor = accent(alpha: 0.9)
    }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation {
        dropHover(true); return .copy
    }
    override func draggingExited(_ s: NSDraggingInfo?) { dropHover(false) }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        dropHover(false)
        let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { OrbitLog.write("drop.log", "\(titleLabel.stringValue)：拖進來沒有檔案路徑，類型 \(s.draggingPasteboard.types?.map(\.rawValue) ?? [])"); return false }
        dropped(urls, via: "視窗框")
        return true
    }
    /// 拖進來的檔案 ⇒ 貼跳脫過的路徑；每次寫 drop.log（11-27 拖了沒反應、查不到原因：下次有紀錄可查）
    private func dropped(_ urls: [URL], via: String) {
        let paths = urls.map { Self.shellEscape(DropCopy.readable($0).path) }
        OrbitLog.write("drop.log", "\(titleLabel.stringValue)：從\(via)拖進 \(urls.count) 個檔，貼上 \(paths.joined(separator: " ").prefix(200))")
        onDropPaths(paths)
    }
    static func shellEscape(_ p: String) -> String {
        var out = ""
        for ch in p { if " \'\"()[]{}&;$!*?<>|`#~".contains(ch) { out.append("\\") }; out.append(ch) }
        return out
    }

    override func layout() {
        super.layout()
        let o = liftOutset, chrome = bounds.insetBy(dx: -o.width, dy: -o.height)     // 外框（選到時往外長 3%）；終端機照 bounds 擺
        clip.frame = chrome; glass.frame = clip.bounds; glassTint.frame = clip.bounds
        bar.frame = NSRect(x: 0, y: chrome.height - Self.barHeight, width: chrome.width, height: Self.barHeight)
        let side: CGFloat = secretary ? 128 : 80
        badge.frame = NSRect(x: 80, y: 8, width: 38, height: 18)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ring.frame = chrome; stroke.frame = ring.bounds
        if chrome.width > 24, chrome.height > 24 { stroke.path = CGPath(roundedRect: ring.bounds.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 10.5, cornerHeight: 10.5, transform: nil) }
        CATransaction.commit()
        shade.frame = chrome; glow.frame = chrome.insetBy(dx: -Self.glowPad, dy: -Self.glowPad)
        titleLabel.frame = NSRect(x: side, y: 9, width: max(0, chrome.width - side * 2), height: 16)
        let area = NSRect(x: o.width, y: o.height, width: bounds.width, height: bounds.height - Self.barHeight)      // clip 裡的座標：跟沒放大時同一個畫面位置
        if let pane {
            let line: CGFloat = 6
            if sideBySide {
                let w = (area.width * paneShare).rounded()
                content.frame = NSRect(x: area.minX, y: area.minY, width: area.width - w - line, height: area.height)
                splitter.frame = NSRect(x: area.minX + area.width - w - line, y: area.minY, width: line, height: area.height)
                pane.frame = NSRect(x: area.minX + area.width - w, y: area.minY, width: w, height: area.height)
            } else {
                let h = (area.height * paneShare).rounded()
                content.frame = NSRect(x: area.minX, y: area.minY, width: area.width, height: area.height - h - line)
                splitter.frame = NSRect(x: area.minX, y: area.minY + area.height - h - line, width: area.width, height: line)
                pane.frame = NSRect(x: area.minX, y: area.minY + area.height - h, width: area.width, height: h)
            }
            splitter.vertical = sideBySide
        } else { content.frame = area }
        grip.frame = NSRect(x: bounds.width - 16, y: 0, width: 16, height: 16)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance(); applyColors()
        if breathing { setBreathing(false); setBreathing(true) }      // 呼吸中切深淺：換成新顏色重來
    }
    private func applyColors() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        glass.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        bar.layer?.backgroundColor = (dark ? NSColor(white: 0.09, alpha: 0.12) : NSColor(white: 0.97, alpha: 0.12)).cgColor   // 11-23 Keng：再透一點
        clip.layer?.borderColor = (dark ? NSColor(white: 1, alpha: 0.10) : NSColor(white: 0, alpha: 0.12)).cgColor
        titleLabel.textColor = dark ? Palette.green : NSColor(white: 0.08, alpha: 1)      // 11-24 深色綠白對調：標題字原本白 ⇒ 綠
        glassTint.layer?.backgroundColor = nil
        if GlassMode.on {      // 12-18 玻璃模式：底色、邊框、標題字、秘書框都用桌布配色（不再紅／綠）
            let pal = GlassMode.palette
            glassTint.layer?.backgroundColor = pal.tint.ns(0.38).cgColor
            bar.layer?.backgroundColor = pal.tint.ns(0.22).cgColor
            clip.layer?.borderColor = pal.accent.ns(0.28).cgColor
            titleLabel.textColor = pal.accent.ns
        }
        lights.forEach { $0.needsDisplay = true }
        paintSecretary(dark)
    }

    // MARK: drag the title bar to move
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard p.y >= bounds.height - Self.barHeight else { return super.mouseDown(with: e) }
        if e.clickCount == 2 { toggleZoom(); return }           // double-click the title bar = fill / restore, like macOS
        dragStart = (e.locationInWindow, frame.origin)
    }
    override func mouseDragged(with e: NSEvent) {
        guard let d = dragStart, let sup = superview else { return }
        var o = NSPoint(x: d.origin.x + e.locationInWindow.x - d.mouse.x, y: d.origin.y + e.locationInWindow.y - d.mouse.y)
        o.x = min(max(o.x, -frame.width + 120), sup.bounds.width - 120)       // keep the title bar reachable
        o.y = min(max(o.y, -frame.height + Self.barHeight + 8), sup.bounds.height - Self.barHeight)
        setFrameOrigin(o); zoomedFrom = nil; userMoved = true
    }
    override func mouseUp(with e: NSEvent) { if dragStart != nil { dragStart = nil; save() } }

    func resizeBy(dx: CGFloat, dy: CGFloat) {
        var f = frame
        f.size.width = max(420, f.width + dx)
        let h = max(260, f.height - dy)
        f.origin.y += f.height - h; f.size.height = h
        frame = f; zoomedFrom = nil; userMoved = true
        needsLayout = true
        onResized(frame.size)
    }

    /// 測試用：關閉燈中心點（視窗座標）
    var closeLightPoint: NSPoint { let l = lights[0]; return l.convert(NSPoint(x: l.bounds.midX, y: l.bounds.midY), to: nil) }
    @objc private func light(_ s: TrafficLight) {
        switch s.kind {
        case .close: onClose()
        case .minimize: onMinimize()
        case .zoom: toggleZoom()
        }
    }

    /// 跟著別的衛星改大小：左上角不動、寬高照對方，超出 Orbit42 視窗就縮進來
    func matchSize(_ size: NSSize) {
        guard let sup = superview, frame.size != size else { return }
        var f = frame; f.origin.y = f.maxY - size.height; f.size = size
        frame = Self.fit(f, in: sup.bounds); zoomedFrom = nil; needsLayout = true
    }

    func toggleZoom() {
        guard let sup = superview else { return }
        let target: NSRect
        if let back = zoomedFrom { target = back; zoomedFrom = nil }
        else { zoomedFrom = frame; target = sup.bounds.insetBy(dx: 16, dy: 16).offsetBy(dx: 0, dy: -8) }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.28; ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            animator().frame = target
        } completionHandler: { [weak self] in MainActor.assumeIsolated { self?.save() } }
    }

    /// Remembered frame, or a default on the right side of `bounds`
    func restoredFrame(in bounds: NSRect) -> NSRect {
        var f: NSRect
        if let s = UserDefaults.standard.string(forKey: Self.key), case let r = NSRectFromString(s), r.width >= 420, r.height >= 260 { f = r }
        else { let w = max(560, bounds.width * 0.5); f = NSRect(x: bounds.width - w - 28, y: 40, width: w, height: bounds.height - 120) }
        return Self.fit(f, in: bounds)
    }
    /// 11-23 Keng：記住的大小比目前 Orbit42 視窗還大（例如上次在全螢幕）⇒ 縮進來、整個留在視窗裡（上面留標題列的空間）
    static func fit(_ r: NSRect, in b: NSRect) -> NSRect {
        var f = r
        f.size.width = min(f.width, max(420, b.width - 32))
        f.size.height = min(f.height, max(260, b.height - 72))
        f.origin.x = min(max(f.origin.x, 16), max(16, b.width - f.width - 16))
        f.origin.y = min(max(f.origin.y, 16), max(16, b.height - f.height - 44))
        return f
    }
    func save() { if zoomedFrom == nil { UserDefaults.standard.set(NSStringFromRect(frame), forKey: Self.key) } }
}

/// One traffic light. Okle42 colors instead of red/yellow/green: red closes, gray tucks away, white fills.
final class TrafficLight: NSButton {
    enum Kind { case close, minimize, zoom }
    let kind: Kind
    private var hover = false
    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        isBordered = false; title = ""
        toolTip = ["關閉（先確認；結束裡面的程式、清掉內容；背景 session 也會停掉）", "收起（衛星繼續跑）", "放大／還原（也可以雙擊標題列）"][[Kind.close, .minimize, .zoom].firstIndex(of: kind)!]
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseEntered(with e: NSEvent) { hover = true; needsDisplay = true; superview?.subviews.forEach { $0.needsDisplay = true } }
    override func mouseExited(with e: NSEvent) { hover = false; needsDisplay = true }
    override func draw(_ r: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // Okle42 色票（跟 Ghostty Okle42-Dark／Light、球體同一組）：
        //   深色：綠 #4fc36a（11-23 Keng：深色的紅全部改護眼綠）／灰 #8a8a8f／白 #ededed，外圈淡黑線讓白點在深灰標題列上有邊
        //   淺色：紅 #d7261b／灰 #8c8c8c／白 #ffffff，外圈加深一點（白點在淺灰標題列上才看得到）
        let fill: NSColor, ring: NSColor
        switch kind {
        case .close: fill = dark ? NSColor(srgbRed: 0.929, green: 0.929, blue: 0.929, alpha: 1)      /* 11-24 綠白對調：關閉燈綠 ⇒ 白、放大燈白 ⇒ 綠 */ : Palette.red
        case .minimize: fill = dark ? NSColor(srgbRed: 0.541, green: 0.541, blue: 0.561, alpha: 1) : NSColor(white: 0.55, alpha: 1)
        case .zoom: fill = dark ? (GlassMode.on ? GlassMode.palette.accent.ns : Palette.green) : .white      // 12-18 玻璃模式：綠燈改桌布強調色
        }
        ring = kind == .zoom && !dark ? NSColor(white: 0, alpha: 0.35) : NSColor(white: 0, alpha: dark ? 0.45 : 0.18)
        let c = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
        fill.setFill(); c.fill()
        ring.setStroke(); c.lineWidth = 0.7; c.stroke()
        guard hover else { return }
        // symbol on hover, like macOS
        let g = NSBezierPath(); g.lineWidth = 1.3; g.lineCapStyle = .round
        let b = bounds.insetBy(dx: 3.5, dy: 3.5)
        switch kind {
        case .close: g.move(to: b.origin); g.line(to: NSPoint(x: b.maxX, y: b.maxY)); g.move(to: NSPoint(x: b.minX, y: b.maxY)); g.line(to: NSPoint(x: b.maxX, y: b.minY))
        case .minimize: g.move(to: NSPoint(x: b.minX, y: b.midY)); g.line(to: NSPoint(x: b.maxX, y: b.midY))
        case .zoom: g.move(to: NSPoint(x: b.minX, y: b.midY)); g.line(to: NSPoint(x: b.maxX, y: b.midY)); g.move(to: NSPoint(x: b.midX, y: b.minY)); g.line(to: NSPoint(x: b.midX, y: b.maxY))
        }
        (kind == .close ? (dark ? NSColor(white: 0.1, alpha: 0.75) : NSColor(srgbRed: 0.35, green: 0.02, blue: 0.0, alpha: 0.85)) : NSColor(white: 0.1, alpha: 0.75)).setStroke(); g.stroke()
    }
}

/// 只顯示、不吃點擊
final class PassView: NSView { override func hitTest(_ p: NSPoint) -> NSView? { nil } }

/// 終端機和檢視面板中間的線
final class SplitBar: NSView {
    var onDrag: (NSPoint) -> Void = { _ in }
    var vertical = true { didSet { if vertical != oldValue { window?.invalidateCursorRects(for: self); needsDisplay = true } } }
    override func resetCursorRects() { addCursorRect(bounds, cursor: vertical ? .resizeLeftRight : .resizeUpDown) }
    override func mouseDown(with e: NSEvent) {}
    override func mouseDragged(with e: NSEvent) { if let s = superview { onDrag(s.convert(e.locationInWindow, from: nil)) } }
    override func draw(_ r: NSRect) {
        NSColor(white: 0.5, alpha: 0.35).setFill()
        (vertical ? NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height) : NSRect(x: 0, y: bounds.midY - 0.5, width: bounds.width, height: 1)).fill()
    }
}

/// Bottom-right corner handle to resize the terminal window
final class ResizeGrip: NSView {
    var onDrag: (CGFloat, CGFloat) -> Void = { _, _ in }
    private var last: NSPoint?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseDown(with e: NSEvent) { last = e.locationInWindow }
    override func mouseDragged(with e: NSEvent) {
        guard let l = last else { return }
        onDrag(e.locationInWindow.x - l.x, e.locationInWindow.y - l.y); last = e.locationInWindow
    }
    override func mouseUp(with e: NSEvent) { last = nil; (superview as? TermWindowView)?.save() }
    override func draw(_ r: NSRect) {
        NSColor(white: 0.5, alpha: 0.6).setStroke()
        // 11-24 Keng：斜線收進圓角（半徑 12，圓心在左上 (4,12)）裡面，離秘書外框內緣也留一點；可拖的範圍照舊 16×16
        for (d, half) in [(5.0, 2.0), (2.0, 4.0), (-1.0, 6.0)] {
            let p = NSBezierPath(); p.lineWidth = 1
            let c = NSPoint(x: bounds.maxX - 12 + d * 0.7071, y: 12 - d * 0.7071)
            p.move(to: NSPoint(x: c.x - half * 0.7071, y: c.y - half * 0.7071)); p.line(to: NSPoint(x: c.x + half * 0.7071, y: c.y + half * 0.7071)); p.stroke()
        }
    }
}


/// 終端機網頁視圖：拖檔案進來＝貼上檔案路徑（WKWebView 預設會自己吃掉拖放，網頁也拿不到真實路徑）
final class DropWebView: WKWebView {
    var onFiles: (([URL]) -> Void)?
    var onHover: (Bool) -> Void = { _ in }
    private func files(_ s: NSDraggingInfo) -> [URL] {
        s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation {
        if onFiles != nil, files(s).isEmpty { OrbitLog.write("drop.log", "終端機：拖進來的不是檔案路徑，交給網頁處理，類型 \(s.draggingPasteboard.types?.map(\.rawValue).prefix(8).joined(separator: ",") ?? "")") }
        guard onFiles != nil, !files(s).isEmpty else { return super.draggingEntered(s) }
        onHover(true); return .copy
    }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation {
        guard onFiles != nil, !files(s).isEmpty else { return super.draggingUpdated(s) }
        return .copy
    }
    override func draggingExited(_ s: NSDraggingInfo?) { onHover(false); super.draggingExited(s) }
    override func prepareForDragOperation(_ s: NSDraggingInfo) -> Bool {
        guard onFiles != nil, !files(s).isEmpty else { return super.prepareForDragOperation(s) }
        return true
    }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        let urls = files(s)
        guard let cb = onFiles, !urls.isEmpty else { return super.performDragOperation(s) }
        onHover(false); cb(urls); return true
    }
    override func concludeDragOperation(_ s: NSDraggingInfo?) {
        if onFiles != nil, let s, !files(s).isEmpty { return }
        super.concludeDragOperation(s)
    }
}
