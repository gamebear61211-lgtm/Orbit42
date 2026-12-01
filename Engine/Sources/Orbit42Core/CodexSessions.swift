import Foundation

/// 12-01 Green Boss：戰情面板另開一區「ChatGPT」，看 ChatGPT（Codex CLI）的對話在做什麼，跟 Claude 的卡分開。
/// 資料來源（12-01 實查 codex 0.172.0）：
/// - ~/.codex/session_index.jsonl：一行一筆 {"id","thread_name","updated_at"}（thread_name＝對話標題，同一個 id 後面的蓋前面）
/// - ~/.codex/sessions/年/月/日/rollout-<時間>-<id>.jsonl：一行一個事件 {timestamp,type,payload}
///   event_msg/task_started＝開始一輪、event_msg/task_complete＝做完（payload.last_agent_message＝最後回覆）、
///   turn_context.payload.cwd＝在哪個資料夾、response_item/message role user＝他打的話（環境說明那種「<」開頭的不算）
/// 只讀、不寫；大檔只讀尾巴（對話檔會長到 10MB 以上）
public enum CodexSessions {
    public struct Row: Sendable, Equatable {
        public var id: String
        public var title: String
        public var status: String          // 進行中／完成／中斷
        public var doing: String?          // 最後一句他交辦的話
        public var summary: String?        // 最後一次回覆
        public var project: String?        // 資料夾名稱
        public var ago: Int                // 幾分鐘前有動靜
        public var updated: Date

        public var dict: [String: Any] {
            var d: [String: Any] = ["id": id, "title": title, "status": status, "ago": ago]
            if let doing { d["doing"] = doing }
            if let summary { d["summary"] = summary }
            if let project { d["project"] = project }
            return d
        }
    }

    /// 一個對話檔讀出來的東西（跟時間無關的部分，方便快取）
    struct Parsed: Sendable {
        var open = false               // 最後一次 task_started 之後還沒 task_complete／turn_aborted
        var aborted = false            // 最後結束的那一輪是被中斷的
        var lastUser: String?
        var firstUser: String?
        var summary: String?
        var cwd: String?
    }

    static let liveWindow: TimeInterval = 600          // 10 分鐘沒動靜就不算進行中
    private static let tails = [256 << 10, 2 << 20, 8 << 20]

    /// 最近 `window` 內有動靜的對話，新的在前、最多 `limit` 個
    public static func read(root: String = NSHomeDirectory() + "/.codex", home: String = NSHomeDirectory(), now: Date = Date(),
                            window: TimeInterval = 12 * 3600, limit: Int = 6) -> [Row] {
        let fm = FileManager.default
        var files: [(path: String, id: String, info: FileStat.Info)] = []
        // 對話檔放在「開始那天」的資料夾：一直開著的對話可能在前幾天 ⇒ 看最近 7 天的資料夾（只列檔名＋lstat，不讀內容）
        let cal = Calendar.current
        var seenDirs = Set<String>()
        for back in 0..<7 {
            guard let day = cal.date(byAdding: .day, value: -back, to: now) else { continue }
            let c = cal.dateComponents([.year, .month, .day], from: day)
            let dir = String(format: "%@/sessions/%04d/%02d/%02d", root, c.year ?? 0, c.month ?? 0, c.day ?? 0)
            guard seenDirs.insert(dir).inserted, let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for n in names where n.hasPrefix("rollout-") && n.hasSuffix(".jsonl") {
                let p = dir + "/" + n
                guard let st = FileStat.lstat(p), st.isRegular, now.timeIntervalSince(st.date) <= window else { continue }
                files.append((p, idFrom(n), st))
            }
        }
        files.sort { $0.info.mtime > $1.info.mtime }
        let titles = indexTitles(root + "/session_index.jsonl")
        return files.prefix(limit).map { f in
            let p = parsed(f.path, f.info)
            let fresh = now.timeIntervalSince(f.info.date) < liveWindow
            let status = p.open ? (fresh ? "進行中" : "中斷") : p.aborted ? "中斷" : "完成"
            let title = titles[f.id].flatMap { clip($0, 40) } ?? p.firstUser.flatMap { clip($0, 40) } ?? "（沒有標題）"
            var project: String?
            if let c = p.cwd, !c.isEmpty, c != home, c != home + "/" { project = URL(fileURLWithPath: c).lastPathComponent }
            return Row(id: f.id, title: title, status: status, doing: p.lastUser.flatMap { clip($0, 60) },
                       summary: p.summary.flatMap { clip($0, 120) }, project: project,
                       ago: max(0, Int(now.timeIntervalSince(f.info.date) / 60)), updated: f.info.date)
        }
    }

    // MARK: 快取（推給網頁很頻繁 ⇒ 10 秒內直接給上一次的結果；檔沒變就不重讀）

