import AppKit
import Orbit42App

/// 12-18 使用者「把系統介面全部改成玻璃」：App 選單「玻璃模式（透出桌布）」打勾切換，免重開。
/// 也可以在終端機：defaults write <bundle id> orbit.glass -bool YES（下次開 App 生效）
@MainActor
final class GlassMenu: NSObject, NSMenuItemValidation {
    static let shared = GlassMenu()

    func installMenu() {
        let i = NSMenuItem(title: "玻璃模式（透出桌布）", action: #selector(toggle), keyEquivalent: "")
        i.target = self; _ = EditMenu.addAppItem(i)
    }

    func validateMenuItem(_ i: NSMenuItem) -> Bool { i.state = GlassMode.on ? .on : .off; return true }

    @objc private func toggle() {
        GlassMode.on.toggle()
        OrbitWindow.shared.toast(GlassMode.on ? "玻璃模式開：桌布換成想看的圖（系統設定 › 桌面背景）效果最好" : "玻璃模式關")
    }
}
