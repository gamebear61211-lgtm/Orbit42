import Foundation

/// 11-29 Keng「加 orbit 指令，讓 AI 能替我開衛星」：`orbit sat new <大腦> [--cwd 資料夾] [--name 名字]`
/// 指令把請求寫成 sat-requests/<id>.json；Orbit42 每秒看一次、照「＋ 新衛星」那條路開，開好寫 <id>.done 回報。
/// 跟按「＋ 新衛星」一樣的權限（各家官方 CLI、最高權限模式），本機任何程式本來就能自己跑那些 CLI，所以沒有多開權限。
public struct SatRequest: Codable, Equatable, Sendable {
    public var v = 1
    public var id: String
    public var brain: String          // claude／codex／gemini（App 內部代號）
    public var cwd: String?
    public var name: String?
    public var at: Date
    /// 12-11 T1211204145：--fg 開「前景」Claude 衛星（Orbit42 直接開 claude，不走 claude --bg）。
    /// 舊版 App 不認得這欄會照舊開背景；沒帶（nil）＝背景（11-24 學長的設計不動）
    public var fg: Bool?

    public init(id: String = UUID().uuidString.prefix(8).lowercased(), brain: String, cwd: String? = nil, name: String? = nil, at: Date = Date(), fg: Bool? = nil) {
        self.id = id; self.brain = brain; self.cwd = cwd; self.name = name; self.at = at; self.fg = fg
    }

    /// 測試：ORBIT_SATREQ_DIR 換資料夾（螢幕外測試的 App 才不會搶走真的 Orbit42 的請求）
    public static var dir: URL {
        if let d = ProcessInfo.processInfo.environment["ORBIT_SATREQ_DIR"] { return URL(fileURLWithPath: d, isDirectory: true) }
        return Paths.supportDir.appendingPathComponent("sat-requests", isDirectory: true)
    }

    /// 使用者打的名字 ⇒ App 內部代號（打 Gemini 也算 Antigravity）
    public static func brain(_ s: String) -> String? {
        switch s.lowercased() {
        case "claude": return "claude"
        case "chatgpt", "codex", "gpt", "openai": return "codex"
        case "antigravity", "agy", "gemini", "google": return "gemini"
        case "grok", "xai", "x.ai": return "grok"          // 12-02 T1202131111
        default: return nil
        }
    }
    /// 名字只留一行、去掉引號，最多 40 字（會拼進 claude -n '…'）
    public static func cleanName(_ s: String?) -> String? {
        guard let s else { return nil }
        let t = s.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\"", with: "")
            .components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : String(t.prefix(40))
    }

    /// 指令端：寫請求（先寫暫存再改名，App 不會讀到一半）
    public func write() throws {
        try FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        let tmp = Self.dir.appendingPathComponent(".\(id).tmp")
        try e.encode(self).write(to: tmp)
        try FileManager.default.moveItem(at: tmp, to: Self.dir.appendingPathComponent("\(id).json"))
    }

    /// App 端：拿走所有請求（讀完就刪；超過 60 秒的當作過期丟掉，免得 App 沒開時排的請求之後一次開一堆）
    public static func takeAll(now: Date = Date()) -> [SatRequest] {
        let fm = FileManager.default
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        var out: [SatRequest] = []
        for u in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where u.pathExtension == "json" {
            let data = try? Data(contentsOf: u)
            try? fm.removeItem(at: u)
            guard let data, let r = try? d.decode(SatRequest.self, from: data), r.v == 1, abs(now.timeIntervalSince(r.at)) < 60 else { continue }
            out.append(r)
        }
        return out.sorted { $0.at < $1.at }
    }
    /// App 端：回報結果（指令端等這個檔）
    public static func reply(_ id: String, ok: Bool, message: String) {
        let o: [String: Any] = ["ok": ok, "message": message]
        if let d = try? JSONSerialization.data(withJSONObject: o) { try? d.write(to: dir.appendingPathComponent("\(id).done"), options: .atomic) }
    }
    /// 指令端：等 App 回報（最多 timeout 秒）；沒等到回 nil，並把還沒被拿走的請求收回
    public static func waitReply(_ id: String, timeout: Double = 8) -> (ok: Bool, message: String)? {
        let done = dir.appendingPathComponent("\(id).done"), req = dir.appendingPathComponent("\(id).json")
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if let d = try? Data(contentsOf: done), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                try? FileManager.default.removeItem(at: done)
                return (o["ok"] as? Bool ?? false, o["message"] as? String ?? "")
            }
            usleep(200_000)
        }
        try? FileManager.default.removeItem(at: req)
        return nil
    }
}

/// 12-11 T1211204145：Claude 衛星開前景還是背景。
/// 背景（claude --bg ＋ attach）：Orbit42 重開／更新／當掉只關檢視，session 照跑（11-24 學長的設計，預設）。
/// 前景（直接開 claude）：碰得到鑰匙圈、DNS、xcodebuild、模擬器、launchctl、能點別的 App（Logic）；
/// 代價是 Orbit42 一重開就跟著關（重開後用 --resume 接回同一段對話，但跑到一半的工作會斷）。
public enum SatMode: String, Sendable {
    case foreground = "fg", background = "bg"
    /// 要不要走背景：只有 Claude 有背景模式；測試（螢幕外）一律直接開；要了前景就直接開
    public static func of(brain: String, fg: Bool, backgroundAvailable: Bool) -> SatMode {
        brain == "claude" && backgroundAvailable && !fg ? .background : .foreground
    }
    /// 衛星面板／回報用的字
    public var label: String { self == .foreground ? "前景（Orbit42 重開會跟著關，重開後接回同一段對話）" : "背景 session（關掉只關檢視）" }
    /// 看板「開在哪」：背景 session 由 kind 判斷；Orbit42 視窗裡的互動 session＝前景衛星
    public static func whereLabel(kind: String?, host: String?) -> String? {
        if kind == "bg" { return "背景" }
        if kind == "board" { return "Orbit42" }
        guard let host else { return nil }
        return host == "Orbit42" ? "Orbit42 前景" : host
    }
}
