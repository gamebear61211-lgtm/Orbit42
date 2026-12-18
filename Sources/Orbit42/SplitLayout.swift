import AppKit
import WebKit
import Orbit42App

/// 12-18 使用者在看板選「做影片那種版面（左側欄＋終端機並排＋底下輸入框）」（參考 FounderOS 影片）。
/// App 選單「版面：並排（左側欄＋底部輸入）」打勾切換，免重開；預設關，關掉就回原本的球體＋斜對角衛星。
/// - 左側欄：開著的衛星清單（秘書標★），點一下那顆浮到最上面
/// - 中間：開著的衛星照格子並排（1～3 顆一排，4 顆 2×2，再多就兩排）
/// - 底部輸入框：打字按 Enter ⇒ 送進最上面那顆衛星（等於在它的終端機打字＋Enter）
/// - 球體：只留右上工具列，球、卡片收起（不跟並排的終端機疊在一起）
enum SplitLayout {
    static let key = "orbit.layout.split"
    static let changed = Notification.Name("ai.okle42.orbit42.splitChanged")
    static var on: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { guard newValue != on else { return }; UserDefaults.standard.set(newValue, forKey: key); NotificationCenter.default.post(name: changed, object: nil) }
    }
    static let sidebarWidth: CGFloat = 232, inputHeight: CGFloat = 52, gap: CGFloat = 12, top: CGFloat = 52

    /// 純函式（好測）：n 顆衛星在 area 裡怎麼排（回傳由左上開始、一排一排）
    static func grid(count n: Int, in area: CGRect, gap: CGFloat) -> [CGRect] {
        guard n > 0 else { return [] }
        let cols = n <= 3 ? n : n == 4 ? 2 : Int((Double(n) / 2).rounded(.up))
        let rows = Int((Double(n) / Double(cols)).rounded(.up))
        let w = (area.width - gap * CGFloat(cols - 1)) / CGFloat(cols), h = (area.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
        return (0..<n).map { i in
            let r = i / cols, c = i % cols
            return CGRect(x: area.minX + CGFloat(c) * (w + gap), y: area.maxY - CGFloat(r + 1) * h - CGFloat(r) * gap, width: w, height: h).integral
        }
    }
}

@MainActor
final class SplitMenu: NSObject, NSMenuItemValidation {
    static let shared = SplitMenu()
    func installMenu() {
        let i = NSMenuItem(title: "版面：並排（左側欄＋底部輸入）", action: #selector(toggle), keyEquivalent: "")
        i.target = self; _ = EditMenu.addAppItem(i)
    }
    func validateMenuItem(_ i: NSMenuItem) -> Bool { i.state = SplitLayout.on ? .on : .off; return true }
    @objc private func toggle() { SplitLayout.on.toggle() }
}

/// 左側欄＋底部輸入框（玻璃底：毛玻璃＋桌布底色，跟衛星同一套）
@MainActor
final class SplitChrome: NSObject {
    let sidebar = NSView(), input = NSView()
    private let sideGlass = NSVisualEffectView(), inputGlass = NSVisualEffectView()
    private let sideTint = NSView(), inputTint = NSView()
    private let list = NSStackView(), header = NSTextField(labelWithString: "衛星")
    let field = NSTextField()
    private let hint = NSTextField(labelWithString: "")
    var onPick: (String) -> Void = { _ in }
    var onSend: (String) -> Void = { _ in }

    override init() {
        super.init()
        for (box, glass, tint) in [(sidebar, sideGlass, sideTint), (input, inputGlass, inputTint)] {
            box.wantsLayer = true; box.layer?.cornerRadius = 14; box.layer?.masksToBounds = true; box.layer?.borderWidth = 1
            glass.material = .popover; glass.state = .active; glass.autoresizingMask = [.width, .height]; box.addSubview(glass)
            tint.wantsLayer = true; tint.autoresizingMask = [.width, .height]; box.addSubview(tint)
        }
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        sidebar.addSubview(header)
        list.orientation = .vertical; list.alignment = .leading; list.spacing = 2
        sidebar.addSubview(list)
        field.placeholderString = "跟衛星說…（Enter 送出）"
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none
        field.font = .systemFont(ofSize: 14)
        field.target = self; field.action = #selector(send)
        input.addSubview(field)
        hint.font = .systemFont(ofSize: 11); input.addSubview(hint)
    }

