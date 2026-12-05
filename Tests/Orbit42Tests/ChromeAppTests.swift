import XCTest
@testable import Orbit42

/// 12-05 Green Boss「有修了嗎」：衛星的無頭瀏覽器不能再借用 Google Chrome.app（AppleScript 喊 "Google Chrome" 會被它接走）
final class ChromeAppTests: XCTestCase {
    typealias A = ChromeApp
    let home = "/Users/x"
    let gc = URL(fileURLWithPath: "/Applications/Google Chrome.app")
    var root: String { A.installRoot(home: home) }

    private func ids(_ m: [String: String]) -> (String) -> String? { { m[$0] } }

    func testPrefersOwnIdentityOverGoogleChrome() {
        let cft = "\(root)/158.0.8127.107/chrome-mac-arm64/Google Chrome for Testing.app"
        let pick = A.choose(candidates: A.candidatePaths(home: home, env: [:], installedVersions: ["158.0.8127.107"]),
                            bundleID: ids([cft: "com.google.chrome.for.testing"]), executableOK: { _ in true }, fallback: gc)
        XCTAssertEqual(pick, A(url: URL(fileURLWithPath: cft), kind: .testing))
        XCTAssertFalse(pick!.sharesGoogleChromeIdentity)
    }

    func testChromiumInApplications() {
        let pick = A.choose(candidates: A.candidatePaths(home: home, env: [:], installedVersions: []),
                            bundleID: ids(["/Applications/Chromium.app": "org.chromium.Chromium"]), executableOK: { _ in true }, fallback: gc)
        XCTAssertEqual(pick?.kind, .chromium)
    }

    /// 找不到替代 ⇒ 退回現在的寫法（Google Chrome），不是開不起來
    func testFallsBackToGoogleChrome() {
        let pick = A.choose(candidates: A.candidatePaths(home: home, env: [:], installedVersions: []),
                            bundleID: ids([:]), executableOK: { _ in true }, fallback: gc)
        XCTAssertEqual(pick, A(url: gc, kind: .googleChrome))
        XCTAssertTrue(pick!.sharesGoogleChromeIdentity)
        XCTAssertNil(A.choose(candidates: [], bundleID: ids([:]), executableOK: { _ in true }, fallback: nil))
    }

    /// 有人把 Google Chrome 本人（或改了名的複本）放在候選路徑上：不能當成「自己身分」
    func testGoogleChromeCopyIsNotOwnIdentity() {
        let p = "/Applications/Chromium.app"
        let pick = A.choose(candidates: [p], bundleID: ids([p: "com.google.Chrome"]), executableOK: { _ in true }, fallback: gc)
        XCTAssertEqual(pick?.kind, .googleChrome)
        XCTAssertEqual(pick?.url, gc)
        XCTAssertNil(A.kind(bundleID: "com.google.Chrome"))
        XCTAssertNil(A.kind(bundleID: nil))
    }

    /// 執行檔不在（裝到一半）就跳過換下一個
    func testSkipsBrokenInstall() {
        let a = "\(root)/159.0.1.1/chrome-mac-arm64/Google Chrome for Testing.app"
        let b = "\(root)/158.0.8127.107/chrome-mac-arm64/Google Chrome for Testing.app"
        let pick = A.choose(candidates: A.candidatePaths(home: home, env: [:], installedVersions: ["158.0.8127.107", "159.0.1.1"]),
                            bundleID: ids([a: "com.google.chrome.for.testing", b: "com.google.chrome.for.testing"]),
                            executableOK: { $0.url.path != a }, fallback: gc)
        XCTAssertEqual(pick?.url.path, b)
    }

    func testCandidateOrder() {
        let c = A.candidatePaths(home: home, env: ["ORBIT_CHROME_APP": "/opt/My.app"],
                                 installedVersions: ["158.0.8127.9", ".dl.abc", "158.0.8127.107"])
        XCTAssertEqual(c.first, "/opt/My.app")                                       // 環境變數最優先
        XCTAssertEqual(c[1], "\(root)/158.0.8127.107/chrome-mac-arm64/Google Chrome for Testing.app")   // 新版先（107 > 9）
        XCTAssertFalse(c.contains { $0.contains(".dl.") })                           // 下載到一半的暫存不算
        XCTAssertTrue(c.contains("/Applications/Google Chrome for Testing.app"))
        XCTAssertTrue(c.contains("\(home)/Applications/Chromium.app"))
        XCTAssertFalse(c.contains { $0.hasSuffix("/Google Chrome.app") })
    }

    func testVersionLess() {
        XCTAssertTrue(A.versionLess("158.0.8127.9", "158.0.8127.107"))
        XCTAssertFalse(A.versionLess("159.0.0.0", "158.9.9.9"))
        XCTAssertFalse(A.versionLess("158.0.1", "158.0.1.0"))
    }

    /// Google Chrome 照舊用原本的設定檔（11/26 登入好的不受影響）；自己身分的那支分開放
    func testProfiles() {
        XCTAssertEqual(A.profile(for: .googleChrome, home: home, env: [:]), "\(home)/Library/Application Support/Orbit42/Chrome")
        XCTAssertEqual(A.profile(for: .testing, home: home, env: [:]), "\(home)/Library/Application Support/Orbit42/ChromeTesting")
        XCTAssertEqual(A.profile(for: .testing, home: home, env: ["ORBIT_CHROME_PROFILE": "/tmp/p"]), "/tmp/p")
    }

    /// 11-26 身分字串：大版本跟著實際跑的那支走，讀不到當 140
    func testMajor() {
        XCTAssertEqual(A.major("158.0.8127.107"), "158")
        XCTAssertEqual(A.major(nil), "140")
        XCTAssertEqual(A.major(""), "140")
    }

    /// 11-26 Google 登入：不管用哪一支，身分字串都不能自稱 HeadlessChrome
    @MainActor func testDesktopUAHasNoHeadless() {
        XCTAssertFalse(ChromeBrowser.desktopUA.contains("Headless"))
        XCTAssertTrue(ChromeBrowser.desktopUA.contains("Chrome/\(ChromeBrowser.major).0.0.0"))
    }

    func testExecutableNameFromInfoPlist() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cft-\(UUID().uuidString)/Fake.app/Contents")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleExecutable": "Google Chrome for Testing", "CFBundleIdentifier": "com.google.chrome.for.testing",
                                    "CFBundleShortVersionString": "158.0.8127.107", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: dir.appendingPathComponent("Info.plist"))
        let app = A(url: dir.deletingLastPathComponent(), kind: .testing)
        XCTAssertEqual(app.executable.lastPathComponent, "Google Chrome for Testing")
        XCTAssertEqual(app.version, "158.0.8127.107")
    }
}
