import AppKit
import WebKit
import Orbit42App
import Orbit42Core

@MainActor
final class Host: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    // 11-23 Keng「衛星終端機只能開一個視窗，要能開多個、重疊、移動」：
    // 每顆衛星自己一個網頁視圖（index.html?term=1&sat=<id>），各自裝在自己的小視窗裡
    private(set) var views: [String: DropWebView] = [:]
    /// 11-26 Keng「版面嚴重變形、調不回來」：沒視窗先接上的背景 session（固定 110×36、網頁標成 headless 不再量欄數）
    /// ⇒ 衛星視窗真的顯示出來時要叫網頁照視窗重新量一次（wakeIfHeadless）
    private(set) var headless: Set<String> = []
    /// 測試用（HeadlessWakeTest.swift）：照背景 session 沒視窗先接上那條路，把這顆標成 headless
    func testMakeHeadless(_ id: String) {
        guard let v = views[id] else { return }
        sats[id]?.localResize(cols: 110, rows: 36)
        Self.call(v, "window.orbitHeadless", [id, 110, 36]); headless.insert(id)
    }
    func wakeIfHeadless(_ id: String) {
        guard headless.remove(id) != nil, let v = views[id] else { return }
        Self.call(v, "window.orbitOpened", [id])      // openTerm → 等大小穩定 → headless=false → 照視窗量（已開過的程式不會再開一次）
        print("wake headless \(id)"); fflush(stdout)
    }
    private let files: WebFiles? = Host.webDir.map { WebFiles(root: $0) }
    private var sats: [String: Satellite] = [:]
    private var order: [String] = []
    private var counter: [Brain: Int] = [:]
    private var pending: [String: Data] = [:]
    private let pendLock = NSLock()
    nonisolated(unsafe) private var flushQueued = false      // pendLock 保護
    private var tick: Timer?
    var theme = "dark"
    var onOpen: (String) -> Void = { _ in }          // 打開這顆衛星的小視窗（已經開著就叫到最上面）
    var onHide: (String) -> Void = { _ in }          // 收起這顆衛星的小視窗
    var onRemoved: (String) -> Void = { _ in }       // 衛星結束：關掉它的小視窗
    var onToast: (String) -> Void = { _ in }         // 球體播報一句話（T1130012940：點到已結束的 session）
    var onBusy: (String, Bool) -> Void = { _, _ in } // 衛星有沒有在工作（小視窗呼吸光）
    private var testView: WKWebView?                 // 測試 hooks 只作用在第一個打開的衛星

    /// 拖檔案進來：路徑打進那顆衛星（跟手打一樣）
    func type(_ id: String, _ text: String) {
        guard let d = text.data(using: .utf8) else { return }
        input(id, d)
    }
    /// 使用者（或拖檔、手機）送進這顆衛星的位元組；答案卡正在打字的那一下先扣住，打完再補，不會混在一起
    private var held: [String: Data] = [:], lastKey: [String: Date] = [:]
    @discardableResult
    private func input(_ id: String, _ d: Data) -> Bool {
        guard let p = sats[id]?.pty else { return false }
        // 滑鼠移動、焦點、終端機自動回覆不算按鍵
        let s = String(decoding: d.prefix(4), as: UTF8.self)
        if !["\u{1B}[<", "\u{1B}[I", "\u{1B}[O", "\u{1B}[?", "\u{1B}[>", "\u{1B}]", "\u{1B}P"].contains(where: { s.hasPrefix($0) }) { lastKey[id] = Date() }
        if held[id] != nil { held[id]!.append(d) } else { p.write(d) }
        return true
    }
    /// 12-18 並排版面底部輸入框：把一行字打進這顆衛星再按 Enter（分兩次送，Claude Code 才不會把 Enter 當成貼上的一部分）
    @discardableResult
    func sendLine(_ id: String, _ text: String) -> Bool {
        guard input(id, Data(text.utf8)) else { return false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in MainActor.assumeIsolated { _ = self?.input(id, Data("\r".utf8)) } }
        return true
    }
    /// 答案卡打進終端機（TermAnswer）。剛好一顆衛星現在就是這個 session 才做
    func typeAnswer(_ sid: String, _ text: String, command: Bool = false, still: @escaping @MainActor () -> Bool, done: @escaping @MainActor (TermAnswer.Outcome) -> Void) -> Bool {
        let hits = sats.values.filter { $0.exited == nil && $0.pty != nil && $0.brain == .claude && views[$0.id] != nil && sessionRecord($0)?.sessionId == sid }
        guard hits.count == 1, let s = hits.first, let pty = s.pty, let v = views[s.id], held[s.id] == nil else { return false }
        let id = s.id, start = Self.transcripts(sid)
        held[id] = Data()
        var wrote = false
        let name = sessionRecord(s)?.name ?? ""
        let io = TermAnswer.IO(
            target: { [weak self] in
                guard let self, let r = self.sessionRecord(s), s.pty === pty else { return nil }
                let n = NicknameStore.liveSessions().filter { $0.name == r.name }.count
                return TermAnswer.Target(sid: r.sessionId, name: r.name ?? "", idle: r.status == "idle", unique: n == 1 && r.name?.isEmpty == false)
            },
            screen: {
                guard let j = try? await v.evaluateJavaScript("window.orbitScreen ? window.orbitScreen(\"\(id)\") : null") as? String else { return nil }
                return try? JSONDecoder().decode(TermAnswer.Screen.self, from: Data(j.utf8))
            },
            mark: { still() && (command || TypedMark.put(sid: sid, text: text)) },
            write: { wrote = true; pty.write($0) },
            typing: { [weak self] in self?.lastKey[id].map { Date().timeIntervalSince($0) < 5 } ?? false },
            added: {
                guard !start.isEmpty else { return nil }
                var out = Data()
                for (f, n) in Self.transcripts(sid) where n > (start[f] ?? 0) {
                    guard let h = FileHandle(forReadingAtPath: f) else { continue }
                    try? h.seek(toOffset: start[f] ?? 0); out.append(h.readDataToEndOfFile()); out.append(0x0A); try? h.close()
                }
                return out
            },
            wait: { try? await Task.sleep(for: .seconds($0)) })
        Task { @MainActor in
            let out = await TermAnswer.send(text, to: sid, command: command, io: io)
            var safe = !wrote           // 一個字都沒寫＝跟平常一樣，原樣補回
            if wrote, let now = await io.screen() { safe = TermAnswer.plain(now, name: name) }
            let (r, rest) = TermAnswer.settle(out, held: self.held[id] ?? Data(), safe: safe)
            self.held[id] = nil
            if !rest.isEmpty { pty.write(rest) }
            print("answer \(id) → \(r)"); fflush(stdout)
            done(r)
        }
        return true
    }
    /// 自動 /clear（HandoverClear）：有衛星就打；背景 session 沒衛星就悄悄接上（不開視窗），下一次再打
    func typeClear(_ sid: String, still: @escaping @MainActor () -> Bool, done: @escaping @MainActor (TermAnswer.Outcome) -> Void) -> Bool {
        if typeAnswer(sid, "/clear", command: true, still: still, done: done) { return true }
        if sats.values.contains(where: { $0.exited == nil && $0.pty != nil && sessionRecord($0)?.sessionId == sid }) { done(.notStarted("它的終端機現在不能打字")); return true }
        guard let r = NicknameStore.liveSessions().first(where: { $0.sessionId == sid }), let job = r.jobId, !recentlyClosed(job) else { return false }
        if let s = sats.values.first(where: { $0.attachedJob == job }) {
            if s.exited != nil { start(s, cols: 100, rows: 30) }          // 檢視斷掉了（session 還在）⇒ 重新接上
        } else {
            let s = Satellite(id: "bg-" + job, name: r.name ?? job, brain: .claude, cwd: r.cwd, command: "claude attach \(job)", attachedJob: job)
            add(s)
            let v = view(for: s.id)
            // 沒有視窗的網頁不會跑 requestAnimationFrame、不會自己來開 ⇒ 這裡先開，之後點開視窗會照平常重新量
            start(s, cols: 110, rows: 36)
            Task { @MainActor [weak self, weak s] in
                try? await Task.sleep(for: .seconds(4))
                guard let s, self?.sats[s.id] === s else { return }
                Self.call(v, "window.orbitHeadless", [s.id, 110, 36])
                self?.headless.insert(s.id)
                Self.call(v, "window.orbitReplay", [s.id, s.snapshot().base64EncodedString()])
            }
        }
        done(.notStarted("正在接上它的終端機"))
        return true
    }
    /// 這個 session 的對話紀錄檔 → 現在多大
    private static func transcripts(_ sid: String) -> [String: UInt64] {
        let fm = FileManager.default, root = NSHomeDirectory() + "/.claude/projects"
        var out: [String: UInt64] = [:]
        for d in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
            let f = "\(root)/\(d)/\(sid).jsonl"
            if let n = (try? fm.attributesOfItem(atPath: f)[.size]) as? NSNumber { out[f] = n.uint64Value }
        }
        return out
    }
    /// 11-23 Keng「叉叉關閉連背景 session 都要能被我關掉」⇒ 拉進來看的背景 session 也用官方 `claude stop <job>` 停掉（對話保留，之後可以 claude attach 接回來）
    func end(_ id: String) {
        guard let s = sats[id] else { onRemoved(id); return }
        wrapping.remove(id)
        s.pty?.hangup(); sats[id] = nil; order.removeAll { $0 == id }; views[id] = nil
        if let job = s.attachedJob { closedJobs[job] = Date(); Self.stopBackground(job) }
        onRemoved(id); pushSats()
    }
    /// 背景跑，不卡畫面；結果印在 log（ORBIT_TEST_STOP_CMD／ORBIT_TEST_RM_CMD 測試時換掉指令，不碰真的 session）
    /// 11-24 Keng「叉叉就是要真正關閉這個 session」（06:06 錄影：關掉後戰情列表還留著「Claude 1 · 待命」，一點又被叫醒）
    /// ⇒ 停掉之後再 `claude rm`：從背景 session 清單拿掉，之後點不回來（對話紀錄照樣留著，claude --resume 找得到）
    nonisolated static func stopBackground(_ job: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        let env = ProcessInfo.processInfo.environment
        let stop = env["ORBIT_TEST_STOP_CMD"] ?? "claude stop", rm = env["ORBIT_TEST_RM_CMD"] ?? "claude rm"
        p.arguments = ["-l", "-c", "\(stop) \"$1\"; s=$?; \(rm) \"$1\"; echo \"stop=$s rm=$?\"", "orbit-stop", job]
        var pe = env; ShellEnv.apply(&pe); p.environment = pe
        let out = Pipe(); p.standardOutput = out; p.standardError = out
        p.terminationHandler = { _ in
            let s = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            print("stop background \(job): \(s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " | "))"); fflush(stdout)
        }
        do { try p.run() } catch { print("stop background \(job) failed: \(error)"); fflush(stdout) }
    }

    // MARK: 11-24 Keng「按叉叉＝收工：先確認要不要 commit＋push，不用就進入 clear，然後真正關閉；中間灰鈕才是收起」
    /// 剛關掉的背景 job：戰情列表最多 10 秒才更新，這段時間點到那一列不要又 attach 把它叫醒
    private var closedJobs: [String: Date] = [:]
    func recentlyClosed(_ job: String) -> Bool { closedJobs[job].map { Date().timeIntervalSince($0) < 90 } ?? false }
    /// 正在收工（等它 commit＋push）的衛星
    private(set) var wrapping: Set<String> = []
    /// 裡面跑的是 Claude（自己開的或拉進來看的背景 session），才有 commit＋push／clear 這套收工
    func isClaude(_ id: String) -> Bool { guard let s = sats[id] else { return false }; return s.brain == .claude && s.command.hasPrefix("claude") }
    static let wrapUpPrompt = "收工（Orbit42 叉叉關閉）：把這個 session 改過、還沒 commit 的東西 commit，有遠端就 push（照收工規矩：先掃客戶關鍵字，技術性禁推的 repo 只 commit 不推）。沒有東西要收就回「沒有要收的」。不要問我問題；真的卡住就回一行「收工卡住：原因」。做完 Orbit42 會自動 /clear 並關掉這個 session。"

    /// 收工：commit＝true 先打收工指令、等它做完（忙→閒），再 /clear → 停掉並從清單拿掉；commit＝false 直接 /clear → 關閉
    /// 有狀況（指令沒送出去、它說收工卡住）就不關，回呼 onProblem 讓使用者決定
    func wrapUp(_ id: String, commit: Bool, onProblem: @escaping @MainActor (String) -> Void) {
        guard let s = sats[id], s.pty != nil, s.exited == nil, isClaude(id) else { end(id); return }
        wrapping.insert(id)
        guard commit else { clearThenEnd(id); return }
        OrbitWindow.shared.autoOpen { onOpen(id) }     // 讓你看得到它在收工（程式自己叫出來的，T1130004147）
        submit(id, Self.wrapUpPrompt)
        let t0 = Date()
        var seenBusy = false, lastBusy = Date.distantPast
        func tick() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in MainActor.assumeIsolated {
                guard let self, let s = self.sats[id], self.wrapping.contains(id) else { return }
                if s.exited != nil { self.end(id); return }
                let rec = self.sessionRecord(s), st = self.testStatus ?? rec?.status
                if st == "busy" { seenBusy = true; lastBusy = Date() }
                if seenBusy, st != "busy", Date().timeIntervalSince(lastBusy) >= 3 {
                    // 看它最後一句回覆（對話紀錄，不看終端機畫面：畫面上也有收工指令本身，裡面就有「收工卡住」四個字）
                    if Self.lastReply(rec?.sessionId).contains("收工卡住") {
                        self.wrapping.remove(id); onProblem("它說收工卡住了，視窗先留著，看一下它寫的原因。")
                    } else { self.clearThenEnd(id) }
                    return
                }
                if !seenBusy, Date().timeIntervalSince(t0) > 25 {
                    self.wrapping.remove(id); onProblem("收工指令好像沒送進去（25 秒都沒開始做），視窗先留著。")
                    return
                }
                tick()
            } }
        }
        tick()
    }
    /// 打一行字再按 Enter（分兩次送：一次送整串會被當成貼上，Enter 要另外按）
    private func submit(_ id: String, _ text: String) {
        type(id, text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in MainActor.assumeIsolated { self?.type(id, "\r") } }
    }
    private func clearThenEnd(_ id: String) {
        print("wrap-up \(id): /clear → end"); fflush(stdout)
        submit(id, "/clear")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in MainActor.assumeIsolated { self?.end(id) } }
    }
    /// 這顆衛星裡 Claude 的狀態（~/.claude/sessions/<pid>.json 的 busy／idle）；背景 session 用 job 對，自己開的用程序對
    /// 測試：ORBIT_TEST_STATUS_FILE＝檔案路徑，內容就是狀態
    private var testStatus: String? {
        ProcessInfo.processInfo.environment["ORBIT_TEST_STATUS_FILE"].flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var sidCache: [String: (String, Date)] = [:]
    /// 這顆衛星的 Claude session id（球上的行星用它認）；讀檔要時間 ⇒ 記 20 秒
    func sessionId(_ id: String) -> String? {
        if let t = ProcessInfo.processInfo.environment["ORBIT_TEST_SID"] { return t }
        if let c = sidCache[id], Date().timeIntervalSince(c.1) < 20 { return c.0 }
        guard let s = sats[id], let r = sessionRecord(s) else { return nil }
        sidCache[id] = (r.sessionId, Date()); return r.sessionId
    }
    private func sessionRecord(_ s: Satellite) -> SessionRecord? {
        let fm = FileManager.default, dir = NSHomeDirectory() + "/.claude/sessions", pid = s.pty?.pid
        for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".json") {
            guard let d = fm.contents(atPath: dir + "/" + f), let r = SessionRecord.decode(d), kill(r.pid, 0) == 0 else { continue }
            if let j = s.attachedJob { if r.jobId == j { return r } }
            else if let pid, r.pid == pid || Self.parent(of: r.pid) == pid { return r }
        }
        return nil
    }
    /// 這個 session 最後一句文字回覆（~/.claude/projects/*/<sid>.jsonl；session 換目錄做事時紀錄會跟著搬 ⇒ 找最新的那份）
    /// 測試：ORBIT_TEST_LAST_REPLY＝直接當成回覆
    nonisolated static func lastReply(_ sid: String?) -> String {
        if let t = ProcessInfo.processInfo.environment["ORBIT_TEST_LAST_REPLY"] { return t }
        guard let sid else { return "" }
        let fm = FileManager.default, root = NSHomeDirectory() + "/.claude/projects"
        let files = ((try? fm.contentsOfDirectory(atPath: root)) ?? []).map { "\(root)/\($0)/\(sid).jsonl" }.filter { fm.fileExists(atPath: $0) }
        guard let f = files.max(by: { ((try? fm.attributesOfItem(atPath: $0)[.modificationDate]) as? Date ?? .distantPast) < ((try? fm.attributesOfItem(atPath: $1)[.modificationDate]) as? Date ?? .distantPast) }),
              let h = FileHandle(forReadingAtPath: f) else { return "" }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 524_288 ? size - 524_288 : 0)
        let text = String(decoding: h.readDataToEndOfFile(), as: UTF8.self)
        for line in text.split(separator: "\n").reversed() where line.contains("\"type\":\"assistant\"") {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let content = (o["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            let t = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
            if !t.isEmpty { return t }
        }
        return ""
    }
    private(set) var composing: Set<String> = []
    func attachForTest(job: String) {
        userContentController(WKUserContentController(), didReceive: FakeMessage(["action": "attach", "job": job, "name": "測試背景", "cwd": NSHomeDirectory()]))
    }
    func name(_ id: String) -> String { sats[id]?.name ?? id }
    /// 這個背景工作（job 編號）是哪一顆衛星
    func sat(job: String) -> String? { job.count < 6 ? nil : sats.values.first { $0.attachedJob.map { $0.hasPrefix(job) || job.hasPrefix($0) } ?? false }?.id }
    /// 11-29 Keng「3D 開在衛星終端機之外、單獨的視窗，還開了兩三個」：背景 session 跑 scripts/orbit3d，但它還沒掛成衛星
    /// （Keng 沒點開它）⇒ 以前對不到就一個檔開一個獨立視窗。現在先把這個活著的 session 接成衛星（跟球上點它一樣），再開在它上面。
    /// 剛按叉叉關掉的不叫醒。測試：ORBIT_TEST_LIVE_JOB＝假裝這個 job 活著（不讀真的 session）
    func attachLive(job: String) -> String? {
        guard job.count >= 6, !recentlyClosed(job) else { return nil }
        var r: (job: String, name: String, cwd: String)?
        if let t = ProcessInfo.processInfo.environment["ORBIT_TEST_LIVE_JOB"] { if t == job { r = (job, "測試背景", NSHomeDirectory()) } }
        else if let x = NicknameStore.liveSessions().first(where: { $0.jobId.map { $0.hasPrefix(job) || job.hasPrefix($0) } ?? false }), let j = x.jobId {
            r = (j, x.name ?? j, x.cwd)
        }
        guard let r else { return nil }
        userContentController(WKUserContentController(), didReceive: FakeMessage(["action": "attach", "job": r.job, "name": r.name, "cwd": r.cwd]))
        return sat(job: r.job)
    }
    func has(_ id: String) -> Bool { sats[id] != nil }
    /// 測試：這顆衛星的終端機輸出（含回顯）
    func ptyForTest(_ id: String) -> Bool { sats[id]?.pty != nil }
    func viewForTest(_ id: String) -> WKWebView? { views[id] }
    func outputForTest(_ id: String) -> String { sats[id].map { String(decoding: $0.snapshot(), as: UTF8.self) } ?? "" }
    /// 測試：某一家的衛星（最後開的那顆）
    func satForTest(_ brain: Brain) -> Satellite? { order.reversed().compactMap { sats[$0] }.first { $0.brain == brain && !$0.id.hasPrefix("cmd-") } }
    func typeForTest(_ id: String, _ text: String) { type(id, text) }
    func shutdownForTest() { shutdown() }
    func satName(_ id: String) -> String? { sats[id]?.name }      // WebAgent 問 Keng 時顯示是哪顆衛星
    var runningForeground: Int { sats.values.filter { $0.pty != nil && $0.attachedJob == nil }.count }
    func isAttached(_ id: String) -> Bool { sats[id]?.attachedJob != nil }
    var satCount: Int { sats.count }
    func pid(_ id: String) -> Int32? { sats[id]?.pty?.pid }
    func title(_ id: String) -> String {
        guard let s = sats[id] else { return id }
        return "\(s.name) · \(s.brain.label)\(s.attachedJob != nil ? " · 背景 session" : "")"
    }

    /// 這顆衛星的終端機網頁（第一次要才建）
    func view(for id: String) -> DropWebView {
        if let v = views[id] { return v }
        let cfg = WKWebViewConfiguration()
        cfg.preferences.setValue(true, forKey: "developerExtrasEnabled")
        // ES modules don't load from file:// in WKWebView ⇒ serve Web/ through our own scheme
        if let files { cfg.setURLSchemeHandler(files, forURLScheme: "orbit") }
        cfg.userContentController.add(WeakHandler(self), name: "orbit")
        let v = DropWebView(frame: .zero, configuration: cfg)
        v.navigationDelegate = self
        v.setValue(false, forKey: "drawsBackground")
        var u = URLComponents(string: "orbit://app/index.html")!
        u.queryItems = [URLQueryItem(name: "term", value: "1"), URLQueryItem(name: "sat", value: id), URLQueryItem(name: "theme", value: theme)]
        v.load(URLRequest(url: u.url!))
        views[id] = v
        return v
    }

    /// 11-23 iPhone App（經 Orbit42 網頁伺服器：Tailscale＋token，唯讀）：衛星清單與畫面
    func registerRemote() {
        registerBrains()
        SphereEmbed.remoteSats = { [weak self] in
            // 附上 Claude 的 session id（手機點球上的 session 時，用這個對到是哪顆衛星）
            let dir = NSHomeDirectory() + "/.claude/sessions", fm = FileManager.default
            let recs = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".json") }
                .compactMap { fm.contents(atPath: dir + "/" + $0).flatMap(SessionRecord.decode) }
            let cap = CaptainStore.captain()?.sessionId
            let list: [[String: Any]] = MainActor.assumeIsolated {
                guard let h = self else { return [] }
                return h.order.compactMap { id -> [String: Any]? in
                    guard let s = h.sats[id] else { return nil }
                    var o = s.json
                    o["moons"] = OrbitWindow.shared.moonList(id)
                    if let j = s.attachedJob, let r = recs.first(where: { $0.jobId == j }) { o["sessionId"] = r.sessionId }        // 背景 session：用 job id 對
                    else if let p = s.pty, let r = recs.first(where: { $0.pid == p.pid || Host.parent(of: $0.pid) == p.pid }) { o["sessionId"] = r.sessionId }
                    if let c = cap, o["sessionId"] as? String == c { o["captain"] = true }
                    if let l = SphereEmbed.label(o["sessionId"] as? String) { o["head"] = l.head; o["work"] = l.work }
                    return o
                }
            }
            // 跟戰情清單同一份順序；沒有 session 的（Codex、還沒開）排後面、照原本先後
            let at = MainActor.assumeIsolated { Dictionary(SphereEmbed.cardOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a }) }
            let sorted = list.enumerated().sorted { a, b in
                let x = (a.element["sessionId"] as? String).flatMap { at[$0] } ?? .max, y = (b.element["sessionId"] as? String).flatMap { at[$0] } ?? .max
                return (x, a.offset) < (y, b.offset)
            }.map(\.element)
            // T1130161110：組員多半是 Ghostty 前景開的 claude（不是 Orbit42 衛星）⇒ 一樣列出來（state＝"mac"），排最後；
            // 手機點它＝看它在 Mac 上的終端機視窗（要 Mac 打開「手機可以看和操作這台 Mac 的視窗」，沒開就回原因）
            let have = Set(list.compactMap { $0["sessionId"] as? String })
            let others: [[String: Any]] = MainActor.assumeIsolated {
                NicknameStore.liveSessions().filter { !have.contains($0.sessionId) }.map { r in
                    let name = NicknameStore.get(r.sessionId)?.name ?? "Claude", l = SphereEmbed.label(r.sessionId)
                    let m = MacWindows.shared.find([l?.line, name + "-"].compactMap { $0 })
                    var o: [String: Any] = ["id": "mac-sess|" + r.sessionId, "name": name, "brain": "claude", "brainLabel": "Claude", "state": "mac",
                                            "sessionId": r.sessionId, "macMsg": m.msg ?? ""]
                    if let w = m.id { o["macWin"] = w }
                    if let l { o["head"] = l.head; o["work"] = l.work }
                    if let c = cap, r.sessionId == c { o["captain"] = true }
                    return o
                }
            }
            return (try? JSONSerialization.data(withJSONObject: sorted + others)) ?? Data("[]".utf8)
        }
        SphereEmbed.remoteScreen = { [weak self] id, from, size in
            let o: [String: Any]? = MainActor.assumeIsolated {
                if id.hasPrefix("mac|") { return MacWindows.shared.remote(id, have: from) }            // 手機看這台 Mac 的視窗
                if id.hasPrefix("pane|") { return OrbitWindow.shared.phonePane(id, from: from, size: size) }        // 手機看這顆衛星的 3D／網頁面板
                if let size, let h = self, let s = h.sats[id], let to = s.phoneView(cols: size.cols, rows: size.rows) { h.applyPhone(id, s, to, phone: true) }   // 手機附上自己的大小 ⇒ 手機在看時用手機大小
                return self?.sats[id]?.remote(from: from)
            }
            return o.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        }
        // 11-24 Keng：iPhone 衛星終端機可以點、捲、打字 ⇒ 手機送來的位元組直接寫進那顆衛星的 pty（跟本機網頁的 "input" 同一條）
        SphereEmbed.remoteInput = { [weak self] id, data in
            MainActor.assumeIsolated {
                if id.hasPrefix("mw-") { return MacWindows.shared.input(String(id.dropFirst(3)), data) }
                if id.hasPrefix("pw-") { return OrbitWindow.shared.phoneWeb(String(id.dropFirst(3)), data) }      // 手機操作這顆衛星的網頁
                return self?.input(id, data) ?? false
            }
        }
    }

    /// 11-24 手機在看／離開：先讓衛星判斷要不要還原，再把狀態告訴 Mac 這邊的終端機網頁（縮小置中或恢復）
    private var phoneShown: [String: String] = [:]
    func syncPhone() {
        for (id, s) in sats {
            if let m = s.phoneCheck() { applyPhone(id, s, m, phone: false) }
            else if !s.phoneActive, phoneShown[id, default: ""] != "" { applyPhone(id, s, nil, phone: false) }      // 大小本來就一樣：只要讓網頁還原
        }
    }
    /// 先告訴 Mac 這邊的終端機網頁換格子（縮小置中／還原），再改 pty，最後推一次整頁重畫。
    /// 順序很重要：網頁還是舊格子時程式就照新大小重畫，那一頁會錯位，之後程式只補改過的行，錯位就一直留著（3:48 錄影）
    func applyPhone(_ id: String, _ s: Satellite, _ to: (cols: Int, rows: Int)?, phone: Bool) {
        let key = phone ? (to.map { "\($0.cols)x\($0.rows)" } ?? phoneShown[id, default: ""]) : ""
        if let v = views[id], phoneShown[id, default: ""] != key {
            if phone, let t = to { Self.call(v, "window.orbitPhoneSize", [id, t.cols, t.rows]) }
            else if !phone { Self.call(v, "window.orbitPhoneSize", [id, NSNull(), NSNull()]) }
        }
        phoneShown[id] = key
        if let t = to { s.pty?.resize(cols: t.cols, rows: t.rows); s.nudge() }
    }

    func startTimers() {
        tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.pushSats(); self?.syncPhone(); self?.brainTick(); self?.serveSatRequests() } }
    }

    static var webDir: URL? {
        var c: [URL] = []
        if let r = Bundle.main.resourceURL { c.append(r.appendingPathComponent("OrbitWeb")) }   // Orbit42.app：Resources/OrbitWeb（Resources/Web 放 Orbit42 的球體網頁）
        #if DEBUG   // 11-29 原始碼資料夾備援只在 debug 編：release（本機安裝、下載版）一律用包裡的 Resources，#filePath 會把建置那台 Mac 的路徑編進執行檔
        c.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Web"))
        #endif
        return c.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("index.html").path) }
    }

    // MARK: web → host
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let m = message.body as? [String: Any], let a = m["action"] as? String else { return }
        let from = message.webView.flatMap { w in views.first { $0.value === w }?.key }      // 哪顆衛星的視窗送來的
        let id = m["id"] as? String ?? from ?? ""
        let cols = m["cols"] as? Int ?? 100, rows = m["rows"] as? Int ?? 30
        switch a {
        case "ready":
            guard let from, let v = views[from] else { return }
            // T1129212158 #3：網頁還在載入時切深淺色，那次 orbitTheme 打不到（函式還沒定義）⇒ 這顆停在網址帶的舊那套，
            // 之後的字也照舊色票上色（深色裡還是紅字）。載好時照現在的再對一次（一樣就不動）
            Self.call(v, "window.orbitTheme", [theme])
            Self.call(v, "window.orbitSats", [order.compactMap { sats[$0]?.json }])
            Self.call(v, "window.orbitOpened", [from])
        case "new":
            let brain = Brain(rawValue: m["brain"] as? String ?? "claude") ?? .claude
            let n = (counter[brain] ?? 0) + 1; counter[brain] = n
            let cwd = (m["cwd"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
            let name = SatRequest.cleanName(m["name"] as? String) ?? "\(brain.label) \(n)"      // 11-29：orbit sat new --name
            // 12-11 T1211204145：fg＝前景衛星（直接開），其餘 Claude 照舊背景
            if SatMode.of(brain: brain.rawValue, fg: m["fg"] as? Bool == true, backgroundAvailable: Self.useBackground) == .background {
                openBackground(name: name, cwd: cwd); lastNew = (brain, name, nil); return
            }
            let s = Satellite(id: UUID().uuidString.prefix(8).lowercased(), name: name, brain: brain, cwd: cwd, command: brain.command)
            s.foreground = brain == .claude
            add(s); onOpen(s.id); lastNew = (brain, name, s.id)
        case "attach":
            guard let job = m["job"] as? String else { return }
            if recentlyClosed(job) { print("attach \(job) skipped: just closed"); fflush(stdout); return }   // 11-24：剛按叉叉關掉的，列表還沒更新，點到不要又叫醒
            if let existing = sats.values.first(where: { $0.attachedJob == job }) { rebindIfDrifted(existing, job: job); onOpen(existing.id); return }
            let s = Satellite(id: "bg-" + job, name: m["name"] as? String ?? job, brain: .claude, cwd: m["cwd"] as? String ?? NSHomeDirectory(),
                              command: BgOpen.attachCommand(job), attachedJob: job)
            add(s); onOpen(s.id)
        case "link":                       // 終端機裡點網址 ⇒ 開在這顆衛星的網頁面板
            if let from, let u = WebPane.parse(m["url"] as? String ?? ""), !u.isFileURL { OrbitWindow.shared.openWeb(u, sat: from) }
        case "hide": if let from { onHide(from) }
        case "open":
            guard let s = sats[id] else { return }
            if s.pty == nil || s.exited != nil { start(s, cols: cols, rows: rows) }
            else { if let v = views[id] { Self.call(v, "window.orbitReplay", [id, s.snapshot().base64EncodedString()]) }; s.localResize(cols: cols, rows: rows) }
        case "ctrlV":          // 11-28：Claude 衛星的 Ctrl+V 由 App 貼（UTF-8，不管 session 的語系）；剪貼簿是圖片、或不是 Claude 就照舊送 Ctrl+V
            let pb = NSPasteboard.general, text = pb.string(forType: .string) ?? ""
            let image = pb.types?.contains(where: { [.png, .tiff, .fileURL].contains($0) }) ?? false
            if sats[id]?.brain == .claude, !text.isEmpty, !image, let v = views[id], let j = try? JSONSerialization.data(withJSONObject: [id, text]), let a = String(data: j, encoding: .utf8) {
                v.evaluateJavaScript("window.orbitPaste(...\(a))", completionHandler: nil)
                EditKeys.log("Ctrl+V 由 App 貼上 \(text.count) 字 衛星=\(id)")
            } else {
                _ = input(id, Data([0x16]))
                EditKeys.log("Ctrl+V 照舊交給程式 圖片=\(image) 文字=\(text.count) 衛星=\(id)")
            }
        case "clipboard":      // 終端機裡的程式用 OSC 52 叫我們拷貝（Claude Code 滑鼠選字）：只寫不讀，太大的不收
            if let t = m["text"] as? String, !t.isEmpty, t.utf8.count <= 4_000_000 {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t, forType: .string)
                EditKeys.log("OSC52 拷貝 \(t.count) 字 衛星=\(id)")
            }
        case "compose": if m["on"] as? Bool == true { composing.insert(id) } else { composing.remove(id) }      // 輸入法組字中（滑過浮起要暫停）
        case "input":
            if let d = (m["data"] as? String)?.data(using: .utf8) { input(id, d) }
        case "resize": sats[id]?.localResize(cols: cols, rows: rows); if ProcessInfo.processInfo.environment["ORBIT_TEST_DRAG"] != nil { print("resize \(id) \(cols)x\(rows) pty=\(sats[id]?.pty != nil)"); fflush(stdout) }
        case "remove":
            // Satellites Orbit42 started: hang up (like closing a terminal window).
            // Attached background sessions: only the viewer closes; the session keeps running.
            end(id)
        default: break
        }
    }

    // MARK: 11-24 Keng「重開 Orbit42 會連帶關掉底下的衛星，要修正」
    // Claude 衛星改用官方背景 session 開（claude --bg），Orbit42 只是 claude attach 上去看：
    // 重開、更新、當掉都只關掉「檢視」，session 由 Claude 背景服務照跑；重開後 restore 照 job 重新 attach。
    // 叉叉關閉照舊停掉它（claude stop，對話保留）。測試（ORBIT_OFFSCREEN）照舊直接開，不在背景服務留東西；Codex／Antigravity 沒有背景模式，照舊直接開
    static var useBackground: Bool { ProcessInfo.processInfo.environment["ORBIT_OFFSCREEN"] == nil }
    /// 開一個背景 session（resume：接回那段對話）→ attach 成衛星。開不起來就退回直接開（至少有終端機可用）
    func openBackground(name: String, cwd: String, resume: String? = nil) {
        let flags = String(Brain.claude.command.dropFirst("claude ".count)) + " -n '\(name.replacingOccurrences(of: "'", with: ""))'" + (resume.map { " --resume \($0)" } ?? "")
        Self.startBackground(cwd: cwd, flags: flags) { [weak self] job in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self else { return }
                if let job {
                    self.userContentController(WKUserContentController(), didReceive: FakeMessage(["action": "attach", "job": job, "name": name, "cwd": cwd]))
                } else {
                    print("background start failed → direct"); fflush(stdout)
                    let s = Satellite(id: UUID().uuidString.prefix(8).lowercased(), name: name, brain: .claude, cwd: cwd,
                                      command: Brain.claude.command + (resume.map { " --resume \($0)" } ?? ""))
                    self.add(s); self.onOpen(s.id)
                }
            } }
        }
    }
    /// claude --bg 會印「backgrounded · <id>」。輸出寫暫存檔（背景服務會繼承 stdout，用 pipe 會一直讀不到結尾）
    nonisolated static func startBackground(cwd: String, flags: String, done: @escaping @Sendable (String?) -> Void) {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-bg-\(UUID().uuidString).txt")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-l", "-c", "claude --bg \(flags) < /dev/null > \"$1\" 2>&1", "orbit-bg", out.path]
        var pe = ProcessInfo.processInfo.environment; ShellEnv.apply(&pe); p.environment = pe
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        p.terminationHandler = { _ in
            let s = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
            try? FileManager.default.removeItem(at: out)
            let id = s.range(of: #"backgrounded · [0-9a-f]{6,}"#, options: .regularExpression).map { String(s[$0].split(separator: " ").last!) }
            print("background start → \(id ?? "nil")\(id == nil ? " output=" + s.prefix(300) : "")"); fflush(stdout)
            done(id)
        }
        do { try p.run() } catch { done(nil) }
    }

    private func add(_ s: Satellite) { sats[s.id] = s; order.append(s.id); pushSats() }

    /// 登入／安裝：開一個終端機小視窗跑那一家的官方指令（結束後回呼，讓登入畫面重查狀態）
    var onExited: (String) -> Void = { _ in }
    @discardableResult
    func runCommand(name: String, brain: Brain, command: String) -> String {
        let s = Satellite(id: "cmd-" + UUID().uuidString.prefix(6).lowercased(), name: name, brain: brain, cwd: NSHomeDirectory(), command: command)
        add(s); onOpen(s.id); return s.id
    }

    // MARK: 球體（Orbit42 完整球體）→ 這裡
    /// ＋ 新衛星
    func newSatellite(_ brain: String) {
        userContentController(WKUserContentController(), didReceive: FakeMessage(["action": "new", "brain": brain]))
    }
    /// 點到球上的衛星：Orbit42 開的（終端機是我們的）就打開它；背景 session 就 attach 進來看；其他回 false（照舊跳 Ghostty）
    func open(_ ref: SphereEmbed.SessionRef) -> Bool {
        if ref.pid > 0, let s = sats.values.first(where: { sat in sat.pty.map { $0.pid == ref.pid || Self.parent(of: ref.pid) == $0.pid } ?? false }) {
            onOpen(s.id); return true
        }
        if ref.kind == "bg", let job = ref.jobId {
            if recentlyClosed(job) { return true }      // 11-24：剛按叉叉關掉、戰情列表還沒更新的那一列：點了不叫醒（也不跳 Ghostty）
            // T1130012940：戰情列那一列（pid > 0）可能已經結束（列表最多 10 秒才更新）⇒ 先看還活不活。
            // pid 0＝剛從工作視窗轉成背景（BoardActions.toTerminal），還沒寫進 sessions ⇒ 照舊直接接
            let live = ref.pid <= 0 || BgOpen.live(job)
            let plan = BgOpen.plan(job: job, sessionId: ref.sessionId, live: live, hasTranscript: BgOpen.transcript)
            BgOpen.log("點 \(ref.name)（job \(job)、pid \(ref.pid)）→ \(plan)")
            switch plan { case .attach: Usage.event("bg.attach"); case .resume: Usage.event("bg.resume"); case .ended: Usage.event("bg.ended") }
            lastBgPlan = plan
            follow(plan, name: ref.name, cwd: ref.cwd ?? NSHomeDirectory())
            return true
        }
        return false
    }
    /// 測試用：最後一次點背景 session 的決定
    private(set) var lastBgPlan: BgOpen.Plan?
    /// T1201215952（Keng「點這兩個會叫到同一個衛星視窗？」Alex、Tina2 同在 Organic42）：衛星是開的時候照 job 認的（bg-<job>），
    /// 但 `claude attach` 裡按 ← 會回到 agent view（程序換成 `claude agents`），在那裡點進別的 session，這顆就在看別人了——
    /// 之後點 Alex 的卡片照舊叫出這顆，畫面卻是 Tina2。現在點卡片時先看這顆終端機的程序實際在看哪個 job：
    /// 不是這個 job（跳到 agent view／換人）或已經結束 ⇒ 關掉這個檢視（背景 session 照跑）、在同一個視窗重新 attach 回自己。
    private func rebindIfDrifted(_ s: Satellite, job: String) {
        let why: String
        if s.exited != nil { why = "已結束" }
        else if let p = s.pty, let argv = BgOpen.argv(p.pid), BgOpen.drifted(argv: argv, job: job) { why = "跳到別的畫面（\(argv.dropFirst().joined(separator: " "))）" }
        else { return }
        BgOpen.log("\(s.name)（job \(job)）的衛星\(why) ⇒ 重新接回")
        lastRebind = s.id
        let size = s.pty?.size ?? s.macSize ?? (cols: 100, rows: 30)
        if let old = s.pty { old.onExit = { _ in }; old.hangup() }      // 舊的檢視結束時不要再回報（不然會把新接上的這顆當成結束）
        s.pty = nil
        if let v = views[s.id] { Self.call(v, "window.orbitData", [s.id, Data("\r\n\u{1b}[90m[Orbit42] 重新接回 \(s.name)\u{1b}[0m\r\n".utf8).base64EncodedString()]) }
        start(s, cols: size.cols, rows: size.rows)
    }
    /// 測試用：最後一次重新接回的衛星
    private(set) var lastRebind: String?
    private func follow(_ plan: BgOpen.Plan, name: String, cwd: String) {
        switch plan {
        case .attach(let job):
            userContentController(WKUserContentController(), didReceive: FakeMessage(["action": "attach", "job": job, "name": name, "cwd": cwd]))
        case .resume(let sid):
            onToast("\(name) 已經結束，接回那段對話")
            if let r = BgOpen.resumer { r(name, cwd, sid) } else { openBackground(name: name, cwd: cwd, resume: sid) }   // 跟正常開衛星同一條路
        case .ended:
            onToast("\(name) 這個 session 已經結束了")
        }
    }
    /// attach 上去的衛星很快就結束（接不上）：只收掉檢視（不停背景 session），照情況接回或說一句，不留空的衛星
    private func attachFailed(_ s: Satellite, job: String, code raw: Int32) {
        let code = raw > 255 ? raw >> 8 : raw          // 終端機回的是 wait 狀態（3 → 768）
        let tail = BgOpen.plain(s.snapshot().suffix(600))
        BgOpen.log("接不上 \(s.name)（job \(job)）：結束碼 \(code)，最後輸出：\(tail.suffix(200))")
        Usage.event("err.attach")   // 只記次數，不送輸出內容
        let id = s.id
        wrapping.remove(id); sats[id] = nil; order.removeAll { $0 == id }; views[id] = nil
        onRemoved(id); pushSats()
        let sid = NicknameStore.liveSessions().first { $0.jobId == job }?.sessionId ?? BgOpen.sessionId(job: job)
        let plan = BgOpen.plan(job: job, sessionId: sid, live: BgOpen.live(job), hasTranscript: BgOpen.transcript)
        lastBgPlan = plan
        if case .attach = plan { onToast("接不上 \(s.name)（結束碼 \(code)）\(tail.isEmpty ? "" : "：" + String(tail.suffix(60)))"); return }
        follow(plan, name: s.name, cwd: s.cwd)
    }
    nonisolated static func parent(of pid: Int32) -> Int32? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    private func start(_ s: Satellite, cols: Int, rows: Int) {
        s.exited = nil
        s.startedAt = Date()
        // 淺色／深色先用環境變數告訴終端機程式（COLORFGBG：前景;背景，15＝白、0＝黑），有些程式只看這個
        let dark = theme != "light"
        guard let p = Pty(command: s.command, cwd: s.cwd, cols: cols, rows: rows, env: ["COLORFGBG": dark ? "15;0" : "0;15", "ORBIT_SAT": s.id]) else {
            if let v = views[s.id] { Self.call(v, "window.orbitData", [s.id, Data("\r\n[Orbit42] could not start a terminal\r\n".utf8).base64EncodedString()]) }
            return
        }
        let id = s.id
        let rawPath = ProcessInfo.processInfo.environment["ORBIT_TEST_RAW"]
        if let r = rawPath { FileManager.default.createFile(atPath: r, contents: nil) }
        let rawLog = rawPath.flatMap { FileHandle(forWritingAtPath: $0) }
        p.onData = { [weak self, weak s] d in
            rawLog?.write(d)                 // 測試：錄下終端機收到的原始輸出（查顏色碼）
            s?.append(d)
            guard let self else { return }
            self.pendLock.lock(); self.pending[id, default: Data()].append(d)
            let first = !self.flushQueued; self.flushQueued = true; self.pendLock.unlock()
            // 有輸出才排，1/60 秒內的併成一次（原本每秒固定醒 60 次）
            if first { DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { MainActor.assumeIsolated { self.flush() } } }
        }
        p.onExit = { [weak self] code in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, let s = self.sats[id] else { return }
                // 11-29 S2：接回舊對話的指令 8 秒內就結束（對話不見、官方參數改了）⇒ 改開新的一段，不要留一顆死掉的衛星
                if let f = s.fallback, Date().timeIntervalSince(s.startedAt) < 8, let sz = s.pty?.size {
                    print("resume failed (\(code)) → fresh: \(f)"); fflush(stdout)
                    OrbitLog.restore("\(s.name)：接回對話失敗（結束碼 \(code)），改開新的對話")
                    s.fallback = nil; s.command = f; s.conv = nil; s.pty = nil
                    self.start(s, cols: sz.cols, rows: sz.rows); return
                }
                s.fallback = nil
                // T1130012940：attach 8 秒內就結束＝接不上（session 已結束、job 不見）⇒ 不留空衛星
                if let job = s.attachedJob, Date().timeIntervalSince(s.startedAt) < BgOpen.quickExit {
                    s.exited = code; s.pty = nil; self.flush()
                    self.attachFailed(s, job: job, code: code); return
                }
                s.exited = code; s.pty = nil
                self.flush(); if let v = self.views[id] { Self.call(v, "window.orbitExit", [id, Int(code)]) }
                self.pushSats(); self.onExited(id)
            } }
        }
        s.pty = p
        pushSats()
    }

    private func flush() {
        pendLock.lock(); let out = pending; pending = [:]; flushQueued = false; pendLock.unlock()
        for (id, d) in out where !d.isEmpty { if let v = views[id] { Self.call(v, "window.orbitData", [id, d.base64EncodedString()]) } }
    }

    private func pushSats() {
        let list = order.compactMap { sats[$0]?.json }
        for v in views.values { Self.call(v, "window.orbitSats", [list]) }
        for (id, s) in sats { onBusy(id, s.exited == nil && Date().timeIntervalSince(s.lastOutput) < 2.5) }
    }

    /// 所有衛星視窗都呼叫（例如換深淺）
    func js(_ fn: String, _ args: Any...) { for v in views.values { Self.call(v, fn, args) } }
    static func call(_ v: WKWebView, _ fn: String, _ args: [Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: args) else { return }
        v.evaluateJavaScript("\(fn) && \(fn)(...\(String(decoding: d, as: UTF8.self)))")
    }

    // MARK: test hooks（只作用在第一個打開的衛星視窗）
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        if GlassMode.on { Self.call(w, "window.orbitGlass", [GlassMode.jsInfo]) }      // 12-18 新開的終端機也吃到桌布配色
        if testView == nil { testView = w }
        guard testView === w else { return }
        let env = ProcessInfo.processInfo.environment
        if let code = env["ORBIT_TEST_JS"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { w.evaluateJavaScript(code) }
        }
        if let out = env["ORBIT_TEST_SHOT"] {
            let delay = Double(env["ORBIT_TEST_SHOT_DELAY"] ?? "8") ?? 8
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                w.takeSnapshot(with: nil) { img, _ in
                    if let img, let t = img.tiffRepresentation, let r = NSBitmapImageRep(data: t), let png = r.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: out))
                        w.evaluateJavaScript("document.title") { t, _ in print("orbit shot saved \(out) \(t ?? "")"); fflush(stdout) }
                    }
                    if env["ORBIT_TEST_QUIT"] != nil {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { self?.shutdown(); NSApp.terminate(nil) } }
                    }
                }
            }
        }
    }

    // MARK: 重開後衛星回來（11-23 Keng「重開前有兩個衛星，重開後只剩一個」）
    // 關掉 Orbit42 時把自己開的衛星記下來（Claude 記 session id，重開用 --resume 接回同一段對話；背景 session 記 job 重新 attach），
    // 下次打開就照原樣開回來，像 macOS 重開機恢復視窗。登入／安裝用的臨時視窗（cmd-）不記。
    // 測試：ORBIT_TEST_RESTORE=save／load ⇒ 用另一個紀錄名稱（不碰真正的），load 時 3 秒後直接恢復
    static var restoreKey: String { ProcessInfo.processInfo.environment["ORBIT_TEST_RESTORE"] != nil ? "orbit.restore.test" : "orbit.restore" }
    static var restoreBlocked: Bool { let e = ProcessInfo.processInfo.environment; return e["ORBIT_OFFSCREEN"] != nil && e["ORBIT_TEST_RESTORE"] == nil }
    private func saveForRestore() {
        if Self.restoreBlocked { return }      // 測試不碰真正的紀錄
        let dir = NSHomeDirectory() + "/.claude/sessions", fm = FileManager.default
        let recs = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".json") }
            .compactMap { fm.contents(atPath: dir + "/" + $0).flatMap(SessionRecord.decode) }
        var out: [[String: String]] = []
        for id in order {
            guard let s = sats[id], !id.hasPrefix("cmd-"), s.exited == nil else { continue }
            if let job = s.attachedJob { var e = ["job": job, "name": s.name, "cwd": s.cwd]; addWeb(&e, id); addModel(&e, id); out.append(e); continue }
            guard let p = s.pty else { continue }
            var e = ["brain": s.brain.rawValue, "name": s.name, "cwd": s.cwd]
            if s.foreground { e["fg"] = "1" }      // 12-11 T1211204145：前景衛星重開後照樣開前景
            if s.brain == .claude, let r = recs.first(where: { $0.pid == p.pid || Self.parent(of: $0.pid) == p.pid }) { e["sid"] = r.sessionId; e["cwd"] = r.cwd }
            if s.brain != .claude, let c = conversation(s, pid: p.pid) ?? s.conv { e["conv"] = c }   // 11-29 S2：Antigravity／ChatGPT 記對話 id
            addWeb(&e, id); addModel(&e, id)
            out.append(e)
        }
        if let d = try? JSONSerialization.data(withJSONObject: out) { UserDefaults.standard.set(String(decoding: d, as: UTF8.self), forKey: Self.restoreKey) }
        OrbitLog.restore("關掉前記下 \(out.count) 顆衛星：" + out.map { e in
            "\(e["name"] ?? "?")" + (e["web"].map { "［網頁 \($0) 展開=\(e["webShown"] ?? "0")］" } ?? "")
                + (e["3d"].map { "［3D \($0.split(separator: "\n").count) 個檔］" } ?? "")
        }.joined(separator: "、"))
    }
    /// 11-26 Keng「重開後網頁面板自動恢復」：這顆衛星上方開著網頁 ⇒ 記下網址和有沒有展開
    private func addWeb(_ e: inout [String: String], _ id: String) {
        guard let pane = OrbitWindow.shared.moonViews(id)["web"] as? WebPane else { return }
        let u = pane.currentURL
        guard !u.isEmpty, let url = URL(string: u), !url.isFileURL else { return }
        e["web"] = u; e["webShown"] = OrbitWindow.shared.moonShownKind(id) == "web" ? "1" : "0"
    }
    /// 11-28 Keng「重開會把用到一半的 3D 關掉」：這顆衛星開著 3D ⇒ 記下下拉選單裡的檔案、當時顯示哪個、有沒有展開
    func addModel(_ e: inout [String: String], _ id: String) {
        guard let pane = OrbitWindow.shared.moonViews(id)["3d"] as? ModelView, !pane.history.isEmpty else { return }
        e["3d"] = pane.history.map(\.path).joined(separator: "\n")
        if let u = pane.url { e["3dCur"] = u.path }
        e["3dShown"] = OrbitWindow.shared.moonShownKind(id) == "3d" ? "1" : "0"
    }
    func reopenModel(_ e: [String: String], sat id: String) {
        guard let list = e["3d"], !list.isEmpty else { return }
        let files = list.split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
        let cur = e["3dCur"].map { URL(fileURLWithPath: $0) }, shown = e["3dShown"] == "1"
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { MainActor.assumeIsolated {
            guard self.has(id) else { OrbitLog.restore("3D \(id)：2.5 秒時衛星還沒開回來，略過 \(files.count) 個檔"); return }
            OrbitWindow.shared.restoreModels(files, cur: cur, shown: shown, sat: id)
            let missing = files.filter { !FileManager.default.fileExists(atPath: $0.path) }.map(\.lastPathComponent)
            OrbitLog.restore("3D \(id)：開回 \(files.count) 個檔、目前 \(cur?.lastPathComponent ?? "-")、展開=\(shown)\(missing.isEmpty ? "" : "；找不到檔：" + missing.joined(separator: "、"))")
            print("restore 3d \(id) \(files.count) files shown=\(shown)"); fflush(stdout)
        } }
    }
    /// 衛星開回來之後，把它的網頁也開回來（等衛星視窗建好）。
    /// 11-28 Keng「重開後網頁有時沒開回來」：以前固定等 2.5 秒、衛星還沒好就默默放棄，也沒留紀錄 ⇒
    /// 每 0.5 秒看一次、最多等 10 秒；開了之後 6 秒、15 秒各檢查一次有沒有畫面，沒有就重開一次；每一步寫 restore.log
    private func reopenWeb(_ e: [String: String], sat id: String) {
        guard let raw = e["web"] else { return }
        guard let u = WebPane.parse(raw), !u.isFileURL else { OrbitLog.restore("網頁 \(id)：存的網址 \(raw) 不能開，略過"); return }
        let shown = e["webShown"] == "1"
        OrbitLog.restore("網頁 \(id)：排定開回 \(u.absoluteString) 展開=\(shown)")
        func attempt(_ tries: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + (tries == 0 ? 2.5 : 0.5)) { MainActor.assumeIsolated {
                guard self.has(id) else {
                    if tries < 15 { attempt(tries + 1) } else { OrbitLog.restore("網頁 \(id)：等 10 秒衛星都沒開回來，放棄 \(u.absoluteString)") }
                    return
                }
                if shown { OrbitWindow.shared.openWeb(u, sat: id) } else { OrbitWindow.shared.openWebQuiet(u, sat: id) }
                OrbitLog.restore("網頁 \(id)：開 \(u.absoluteString)（等了 \(String(format: "%.1f", 2.5 + Double(tries) * 0.5)) 秒）")
                self.checkWeb(id, u, after: 6, retried: false)
            } }
        }
        attempt(0)
    }
    /// 開回網頁後看結果：有收到畫面 ⇒ 成功；沒有、也不是在等登入視窗 ⇒ 記下面板上的訊息，重開一次
    private func checkWeb(_ id: String, _ u: URL, after s: Double, retried: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated {
            guard let pane = OrbitWindow.shared.moonViews(id)["web"] as? WebPane else { OrbitLog.restore("網頁 \(id)：面板已經關掉（\(Int(s)) 秒時）"); return }
            let frames = pane.web.frames, msg = pane.messageText
            if frames > 0 { OrbitLog.restore("網頁 \(id)：成功，收到 \(frames) 張畫面，現在在 \(pane.currentURL)"); return }
            if ChromeGoogleLogin.shared.isOpen { OrbitLog.restore("網頁 \(id)：在等登入用的 Chrome 視窗關掉（\(msg)）"); return }
            OrbitLog.restore("網頁 \(id)：\(Int(s)) 秒還沒畫面，訊息「\(msg.isEmpty ? "無" : msg)」，Chrome pid \(ChromeBrowser.shared.pid)\(retried ? "，已重試過，不再試" : "，重開一次")")
            guard !retried else { return }
            pane.web.load(u)
            self.checkWeb(id, u, after: 9, retried: true)
        } }
    }

    /// 打開 Orbit42 時：把上次關掉時開著的衛星開回來（開完就清掉紀錄，下次關掉再記）
    func restore() {
        if Self.restoreBlocked { return }
        guard let str = UserDefaults.standard.string(forKey: Self.restoreKey), let d = str.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: d) as? [[String: String]], !list.isEmpty else { OrbitLog.restore("打開：沒有要開回的衛星"); return }
        UserDefaults.standard.removeObject(forKey: Self.restoreKey)
        OrbitLog.restore("打開：要開回 \(list.count) 顆衛星，其中 \(list.filter { $0["web"] != nil }.count) 顆有網頁、\(list.filter { $0["3d"] != nil }.count) 顆有 3D")
        for e in list {
            let cwd = e["cwd"] ?? NSHomeDirectory()
            if let job = e["job"] {
                userContentController(WKUserContentController(), didReceive: FakeMessage(["action": "attach", "job": job, "name": e["name"] ?? job, "cwd": cwd]))
                reopenWeb(e, sat: "bg-" + job); reopenModel(e, sat: "bg-" + job)
                continue
            }
            let brain = Brain(rawValue: e["brain"] ?? "claude") ?? .claude
            let name = brain.currentName(e["name"] ?? brain.label)
            if name != e["name"] ?? name { OrbitLog.restore("改名：\(e["name"] ?? "")→\(name)（畫面一律叫 \(brain.label)）") }
            if let n = Int(name.split(separator: " ").last ?? ""), n > (counter[brain] ?? 0) { counter[brain] = n }
            // 11-24：衛星開了還沒講話就關掉，Claude Code 不會留對話紀錄，--resume 會「No conversation found」直接結束 ⇒ 有紀錄才接回
            let sid = brain == .claude && e["sid"].map(hasTranscript) == true ? e["sid"] : nil
            // 11-24：以前直接開的 Claude 衛星，重開時改成背景 session 接回（之後再重開就不會被關掉）
            // 12-11 T1211204145：記成前景的（fg）照樣直接開前景接回，不轉背景
            let fg = e["fg"] == "1"
            if SatMode.of(brain: brain.rawValue, fg: fg, backgroundAvailable: Self.useBackground) == .background { openBackground(name: name, cwd: cwd, resume: sid); continue }
            // 11-29 S2：Antigravity／ChatGPT 有記到對話、紀錄也還在 ⇒ 用官方參數接回；接不回（一開就結束）自動改開新的
            let conv = brain != .claude ? e["conv"].flatMap { brain.hasConversation($0) ? $0 : nil } : nil
            let cmd = sid.map { brain.command + " --resume " + $0 } ?? conv.map(brain.resumeCommand) ?? brain.command
            let s = Satellite(id: UUID().uuidString.prefix(8).lowercased(), name: name, brain: brain, cwd: cwd, command: cmd)
            if let conv { s.conv = conv; s.fallback = brain.command; OrbitLog.restore("\(name)：接回 \(brain.label) 對話 \(conv)") }
            s.foreground = fg && brain == .claude
            add(s); onOpen(s.id); reopenWeb(e, sat: s.id); reopenModel(e, sat: s.id)
        }
    }

    // MARK: 11-29 S2 Antigravity／ChatGPT 衛星：戰情列表＋行星、狀態、對話 id
    /// 球體上的列（Claude 衛星有看板卡片，這裡只給別家）；登入／安裝用的臨時視窗（cmd-）不列
    func extraTeam(now: Date = Date()) -> [[String: Any]] {
        order.compactMap { id -> [String: Any]? in
            guard let s = sats[id], s.brain != .claude, !id.hasPrefix("cmd-"), s.pty != nil, s.exited == nil else { return nil }
            let st = SatStatus.of(lastOutput: s.lastOutput, lastKey: lastKey[id], worked: s.workedKey != nil && s.workedKey == lastKey[id], hint: s.hint, now: now)
            // 不放 summary：播報會把它當成「做完的結果」念出來
            var t: [String: Any] = ["name": s.name, "doing": st.doing, "status": st.status, "sessionId": "sat:" + id]
            if s.lastOutput > .distantPast { t["ago"] = max(0, Int(now.timeIntervalSince(s.lastOutput) / 60)) }
            return t
        }
    }
    /// 球體額度卡：開著 Antigravity／ChatGPT 衛星才列那一家（BrainQuota.swift）。ChatGPT 讀紀錄檔 ⇒ 30 秒讀一次
    private var codexQuota: (BrainQuota.Codex?, Date)?
    private var agyQuota: (BrainQuota.Agy?, Date)?
    func extraQuota(now: Date = Date()) -> [[String: Any]] {
        let live = Set(sats.values.filter { $0.brain != .claude && $0.pty != nil && $0.exited == nil && !$0.id.hasPrefix("cmd-") }.map(\.brain))
        var out: [[String: Any]] = []
        if live.contains(.codex) {
            if codexQuota.map({ now.timeIntervalSince($0.1) > 30 }) ?? true { codexQuota = (BrainQuota.codexLatest(), now) }
            out.append(BrainQuota.codexRow(codexQuota?.0, now: now).json)
        }
        if live.contains(.grok) { out.append(BrainQuota.grokRow().json) }      // 12-02：Grok 不把額度存在本機
        if live.contains(.gemini) {            // 11-29：agy 狀態列存下的額度（BrainQuota.agyLatest）；檔案小，10 秒讀一次
            if agyQuota.map({ now.timeIntervalSince($0.1) > 10 }) ?? true { agyQuota = (BrainQuota.agyLatest(), now) }
            out.append(BrainQuota.antigravityRow(agyQuota?.0, now: now).json)
        }
        return out
    }
    private func registerBrains() {
        BrainQuota.installAgyScript()
        SphereEmbed.extraTeam = { [weak self] in self?.extraTeam() ?? [] }
        SphereEmbed.extraQuota = { [weak self] in self?.extraQuota() ?? [] }
        // 測試：ORBIT_TEST_QUOTA=1 ⇒ 不用真的開 ChatGPT／Antigravity 衛星，額度卡照兩家都開著畫（ChatGPT 讀本機真的紀錄）
        if ProcessInfo.processInfo.environment["ORBIT_TEST_QUOTA"] != nil {
            SphereEmbed.extraQuota = {
                let rows = [BrainQuota.codexRow(BrainQuota.codexLatest()).json, BrainQuota.antigravityRow(BrainQuota.agyLatest()).json, BrainQuota.grokRow().json]
                print("quota rows \(rows)"); fflush(stdout); return rows
            }
        }
        SphereEmbed.focusExtra = { [weak self] sid in
            guard let self, sid.hasPrefix("sat:") else { return false }
            let id = String(sid.dropFirst(4))
            guard self.sats[id] != nil else { return false }
            self.onOpen(id); return true
        }
    }
    /// 這顆衛星現在的對話 id：Antigravity 看開著的檔；ChatGPT 已經認到就不換（codex 不開著檔，換了會認錯），沒有才去找新建的對話檔
    private func conversation(_ s: Satellite, pid: pid_t) -> String? {
        switch s.brain {
        case .claude: return nil
        case .gemini: return s.brain.conversation(openFiles: ProcFiles.treePaths(pid))
        case .codex:
            if let c = s.conv { return c }
            let taken = Set(sats.values.filter { $0 !== s && $0.brain == .codex }.compactMap(\.conv))
            return Brain.codexConversation(cwd: s.cwd, since: s.startedAt, taken: taken)
        case .grok:            // 12-02：先看開著的檔；沒開著就認這顆開了之後新建的那段（同 ChatGPT，認到就不換）
            if let c = s.brain.conversation(openFiles: ProcFiles.treePaths(pid)) { return c }
            if let c = s.conv { return c }
            let taken = Set(sats.values.filter { $0 !== s && $0.brain == .grok }.compactMap(\.conv))
            return Brain.grokConversation(cwd: s.cwd, since: s.startedAt, taken: taken)
        }
    }
    // MARK: 11-29 orbit sat new：AI 替 Keng 開衛星（SatRequest）。跟按「＋ 新衛星」走同一條路
    private var lastNew: (Brain, String, String?)?
    /// 螢幕外測試只有帶 ORBIT_SATREQ_DIR 才收（不然會搶走真的 Orbit42 的請求）
    static var servesSatRequests: Bool { let e = ProcessInfo.processInfo.environment; return e["ORBIT_OFFSCREEN"] == nil || e["ORBIT_SATREQ_DIR"] != nil }
    func serveSatRequests() {
        guard Self.servesSatRequests else { return }
        for r in SatRequest.takeAll() {
            guard let brain = Brain(rawValue: r.brain) else { SatRequest.reply(r.id, ok: false, message: "沒開：不認得「\(r.brain)」"); continue }
            var isDir: ObjCBool = false
            let cwd = r.cwd.flatMap { FileManager.default.fileExists(atPath: $0, isDirectory: &isDir) && isDir.boolValue ? $0 : nil }
            if r.cwd != nil, cwd == nil { SatRequest.reply(r.id, ok: false, message: "沒開：沒有這個資料夾 \(r.cwd!)"); continue }
            // T1208171629 ①：--cwd 指的資料夾先替 Keng 標 Claude 信任，開了不跳「Is this a project you trust?」
            var trustNote = ""
            if brain == .claude, let cwd {
                let t = ClaudeTrust.ensure(cwd)
                print("sat request \(r.id) trust: \(t.line)"); fflush(stdout)
                if case .skipped = t { trustNote = "；\(t.line)（Claude 會先問要不要信任這個資料夾）" }
            }
            var m: [String: Any] = ["action": "new", "brain": brain.rawValue]
            if let cwd { m["cwd"] = cwd }
            if let n = r.name { m["name"] = n }
            let fg = r.fg == true && brain == .claude
            if fg { m["fg"] = true }
            FrontLog.note("orbit sat new \(brain.rawValue)", who: r.name)      // T1202160349
            lastNew = nil
            userContentController(WKUserContentController(), didReceive: FakeMessage(m))
            let name = lastNew?.1 ?? brain.label
            print("sat request \(r.id) → \(brain.rawValue) \(name) \(lastNew?.2 ?? "bg")"); fflush(stdout)
            SatRequest.reply(r.id, ok: true, message: "已在 Orbit42 開一顆 \(brain.label) 衛星：\(name)（\(cwd ?? NSHomeDirectory())）"
                             + (brain == .claude && Self.useBackground ? (fg ? "；前景衛星：碰得到鑰匙圈／模擬器／別的 App，Orbit42 重開會跟著關（重開後接回同一段對話）" : "；Claude 走背景 session，幾秒後出現在球上") : "") + trustNote)
        }
    }
    /// 每秒：忙過就記下（之後停了＝待審）、狀態變了叫球體重推、每 5 秒看一次對話 id
    func brainTick() {
        var changed = false
        for (id, s) in sats where s.brain != .claude && !id.hasPrefix("cmd-") {
            guard let p = s.pty, s.exited == nil else { if s.shownStatus != nil { s.shownStatus = nil; changed = true }; continue }
            let key = lastKey[id]
            // 有新輸出才重看提示列；這段看不到提示列就沿用上一次的（11-29：agy 產生回答時「esc to cancel」只印一次、之後只重畫轉圈圈，
            // 轉圈圈超過 4KB 就看不到了，請求卡住、轉圈圈停住時會誤判成做完）
            if s.lastOutput != s.hintAt { s.hintAt = s.lastOutput; if let h = s.brain.busyHint(Brain.plainTail(s.snapshot())) { s.hint = h } }
            if s.brain == .grok, let c = s.conv, let h = Brain.grokBusy(conv: c) { s.hint = h }     // 12-02：Grok 照它自己的事件紀錄
            let st = SatStatus.of(lastOutput: s.lastOutput, lastKey: key, worked: s.workedKey != nil && s.workedKey == key, hint: s.hint)
            if st.busy, key != nil { s.workedKey = key }
            if st.status != s.shownStatus { s.shownStatus = st.status; changed = true }
            if Date().timeIntervalSince(s.convCheckedAt) > 5 {
                s.convCheckedAt = Date()
                if let c = conversation(s, pid: p.pid), c != s.conv { s.conv = c; print("conv \(id) \(s.brain.rawValue) \(c)"); fflush(stdout) }
            }
        }
        if changed { SphereEmbed.refresh() }
    }

    func shutdown() { saveForRestore(); for s in sats.values { s.pty?.hangup() } }
}