    func layout(in b: NSRect) {
        let L = SplitLayout.self
        sidebar.frame = NSRect(x: 12, y: 12, width: L.sidebarWidth, height: max(100, b.height - 12 - L.top))
        input.frame = NSRect(x: 12 + L.sidebarWidth + L.gap, y: 12, width: max(200, b.width - 24 - L.sidebarWidth - L.gap), height: L.inputHeight - 8)
        for (box, glass, tint) in [(sidebar, sideGlass, sideTint), (input, inputGlass, inputTint)] { glass.frame = box.bounds; tint.frame = box.bounds }
        header.frame = NSRect(x: 14, y: sidebar.bounds.height - 30, width: L.sidebarWidth - 28, height: 16)
        let listH = list.fittingSize.height
        list.frame = NSRect(x: 8, y: max(8, sidebar.bounds.height - 40 - listH), width: L.sidebarWidth - 16, height: min(listH, sidebar.bounds.height - 48))
        hint.sizeToFit()
        hint.frame.origin = NSPoint(x: input.bounds.width - hint.frame.width - 14, y: (input.bounds.height - hint.frame.height) / 2)
        field.frame = NSRect(x: 14, y: (input.bounds.height - 22) / 2, width: max(80, hint.frame.minX - 24), height: 22)
    }

