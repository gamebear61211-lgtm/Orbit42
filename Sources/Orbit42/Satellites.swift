import Foundation
import Orbit42Core

/// Which AI runs inside a satellite. Each brain is the vendor's own official CLI agent,
/// so login, tools and updates stay theirs (S2 turns this into a full adapter: status, resume, usage).
enum Brain: String, CaseIterable, Sendable {
    case claude, codex, gemini, grok
    var label: String { ["claude": "Claude", "codex": "ChatGPT", "gemini": "Antigravity", "grok": "Grok"][rawValue]! }
    /// T1129212158 #5：重開紀錄裡舊名字的預設衛星名（「Gemini 1」「Codex 2」）⇒ 換成現在畫面上的叫法（「Antigravity 1」）。
    /// 只換「舊家名」或「舊家名＋空白＋編號」；自己取的名字（例如「Gemini 研究」）不動
    func currentName(_ saved: String) -> String {
        let old: [String] = switch self { case .gemini: ["Gemini"]; case .codex: ["Codex"]; case .claude, .grok: [] }
        for o in old {
            if saved == o { return label }
            if saved.hasPrefix(o + " "), Int(saved.dropFirst(o.count + 1)) != nil { return label + saved.dropFirst(o.count) }
        }
        return saved
    }
    /// 11-23 Keng：所有 AI 都用最高權限開（跟他的 `ccc` = claude --dangerously-skip-permissions 一樣）
    /// 11-29 Keng：畫面一律叫 Antigravity（rawValue 還是 gemini，舊的重開紀錄才對得上）
    /// Gemini 走 Antigravity CLI（2026-05 起取代 Gemini CLI，`agy --help` 確認有同名參數）；Codex 用它的全自動參數（本機還沒裝，未實測）
    var command: String {
        // 11-23 Keng「衛星終端機只要 Context」：球體已經顯示額度／溫度／風扇 ⇒ 這個衛星關掉 flightdeck 面板（狀態列腳本看 TERM_PROGRAM=Orbit42 只畫 Context）
        // 12-06 Keng（阿陞筆電流量表沒出來）：使用者自己沒設 Claude 狀態列 ⇒ 一起掛 Orbit42 的（存額度、context 給球體；StatusLineSave.swift）
        ["claude": "claude --dangerously-skip-permissions --settings '" + StatusLineSave.claudeSettingsJSON(claudeDir: StatusLineSave.defaultClaudeDir, orbitPath: StatusLineSave.orbitPath).replacingOccurrences(of: "'", with: "'\\''") + "'",
         "gemini": "agy --dangerously-skip-permissions" + BrainQuota.agySettingsFlag,     // 11-29：掛狀態列腳本記額度（只對這顆衛星有效）
         "codex": "codex --dangerously-bypass-approvals-and-sandbox",
         // 12-02 T1202131111：xAI 官方 Grok Build（grok），--always-approve＝全自動（`grok --help`）
         "grok": "grok --always-approve"][rawValue]!
    }
}