    nonisolated(unsafe) private static var last: (at: Date, rows: [[String: Any]])?
    nonisolated(unsafe) private static var fileCache: [String: (stamp: String, parsed: Parsed)] = [:]
    private static let lock = NSLock()          // 管 last
    private static let fileLock = NSLock()      // 管 fileCache（測試會平行呼叫 read）

    /// 給 App 用：10 秒內重複叫只回快取
    public static func cached(now: Date = Date()) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        if let l = last, now.timeIntervalSince(l.at) < 10, now >= l.at { return l.rows }
        let rows = read(now: now).map(\.dict)
        last = (now, rows)
        return rows
    }

    private static func parsed(_ path: String, _ info: FileStat.Info) -> Parsed {
        fileLock.lock()
        let hit = fileCache[path]
        fileLock.unlock()
        if let c = hit, c.stamp == info.stamp { return c.parsed }
        var p = Parsed()
        for t in tails {
            p = parse(tail(path, max: t, size: info.size))
            if p.lastUser != nil || info.size <= t { break }     // 尾巴裡沒有他打的話（中間全是工具輸出）⇒ 往前多讀一些
        }
        fileLock.lock()
        if fileCache.count > 64 { fileCache.removeAll() }
        fileCache[path] = (info.stamp, p)
        fileLock.unlock()
        return p
    }

    /// 讀檔案最後 `max` 位元組，切成完整的行（不是從頭讀就丟掉第一行半截）
    static func tail(_ path: String, max: Int, size: Int) -> [Data] {
        guard let h = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? h.close() }
        let off = size > max ? size - max : 0
        do { try h.seek(toOffset: UInt64(off)) } catch { return [] }
        guard let d = try? h.readToEnd() else { return [] }
        var lines = d.split(separator: 0x0A, omittingEmptySubsequences: true).map { Data($0) }
        if off > 0, !lines.isEmpty { lines.removeFirst() }
        return lines
    }

    static func parse(_ lines: [Data]) -> Parsed {
        var p = Parsed()
        let keys = ["\"task_started\"", "\"task_complete\"", "\"turn_aborted\"", "\"turn_context\"", "\"session_meta\"", "\"user\""].map { Data($0.utf8) }
        for line in lines {
            // 先用字串篩：大部分行是工具輸出、推理，不用解 JSON
            guard keys.contains(where: { line.range(of: $0) != nil }),
                  let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let type = o["type"] as? String, let pl = o["payload"] as? [String: Any] else { continue }
            switch type {
            case "event_msg":
                switch pl["type"] as? String {
                case "task_started": p.open = true
                case "task_complete":
                    p.open = false; p.aborted = false
                    if let m = pl["last_agent_message"] as? String, !m.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { p.summary = m }
                case "turn_aborted": p.open = false; p.aborted = true
                default: break
                }
            case "turn_context", "session_meta":
                if let c = pl["cwd"] as? String, !c.isEmpty { p.cwd = c }
            case "response_item":
                guard pl["type"] as? String == "message", pl["role"] as? String == "user",
                      let content = pl["content"] as? [[String: Any]] else { continue }
                for c in content {
                    guard let t = c["text"] as? String, isRealUserText(t) else { continue }
                    if p.firstUser == nil { p.firstUser = t }
                    p.lastUser = t
                    break
                }
            default: break
            }
        }
        return p
    }

    /// 他自己打的話（不是 codex 自己塞進去的環境說明、AGENTS.md、指示）
    static func isRealUserText(_ t: String) -> Bool {
        let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty || s.hasPrefix("<") || s.hasPrefix("# AGENTS.md") { return false }
        return true
    }

    /// session_index.jsonl：id → 標題（後面的蓋前面）
    static func indexTitles(_ path: String) -> [String: String] {
        guard let st = FileStat.lstat(path) else { return [:] }
        var out: [String: String] = [:]
        for line in tail(path, max: 512 << 10, size: st.size) {
            guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let id = o["id"] as? String, let n = o["thread_name"] as? String,
                  !n.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            out[id] = n
        }
        return out
    }

    /// rollout-2026-12-01T18-12-35-01a23117-8905-74a0-b649-c85aafb972be.jsonl ⇒ 最後 36 個字是對話 id
    static func idFrom(_ name: String) -> String {
        let base = String(name.dropLast(".jsonl".count))
        return base.count >= 36 ? String(base.suffix(36)) : base
    }

    /// 一行白話：拿掉 Markdown 的連結網址、粗體／程式碼記號，換行併成空白，太長加「…」
    static func clip(_ s: String, _ n: Int) -> String? {
        // [字](<路徑>)、[字](網址) ⇒ 只留「字」（回覆常附本機檔案連結，面板上只看得到一長串路徑）
        let unlinked = s.replacingOccurrences(of: #"\[([^\]]+)\]\(<[^>]*>\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\[([^\]]+)\]\([^)\s]*\)"#, with: "$1", options: .regularExpression)
        let flat = unlinked.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !flat.isEmpty else { return nil }
        return flat.count > n ? String(flat.prefix(n)) + "…" : flat
    }
}
