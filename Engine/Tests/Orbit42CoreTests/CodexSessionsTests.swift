import Foundation
import Testing
@testable import Orbit42Core

// 12-01 Green Boss：戰情面板的「ChatGPT」區，從 ~/.codex 的對話檔讀出標題、狀態、在做什麼、最後回覆
@Suite("CodexSessions")
struct CodexSessionsTests {
    let now = Date(timeIntervalSince1970: 1_796_120_000)

    func line(_ type: String, _ payload: [String: Any]) -> String {
        let d = try! JSONSerialization.data(withJSONObject: ["timestamp": "2026-12-01T10:00:00Z", "type": type, "payload": payload])
        return String(decoding: d, as: UTF8.self)
    }
    func user(_ t: String) -> String { line("response_item", ["type": "message", "role": "user", "content": [["type": "input_text", "text": t]]]) }

    /// 假的 ~/.codex：index＋當天資料夾裡的對話檔（mtime 可設）
    func root(_ files: [(id: String, lines: [String], mtime: Date)], index: [String]) throws -> URL {
        let r = FileManager.default.temporaryDirectory.appendingPathComponent("codex-\(UUID().uuidString)")
        let c = Calendar.current.dateComponents([.year, .month, .day], from: now)
        let dir = r.appendingPathComponent(String(format: "sessions/%04d/%02d/%02d", c.year!, c.month!, c.day!))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try (index.joined(separator: "\n") + "\n").write(to: r.appendingPathComponent("session_index.jsonl"), atomically: true, encoding: .utf8)
        for f in files {
            let u = dir.appendingPathComponent("rollout-2026-12-01T18-12-35-\(f.id).jsonl")
            try (f.lines.joined(separator: "\n") + "\n").write(to: u, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: f.mtime], ofItemAtPath: u.path)
        }
        return r
    }

    let idA = "01a23117-8905-74a0-b649-c85aafb972be"
    let idB = "01a2310f-d00b-76c0-8f23-a3e9f749e7fc"
    let idC = "01a23111-f849-7d23-8ff0-ead12a9994fa"
    let idOld = "01a20000-0000-7000-8000-000000000000"

    @Test func titlesStatusDoingSummary() throws {
        let a = [line("session_meta", ["id": idA, "cwd": "/Users/x"]),
                 line("event_msg", ["type": "task_started"]),
                 line("turn_context", ["cwd": "/Users/x/Gate25"]),
                 user("<environment_context>\n<cwd>/Users/x</cwd></environment_context>"),
                 user("我要做平行宇宙 Gate25 的廣告"),
                 line("event_msg", ["type": "task_complete", "last_agent_message": "我把素材組成一支 **74 秒**直式粗剪：\n`preview.mp4`"]),
                 line("event_msg", ["type": "task_started"]),
                 line("response_item", ["type": "message", "role": "developer", "content": [["type": "input_text", "text": "系統指示"]]]),
                 user("# AGENTS.md instructions for /Users/x"),
                 user("你這邊先幫我收尾")]
        let b = [line("event_msg", ["type": "task_started"]), user("讀檔案回報重點"),
                 line("event_msg", ["type": "task_complete", "last_agent_message": "重點有三個"])]
        let c = [line("event_msg", ["type": "task_started"]), user("查看手機聊天內容")]     // 開了沒做完、20 分鐘沒動 ⇒ 中斷
        let r = try root([(idA, a, now - 60), (idB, b, now - 300), (idC, c, now - 1200), (idOld, b, now - 13 * 3600)],
                         index: [#"{"id":"\#(idA)","thread_name":"舊標題","updated_at":"x"}"#,
                                 #"{"id":"\#(idB)","thread_name":"閱讀檔案並回報重點","updated_at":"x"}"#,
                                 #"{"id":"\#(idA)","thread_name":"製作平行宇宙Gate25廣告","updated_at":"x"}"#])
        defer { try? FileManager.default.removeItem(at: r) }
        let rows = CodexSessions.read(root: r.path, home: "/Users/x", now: now)
        #expect(rows.map(\.id) == [idA, idB, idC])                     // 新的在前；13 小時前的不列
        #expect(rows[0].title == "製作平行宇宙Gate25廣告")                // index 後面的蓋前面
        #expect(rows[0].status == "進行中")                              // 最後一輪開始了還沒做完、1 分鐘前有動
        #expect(rows[0].doing == "你這邊先幫我收尾")                      // 跳過環境說明、AGENTS.md、developer
        #expect(rows[0].summary == "我把素材組成一支 74 秒直式粗剪： preview.mp4")
        #expect(rows[0].project == "Gate25")
        #expect(rows[0].ago == 1)
        #expect(rows[1].status == "完成" && rows[1].summary == "重點有三個" && rows[1].project == nil)   // 沒有 cwd
        #expect(rows[2].status == "中斷" && rows[2].title == "查看手機聊天內容")   // index 沒有 ⇒ 用第一句話
        #expect(rows[2].summary == nil)
        #expect(CodexSessions.read(root: r.path, home: "/Users/x", now: now, limit: 1).count == 1)
    }

    @Test func homeCwdHasNoProject() throws {
        let a = [line("turn_context", ["cwd": "/Users/x"]), line("event_msg", ["type": "task_started"]), user("hi"),
                 line("event_msg", ["type": "turn_aborted"])]
        let r = try root([(idA, a, now - 30)], index: [])
        defer { try? FileManager.default.removeItem(at: r) }
        let rows = CodexSessions.read(root: r.path, home: "/Users/x", now: now)
        #expect(rows.count == 1 && rows[0].project == nil && rows[0].status == "中斷")
        #expect(rows[0].dict["title"] as? String == "hi" && rows[0].dict["summary"] == nil)
    }

    @Test func bigFileReadsTailAndGoesBackForUserText() throws {
        // 300KB 的工具輸出夾在中間：最後 256KB 裡沒有他打的話 ⇒ 要往前多讀才找得到
        let filler = line("response_item", ["type": "custom_tool_call_output", "output": String(repeating: "x", count: 300_000)])
        let a = [line("event_msg", ["type": "task_started"]), user("把影片剪好"), filler,
                 line("event_msg", ["type": "task_complete", "last_agent_message": "剪好了"])]
        let r = try root([(idA, a, now - 30)], index: [])
        defer { try? FileManager.default.removeItem(at: r) }
        let rows = CodexSessions.read(root: r.path, home: "/Users/x", now: now)
        #expect(rows.first?.doing == "把影片剪好" && rows.first?.summary == "剪好了" && rows.first?.status == "完成")
    }

    @Test func missingRootIsEmpty() {
        #expect(CodexSessions.read(root: "/nonexistent-\(UUID().uuidString)", now: now).isEmpty)
    }

    @Test func clipAndId() {
        #expect(CodexSessions.idFrom("rollout-2026-12-01T18-12-35-\(idA).jsonl") == idA)
        #expect(CodexSessions.clip(String(repeating: "字", count: 70), 60) == String(repeating: "字", count: 60) + "…")
        #expect(CodexSessions.clip("  \n ", 10) == nil)
        #expect(CodexSessions.clip("提交了[這支粗剪](</Users/x/a b.mp4>)和[官網](https://gate25.tw)", 60) == "提交了這支粗剪和官網")
    }
}
