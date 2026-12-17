import XCTest
@testable import Orbit42Core

/// 11-29 orbit sat new：請求格式、大腦別名、名字清理、過期丟掉、回報
final class SatRequestTests: XCTestCase {
    func testBrainAliases() {
        XCTAssertEqual(SatRequest.brain("Claude"), "claude")
        for s in ["chatgpt", "ChatGPT", "codex", "gpt"] { XCTAssertEqual(SatRequest.brain(s), "codex", s) }
        for s in ["antigravity", "Antigravity", "agy", "gemini"] { XCTAssertEqual(SatRequest.brain(s), "gemini", s) }
        for s in ["grok", "Grok", "xai", "x.ai"] { XCTAssertEqual(SatRequest.brain(s), "grok", s) }      // 12-02 T1202131111：Grok 衛星做好了
    }

    func testCleanName() {
        XCTAssertEqual(SatRequest.cleanName("  Ivan's \"板\"\n第二行 "), "Ivans 板 第二行")
        XCTAssertNil(SatRequest.cleanName("  "))
        XCTAssertNil(SatRequest.cleanName(nil))
        XCTAssertEqual(SatRequest.cleanName(String(repeating: "長", count: 60))?.count, 40)
    }

    func testWriteTakeReplyAndExpiry() throws {
        let dir = NSTemporaryDirectory() + "satreq-\(UUID().uuidString)"
        setenv("ORBIT_SATREQ_DIR", dir, 1)
        defer { unsetenv("ORBIT_SATREQ_DIR"); try? FileManager.default.removeItem(atPath: dir) }
        let a = SatRequest(brain: "gemini", cwd: "/tmp", name: "Ag")
        let old = SatRequest(brain: "codex", at: Date().addingTimeInterval(-300))
        try a.write(); try old.write()
        let got = SatRequest.takeAll()
        XCTAssertEqual(got.map(\.id), [a.id], "5 分鐘前的請求不開（App 沒開時排的，不能之後一次開一堆）")
        XCTAssertEqual(got.first?.name, "Ag")
        XCTAssertTrue(SatRequest.takeAll().isEmpty, "拿過就刪")
        SatRequest.reply(a.id, ok: true, message: "已開")
        let r = SatRequest.waitReply(a.id, timeout: 1)
        XCTAssertEqual(r?.ok, true); XCTAssertEqual(r?.message, "已開")
        // 沒人回：等完把請求收回
        let b = SatRequest(brain: "codex"); try b.write()
        XCTAssertNil(SatRequest.waitReply(b.id, timeout: 0.3))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/\(b.id).json"))
    }

    // 12-11 T1211204145：--fg 開前景 Claude 衛星；不帶照舊背景（學長 11-24 的設計）
    func testForegroundFlagRoundTripsAndOldRequestsStayBackground() throws {
        let dir = NSTemporaryDirectory() + "satreq-\(UUID().uuidString)"
        setenv("ORBIT_SATREQ_DIR", dir, 1)
        defer { unsetenv("ORBIT_SATREQ_DIR"); try? FileManager.default.removeItem(atPath: dir) }
        try SatRequest(brain: "claude", name: "前景", fg: true).write()
        try SatRequest(brain: "claude", name: "背景").write()
        let got = SatRequest.takeAll()
        XCTAssertEqual(got.first { $0.name == "前景" }?.fg, true)
        XCTAssertNil(got.first { $0.name == "背景" }?.fg, "沒帶 --fg 不寫這欄")
        // 舊版指令寫的請求（沒有 fg 欄）照樣讀得到、當背景
        let old = #"{"v":1,"id":"old1","brain":"claude","at":"\#(ISO8601DateFormatter().string(from: Date()))"}"#
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try Data(old.utf8).write(to: URL(fileURLWithPath: dir + "/old1.json"))
        let o = SatRequest.takeAll()
        XCTAssertEqual(o.map(\.id), ["old1"]); XCTAssertNil(o.first?.fg)
    }

    func testSatModeDecision() {
        XCTAssertEqual(SatMode.of(brain: "claude", fg: false, backgroundAvailable: true), .background, "預設 Claude 走背景")
        XCTAssertEqual(SatMode.of(brain: "claude", fg: true, backgroundAvailable: true), .foreground, "--fg 直接開")
        XCTAssertEqual(SatMode.of(brain: "claude", fg: false, backgroundAvailable: false), .foreground, "測試（螢幕外）照舊直接開")
        for b in ["codex", "gemini", "grok"] { XCTAssertEqual(SatMode.of(brain: b, fg: false, backgroundAvailable: true), .foreground, "\(b) 沒有背景模式") }
    }

    func testWhereLabelShowsForegroundOrBackground() {
        XCTAssertEqual(SatMode.whereLabel(kind: "bg", host: "Orbit42"), "背景")
        XCTAssertEqual(SatMode.whereLabel(kind: "board", host: nil), "Orbit42")
        XCTAssertEqual(SatMode.whereLabel(kind: "interactive", host: "Orbit42"), "Orbit42 前景")
        XCTAssertEqual(SatMode.whereLabel(kind: "interactive", host: "Ghostty"), "Ghostty")
        XCTAssertNil(SatMode.whereLabel(kind: "interactive", host: nil))
        XCTAssertTrue(SatMode.foreground.label.contains("重開會跟著關"), "前景要寫出取捨")
    }
}
