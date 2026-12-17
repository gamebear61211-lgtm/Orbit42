import Foundation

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
}
