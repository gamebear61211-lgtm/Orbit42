import AppKit

/// 12-05 Green Boss「有修了嗎」：衛星背後的無頭瀏覽器以前直接跑他的「Google Chrome.app」，
/// 系統把它當成 Google Chrome 本人 ⇒ 別的程式用 AppleScript 喊 "Google Chrome"（字幕讀 YouTube、Shakes 的腳本）會被它接走。
/// 改成優先用另一支有自己身分（bundle id）的 Chromium：Chrome for Testing → Chromium；都沒有才退回 Google Chrome 並記 log。
///
/// 為什麼不把 Google Chrome.app 複製一份改 bundle id（12-05 實測過）：子程序（GPU、網路、分頁）寫死去找
/// 「com.google.Chrome.MachPortRendezvousServer.<pid>」，主程式改了身分就對不上 ⇒ 子程序全掛、頁面打不開。只能用另外編好的版本。
///
/// 安裝 Chrome for Testing：scripts/install_chrome_for_testing.sh（裝到 Orbit42/ChromeForTesting/<版本>/）。
/// 無頭 Chrome 每次啟動都重新找一次 ⇒ 裝好之後衛星網頁下次重開就會換過去，不用重開 Orbit42。
struct ChromeApp: Equatable {
    enum Kind: String { case testing = "Chrome for Testing", chromium = "Chromium", googleChrome = "Google Chrome" }
    let url: URL
    let kind: Kind

    static let googleChromeID = "com.google.Chrome"
    static let ownIDs: [(String, Kind)] = [("com.google.chrome.for.testing", .testing), ("org.chromium.Chromium", .chromium)]

    /// 真的要執行的檔案（Chrome for Testing 叫「Google Chrome for Testing」、Chromium 叫「Chromium」，看 Info.plist）
    var executable: URL {
        let name = Bundle(url: url)?.infoDictionary?["CFBundleExecutable"] as? String ?? kind.rawValue
        return url.appendingPathComponent("Contents/MacOS/" + name)
    }
    var version: String { Bundle(url: url)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }
    /// 跟 Google Chrome 共用身分 ⇒ AppleScript 喊 "Google Chrome" 會被接走
    var sharesGoogleChromeIdentity: Bool { kind == .googleChrome }

    /// 設定檔：Google Chrome 照舊用 Orbit42/Chrome；自己身分的那支另開 Orbit42/ChromeTesting。
    /// 分開的原因：cookie 用鑰匙圈裡各自的金鑰加密（Google Chrome 的拿不到）、版本也可能比舊設定檔舊（降版會出事）。
    /// 代價：換過去第一次要在「在衛星的 Chrome 登入 Google⋯」重新登一次。
    static func profile(for kind: Kind, home: String = NSHomeDirectory(), env: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let p = env["ORBIT_CHROME_PROFILE"], !p.isEmpty { return p }
        let base = home + "/Library/Application Support/Orbit42/"
        return base + (kind == .googleChrome ? "Chrome" : "ChromeTesting")
    }

    /// scripts/install_chrome_for_testing.sh 裝的位置
    static func installRoot(home: String = NSHomeDirectory()) -> String { home + "/Library/Application Support/Orbit42/ChromeForTesting" }

    /// 要找的順序（都是 .app 路徑）：環境變數指定 → 自己裝的 Chrome for Testing（版本新的先）→ /Applications、~/Applications 的 CfT／Chromium
    static func candidatePaths(home: String = NSHomeDirectory(), env: [String: String] = ProcessInfo.processInfo.environment,
                               installedVersions: [String]? = nil) -> [String] {
        var out: [String] = []
        if let p = env["ORBIT_CHROME_APP"], !p.isEmpty { out.append(p) }
        let root = installRoot(home: home)
        let versions = installedVersions ?? ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [])
        for v in versions.filter({ $0.first?.isNumber == true }).sorted(by: { versionLess($1, $0) }) {
            for arch in ["chrome-mac-arm64", "chrome-mac-x64"] {
                out.append("\(root)/\(v)/\(arch)/Google Chrome for Testing.app")
            }
        }
        for dir in ["/Applications", home + "/Applications"] {
            out.append(dir + "/Google Chrome for Testing.app")
            out.append(dir + "/Chromium.app")
        }
        return out
    }

    /// 大版本（身分字串用）：讀不到就當 140
    static func major(_ version: String?) -> String {
        guard let m = version?.split(separator: ".").first, Int(m) != nil else { return "140" }
        return String(m)
    }

    /// 「158.0.8127.9」<「158.0.8127.107」：一段一段比數字
    static func versionLess(_ a: String, _ b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p < q }
        }
        return false
    }

    /// 依 bundle id 認種類；Google Chrome 本人（或認不得的）不算「自己身分」
    static func kind(bundleID: String?) -> Kind? {
        guard let id = bundleID else { return nil }
        return ownIDs.first { $0.0.caseInsensitiveCompare(id) == .orderedSame }?.1
    }

    /// 挑一支：第一個存在、bundle id 是自己身分、執行檔在的；都沒有 ⇒ 退回 Google Chrome（fallback 給 nil 就是這台沒 Chrome）
    static func choose(candidates: [String], bundleID: (String) -> String?, executableOK: (ChromeApp) -> Bool,
                       registered: [URL] = [], fallback: URL?) -> ChromeApp? {
        for path in candidates + registered.map(\.path) {
            guard let k = kind(bundleID: bundleID(path)) else { continue }
            let app = ChromeApp(url: URL(fileURLWithPath: path), kind: k)
            if executableOK(app) { return app }
        }
        return fallback.map { ChromeApp(url: $0, kind: .googleChrome) }
    }

    /// 這台現在該用哪一支
    @MainActor static func resolve() -> ChromeApp? {
        let ws = NSWorkspace.shared
        let registered = ownIDs.compactMap { ws.urlForApplication(withBundleIdentifier: $0.0) }
        let app = choose(candidates: candidatePaths(),
                         bundleID: { Bundle(path: $0)?.bundleIdentifier },
                         executableOK: { FileManager.default.isExecutableFile(atPath: $0.executable.path) },
                         registered: registered,
                         fallback: ws.urlForApplication(withBundleIdentifier: googleChromeID))
        report(app)
        return app
    }

    /// 選到的換了才記一次 log（每次開無頭 Chrome 都會找，不要洗版）
    @MainActor private static var lastReported: String?
    @MainActor private static func report(_ app: ChromeApp?) {
        let key = app.map { "\($0.kind.rawValue) \($0.url.path)" } ?? "none"
        guard key != lastReported else { return }
        lastReported = key
        guard let app else { return OrbitLog.restore("無頭 Chrome：這台找不到 Chrome for Testing／Chromium，也沒有 Google Chrome") }
        if app.sharesGoogleChromeIdentity {
            OrbitLog.restore("無頭 Chrome：找不到 Chrome for Testing／Chromium，退回用 Google Chrome（\(app.url.path)）——"
                + "別的程式用 AppleScript 喊 \"Google Chrome\" 可能會被衛星的無頭 Chrome 接走。裝法：scripts/install_chrome_for_testing.sh")
        } else {
            OrbitLog.restore("無頭 Chrome：用 \(app.kind.rawValue) \(app.version)（\(app.url.path)），不跟 Google Chrome 共用身分")
        }
    }
}
