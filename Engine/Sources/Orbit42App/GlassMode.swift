import AppKit

/// 12-18 使用者「把系統介面全部改成玻璃」（參考 FounderOS 影片：桌布清楚、面板是半透明毛玻璃）。
/// 開了之後：Orbit42 主視窗不再是黑底，透出桌面桌布（加一層淡淡的暗色讓字看得清楚）；
/// 球體網頁背景變透明（html.glass）；衛星終端機的毛玻璃改成直接模糊桌布（behindWindow）。
/// 預設關（別台 Mac 不受影響），App 選單「玻璃模式」切換，免重開。
public enum GlassMode {
    public static let key = "orbit.glass"
    public static let changed = Notification.Name("ai.okle42.orbit42.glassChanged")

    public static var on: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set {
            guard newValue != on else { return }
            UserDefaults.standard.set(newValue, forKey: key)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// 主視窗暗色層的透明度：太淡字會糊在桌布上，太濃就看不到桌布（深色 0.30、淺色 0.35 白）
    public static func dimAlpha(dark: Bool) -> Double { dark ? 0.30 : 0.35 }

    // MARK: 配色跟著桌布走（GlassPalette.swift）

    /// 目前桌布算出來的配色（玻璃模式開著才用）
    @MainActor public private(set) static var palette: GlassPalette = .fallback
    @MainActor private static var lastURL: URL?
    /// 桌布換了才重算（主螢幕那張）；配色有變就發 changed，大家跟著換。回傳有沒有變
    @MainActor @discardableResult public static func refreshPalette(force: Bool = false) -> Bool {
        let url = NSScreen.main.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }
        guard force || url != lastURL else { return false }
        lastURL = url
        var isDir: ObjCBool = false
        let p = url.flatMap { u in FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) && !isDir.boolValue ? GlassPalette.analyze(url: u) : nil } ?? .fallback
        guard p != palette else { return false }
        palette = p
        NotificationCenter.default.post(name: changed, object: nil)
        return true
    }
    /// 主螢幕桌布檔（refreshPalette 記下來的）
    @MainActor public static var wallpaperURL: URL? { lastURL }
    /// 12-18 全螢幕：macOS 全螢幕空間後面沒有桌布（透明＝黑），改由 Orbit42 自己在視窗最底層畫桌布 ⇒ 毛玻璃改模糊視窗裡的這張（withinWindow）
    @MainActor public static var inWindowBackdrop = false {
        didSet { if inWindowBackdrop != oldValue { NotificationCenter.default.post(name: changed, object: nil) } }
    }
    /// 衛星毛玻璃該模糊誰：視窗後面的桌面（一般視窗）或視窗裡自己畫的桌布（全螢幕）
    @MainActor public static var blurBehindWindow: Bool { on && !inWindowBackdrop }
    /// 給網頁（球體、終端機）的配色：{on, dark, tint, accent}
    @MainActor public static var jsInfo: [String: Any] {
        ["on": on, "dark": palette.dark, "tint": palette.tint.hex, "accent": palette.accent.hex]
    }
}