/// One AI worker on the sphere: a terminal (PTY) plus what it is running.
final class Satellite: @unchecked Sendable {
    let id: String
    var name: String
    let brain: Brain
    let cwd: String
    var command: String
    let attachedJob: String?          // background Claude session we attached to (not started by Orbit42)
    var foreground = false            // 12-11 T1211204145：orbit sat new claude --fg 開的前景 Claude 衛星（重開照樣開前景）
    var pty: Pty?
    var exited: Int32?
    var lastOutput = Date.distantPast
    // 11-29 S2（Antigravity／ChatGPT）：對話 id（重開接回用）、上次按鍵後有沒有真的忙過、戰情列上一次的狀態
    var conv: String?
    var convCheckedAt = Date.distantPast
    var workedKey: Date?
    var shownStatus: String?
    var hint: Bool?                   // 畫面提示列說它在工作（nil＝看不出來）
    var hintAt = Date.distantPast
    var startedAt = Date.distantPast
    var fallback: String?             // 接回對話的指令一開就結束 ⇒ 改用這個重開一次（新的對話）
    private(set) var scrollback = Data()     // replayed when the terminal panel is reopened
    private(set) var total = 0               // 11-23 iPhone App：開始到現在一共輸出幾個位元組（手機照這個位置續讀）
    private let lock = NSLock()
    // 11-24 Keng「手機在看時用手機大小，離開就恢復 Mac 大小」：同一個背景 session 只有一個畫面大小（兩個檢視會互相改），
    // 所以手機在看（5 秒內有來拿畫面）時把 pty 改成手機的行列數；Mac 視窗這段時間的改大小只記下來，手機離開才套回去
    var macSize: (cols: Int, rows: Int)?
    var phoneUntil: Date?
    var phoneActive: Bool { (phoneUntil ?? .distantPast) > Date() }
    /// Mac 這邊的終端機量到的大小
    func localResize(cols: Int, rows: Int) {
        macSize = (cols, rows)
        if !phoneActive { pty?.resize(cols: cols, rows: rows) }
    }
    /// 手機來拿畫面時附上自己的行列數。回傳要改成的大小（不用改回 nil）；真正改 pty 由 Host 做（要先通知 Mac 網頁換格子）
    func phoneView(cols: Int, rows: Int) -> (cols: Int, rows: Int)? {
        guard let p = pty, cols >= 20, rows >= 5 else { return nil }
        if !phoneActive, macSize == nil { macSize = p.size }
        phoneUntil = Date().addingTimeInterval(5)
        return (p.size.cols != cols || p.size.rows != rows) ? (cols, rows) : nil
    }
    /// 手機離開（5 秒沒來）：回傳要套回的 Mac 大小（不用改回 nil）
    func phoneCheck() -> (cols: Int, rows: Int)? {
        guard let u = phoneUntil, u <= Date() else { return nil }
        phoneUntil = nil
        if let m = macSize, let p = pty, p.size.cols != m.cols || p.size.rows != m.rows { return m }
        return nil
    }
    /// 11-24 3:48 錄影：切大小後 Mac 衛星錯位、輸入框不見 ⇒ 換完格子 0.4 秒後再推一次（少一行再改回），讓程式用對的格子整頁重畫
    func nudge() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let p = self?.pty else { return }
            let s = p.size; p.resize(cols: s.cols, rows: max(2, s.rows - 1))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { p.resize(cols: s.cols, rows: s.rows) }
        }
    }

    init(id: String, name: String, brain: Brain, cwd: String, command: String, attachedJob: String? = nil) {
        self.id = id; self.name = name; self.brain = brain; self.cwd = cwd; self.command = command; self.attachedJob = attachedJob
        Telemetry.opened(brain)   // 11-29 匿名使用統計：只記「開了一顆哪一家」（Telemetry.swift）
    }

    func append(_ d: Data) {
        lock.lock(); defer { lock.unlock() }
        scrollback.append(d)
        total += d.count
        let cap = 2 * 1024 * 1024
        if scrollback.count > cap { scrollback.removeFirst(scrollback.count - cap) }
        lastOutput = Date()
    }
    func snapshot() -> Data { lock.lock(); defer { lock.unlock() }; return scrollback }

    /// iPhone App：從第 from 個位元組起的輸出（太舊已經丟掉就從還留著的最前面；一次最多 256 KB，取最新的）
    func remote(from: Int) -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        let start = total - scrollback.count
        var f = max(from, start)
        if total - f > 256 * 1024 { f = total - 256 * 1024 }
        let chunk = f >= total ? Data() : scrollback.suffix(total - f)
        var o: [String: Any] = ["total": total, "from": f, "data": chunk.base64EncodedString()]
        if let s = pty?.size { o["cols"] = s.cols; o["rows"] = s.rows }
        return o
    }

    var json: [String: Any] {
        let state = exited != nil ? "exited" : pty == nil ? "idle" : Date().timeIntervalSince(lastOutput) < 3 ? "busy" : "open"
        var o: [String: Any] = ["id": id, "name": name, "brain": brain.rawValue, "brainLabel": brain.label, "cwd": cwd, "state": state]
        if let j = attachedJob { o["job"] = j }
        if brain == .claude { o["mode"] = (attachedJob == nil ? SatMode.foreground : SatMode.background).rawValue }
        if let e = exited { o["exit"] = e }
        return o
    }
}

/// Background Claude sessions that can be pulled in as satellites (`claude attach <job>`).
enum BackgroundSessions {
    static func list() -> [[String: Any]] {
        let fm = FileManager.default, dir = NSHomeDirectory() + "/.claude/sessions"
        let recs = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".json") }.compactMap { f -> SessionRecord? in
            guard let d = fm.contents(atPath: dir + "/" + f), let r = SessionRecord.decode(d), kill(r.pid, 0) == 0 else { return nil }
            return r
        }
        return recs.filter { $0.kind == "bg" && $0.jobId != nil && ($0.name ?? "").isEmpty == false && $0.name != String($0.sessionId.prefix(8)) }
            .map { ["job": $0.jobId!, "name": $0.name ?? $0.jobId!, "cwd": $0.cwd, "status": $0.status ?? "?"] }
    }
}