    /// 衛星清單＋配色（玻璃模式開著就用桌布配色，否則中性深／淺）
    func refresh(sats: [(id: String, title: String, secretary: Bool, front: Bool)], target: String?, dark: Bool) {
        let glassOn = GlassMode.on, pal = GlassMode.palette
        let ink = dark ? NSColor(srgbRed: 0.95, green: 0.93, blue: 0.87, alpha: 1) : NSColor(white: 0.08, alpha: 1)
        let acc = glassOn ? pal.accent.ns : (dark ? Palette.green : Palette.red)
        for (box, glass, tint) in [(sidebar, sideGlass, sideTint), (input, inputGlass, inputTint)] {
            glass.blendingMode = GlassMode.blurBehindWindow ? .behindWindow : .withinWindow
            glass.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            tint.layer?.backgroundColor = glassOn ? pal.tint.ns(0.38).cgColor : nil
            box.layer?.borderColor = glassOn ? pal.accent.ns(0.28).cgColor : NSColor(white: dark ? 1 : 0, alpha: 0.12).cgColor
        }
        header.textColor = acc
        field.textColor = ink
        field.placeholderAttributedString = NSAttributedString(string: target.map { "跟「\($0)」說…（Enter 送出）" } ?? "先開一顆衛星",
                                                               attributes: [.foregroundColor: ink.withAlphaComponent(0.45), .font: NSFont.systemFont(ofSize: 14)])
        hint.stringValue = "⏎ 送出"; hint.textColor = ink.withAlphaComponent(0.4)
        let want = sats.map { "\($0.id)|\($0.title)|\($0.secretary)|\($0.front)" }.joined(separator: "\n") + "|\(acc)|\(dark)"
        guard want != shown else { return }
        shown = want
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for s in sats {
            let b = NSButton(title: "", target: self, action: #selector(pick(_:)))
            b.isBordered = false; b.alignment = .left; b.identifier = NSUserInterfaceItemIdentifier(s.id)
            b.wantsLayer = true; b.layer?.cornerRadius = 7
            b.layer?.backgroundColor = s.front ? acc.withAlphaComponent(0.16).cgColor : nil
            b.attributedTitle = NSAttributedString(string: (s.secretary ? "★ " : "• ") + s.title,
                                                   attributes: [.foregroundColor: s.secretary || s.front ? acc : ink, .font: NSFont.systemFont(ofSize: 12.5, weight: s.front ? .semibold : .regular)])
            b.lineBreakMode = .byTruncatingTail
            b.translatesAutoresizingMaskIntoConstraints = false
            list.addArrangedSubview(b)
            b.widthAnchor.constraint(equalToConstant: SplitLayout.sidebarWidth - 16).isActive = true
            b.heightAnchor.constraint(equalToConstant: 28).isActive = true
        }
        layout(in: sidebar.superview?.bounds ?? .zero)
    }
    private var shown = ""
    @objc private func pick(_ b: NSButton) { if let id = b.identifier?.rawValue { onPick(id) } }
    @objc private func send() {
        let t = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        onSend(t); field.stringValue = ""
    }
}

extension OrbitWindow {
    /// 開／關並排版面：加上或拿掉側欄與輸入框、球體收起卡片、衛星重排
    func applySplit() {
        guard let root = window.contentView else { return }
        let on = SplitLayout.on
        (sphereView as? WKWebView)?.evaluateJavaScript("document.body.classList.toggle('split', \(on))")
        if on {
            let c = splitChrome ?? SplitChrome()
            if splitChrome == nil {
                splitChrome = c
                c.onPick = { [weak self] id in guard let self, let w = self.satWins[id] else { return }; self.raise(w); w.flash(); self.refreshSplit() }
                c.onSend = { [weak self] text in
                    guard let self, let w = self.frontSat, let id = self.satWins.first(where: { $0.value === w })?.key else { return }
                    if !self.host.sendLine(id, text) { self.toast("送不進這顆衛星（還沒開好或已經結束）") }
                }
                Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { if SplitLayout.on { self?.refreshSplit() } } }
            }
            for v in [c.sidebar, c.input] where v.superview !== root {
                v.wantsLayer = true; v.layer?.zPosition = 9      // 衛星從 10 起跳：側欄、輸入框在球體上面
                root.addSubview(v)
            }
            c.layout(in: root.bounds)
            refreshSplit()
        } else {
            splitChrome?.sidebar.removeFromSuperview(); splitChrome?.input.removeFromSuperview()
            for w in satWins.values { w.userMoved = false }      // 回原本版面：全部重新斜對角排
        }
        autoArrange()
    }

    func refreshSplit() {
        guard SplitLayout.on, let c = splitChrome else { return }
        let front = frontSat
        let wins = satWins.filter { !$0.value.isHidden && $0.value.wantShown && !$0.key.hasPrefix("3d-") }.sorted { $0.value.seq < $1.value.seq }
        let dark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        c.refresh(sats: wins.map { (id: $0.key, title: $0.value.titleLabel.stringValue.isEmpty ? $0.key : $0.value.titleLabel.stringValue, secretary: $0.value.secretary, front: $0.value === front) },
                  target: front.map { $0.titleLabel.stringValue }, dark: dark)
    }

    /// 並排版面的衛星排法：側欄右邊、輸入框上面、工具列下面這塊，照格子排（放大中的不動）
    func tileSplit() {
        guard let root = window.contentView else { return }
        let wins = root.subviews.compactMap { $0 as? TermWindowView }.filter { !$0.isHidden && $0.wantShown && !$0.zoomed }.sorted { $0.seq < $1.seq }
        restack()
        let L = SplitLayout.self, b = root.bounds
        let area = CGRect(x: 12 + L.sidebarWidth + L.gap, y: 12 + L.inputHeight, width: b.width - 24 - L.sidebarWidth - L.gap, height: b.height - 12 - L.inputHeight - L.top)
        let frames = SplitLayout.grid(count: wins.count, in: area, gap: L.gap)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.3; ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            for (w, f) in zip(wins, frames) { w.userMoved = false; w.animator().frame = f }
        }
        splitChrome?.layout(in: b)
        refreshSplit()
    }
}