/// T1130012940（Keng「關掉了但是還在，點它還會打開一個衛星終端機的視窗，但是沒有開成功」）：
/// 點戰情列的背景 session 前先看它還活不活——活著照舊 attach；結束了但有對話紀錄就接回（claude --bg --resume，跟正常開衛星同一條路）；
/// 都沒有就說一句「已經結束」，不開視窗。每一次都寫 ~/Library/Logs/Orbit42/attach.log
enum BgOpen {
    enum Plan: Equatable, CustomStringConvertible {
        case attach(String), resume(String), ended
        var description: String {
            switch self { case .attach(let j): "attach \(j)"; case .resume(let s): "接回 \(s)"; case .ended: "已結束" }
        }
    }
    static func plan(job: String, sessionId: String?, live: Bool, hasTranscript: (String) -> Bool) -> Plan {
        if live { return .attach(job) }
        if let sid = sessionId, !sid.isEmpty, hasTranscript(sid) { return .resume(sid) }
        return .ended
    }
    nonisolated(unsafe) static var quickExit: TimeInterval = 8
    /// 測試換掉：假的 attach（馬上結束）
    nonisolated(unsafe) static var attachCommand: (String) -> String = { "claude attach \($0)" }
    /// 這個 job 還有活著的程序（~/.claude/sessions 裡 pid 還在）。測試換掉
    nonisolated(unsafe) static var live: (String) -> Bool = { job in
        NicknameStore.liveSessions().contains { $0.jobId.map { $0.hasPrefix(job) || job.hasPrefix($0) } ?? false }
    }
    nonisolated(unsafe) static var transcript: (String) -> Bool = { hasTranscript($0) }
    /// 這個程序現在的 argv（`claude attach` 按 ← 會 exec 成 `claude agents`，argv 跟著變）。讀不到回 nil。測試換掉
    nonisolated(unsafe) static var argv: (Int32) -> [String]? = { procArgs($0) }
    /// 這顆 attach 衛星是不是已經不在看這個 job：在 agent view（claude agents）、或 attach 的是別人。看不出來（argv 不是 claude）一律當沒變
    static func drifted(argv: [String], job: String) -> Bool {
        guard let first = argv.first, (first as NSString).lastPathComponent == "claude" else { return false }
        if let i = argv.firstIndex(of: "attach") { return i + 1 < argv.count && argv[i + 1] != job }
        return argv.contains("agents")
    }
    nonisolated static func procArgs(_ pid: Int32) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return nil }
        let argc = Int(buf.withUnsafeBytes { $0.load(as: Int32.self) })
        var i = MemoryLayout<Int32>.size
        while i < size, buf[i] != 0 { i += 1 }          // 執行檔路徑
        while i < size, buf[i] == 0 { i += 1 }          // 補齊的 0
        var out: [String] = []
        while out.count < argc, i < size {
            let start = i
            while i < size, buf[i] != 0 { i += 1 }
            out.append(String(decoding: buf[start..<i], as: UTF8.self)); i += 1
        }
        return out.isEmpty ? nil : out
    }
    /// 測試換掉：不真的開背景 session
    nonisolated(unsafe) static var resumer: ((_ name: String, _ cwd: String, _ sid: String) -> Void)?
    /// 背景 job 的 id 就是 session id 的前 8 碼（claude --bg 的慣例）；接回用完整 id：在對話紀錄裡找
    static func sessionId(job: String) -> String? {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        for sub in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent(sub).path)) ?? []
            where f.hasPrefix(job) && f.hasSuffix(".jsonl") { return String(f.dropLast(6)) }
        }
        return nil
    }
    static func plain(_ d: Data) -> String {
        String(decoding: d, as: UTF8.self)
            .replacingOccurrences(of: #"\u{1b}\[[0-9;?]*[ -/]*[@-~]|\u{1b}\][^\u{07}]*\u{07}|\u{1b}[()][A-Z0-9]|\u{1b}[=>]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
    static func log(_ line: String) { OrbitLog.write("attach.log", line) }
}
