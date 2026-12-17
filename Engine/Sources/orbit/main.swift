// orbit — the tiny command every adapter calls.
//   orbit emit <working|done|input|clear> [--agent claude] [--tty /dev/ttysNNN] [--pid N]
//   orbit brief          SessionStart hook：印出給 AI 的Orbit42說明
//   orbit card --status … AI 每輪自報（完成度／信心度／要你決定的事），存給Orbit42
//   orbit asks [withdraw <編號|all>]  這個 session 排在「等你回答」的 --ask；使用者已在終端機答了／不用問了就撤回
//   orbit asks stale                  只看不撤：哪些題已在別處處理、看板會自動撤（派工單結束、commit 已進 main／已裝）
//   orbit names          活著的 session：英文名、SendMessage 地址、正在做的任務
//   orbit title [--done]  hook：回傳 terminalSequence，把視窗標題改成「職責 · 主專案｜工作標題」
//   orbit permit         PermissionRequest hook：等你在Orbit42收件匣按允許／拒絕（會讀 stdin、最久等 1 小時）
//   orbit guard-push     PreToolUse(Bash) hook：1 樓保全在 git push 之前檢查（擋 ghosts／old-history／金鑰⋯，規則在 PushGuard.swift）
//   orbit captain        把目前這個 session 設成秘書，印出秘書守則
//   orbit roster [--json]  名冊：每個 session 的名字、專案、在做什麼、重工警告
//   orbit task add --to <英文名，例如 Chris> --text "…"   建派工單，印出要用 SendMessage 送的全文
//   orbit task cancel <單號>    orbit tasks [--all]
//   orbit web enable [--port N] | disable | status | rotate   Orbit42 網頁版（只綁 Tailscale；要本人在終端機跑）
//   orbit cost [--week] | tasks | weekly [--save]   花費紀錄（CostLog.swift，約當 API 牌價）
//   orbit downloads [--repo Okle42/Orbit42] [--json]   GitHub Release 下載次數（DownloadsCLI.swift）
//   orbit usage [--json]   匿名使用統計：每天幾台在用、版本、各家衛星（DownloadsCLI.swift；要先 telemetry/deploy.py）
//   orbit front [--last N] [--json]   最近幾次換前景：哪個 App／Space／Orbit42 內部視窗、原因、誰叫的（FrontLog.swift）
//   statusline   Claude Code 狀態列（Orbit42 開 Claude 衛星時、使用者自己沒設狀態列才掛；存額度給球體流量表）
//   cool <status|check|wait|top|doctor|hook|mcp|key…>   溫度風扇守門員（= 舊的 cool42 指令，轉給 Orbit42.app 裡的 orbit-cool；CoolCLI.swift）
//   orbit 3d [--replace] <檔案或網址>... | 3d --close <檔案|all>   開／換掉／關掉衛星上半的 3D、圖片、網頁面板（View3DCLI.swift）
//   orbit triage [--json]   待修清單：最近 14 天當機、錯誤、使用者回報、功能使用，依影響台數排（只整理、不派工）
//   orbit learn scan | list | approve <編號> | reject <編號>   從過去紀錄整理建議（Lessons.swift；核可才生效）
//   orbit skill search | list | preview | install   匯入公開 skill（SkillImport.swift；預覽＋危險掃描，核可才裝）
//   orbit seccheck [--card] [--json] [--wait] [--accept-network] [--open]   本機資安體檢（只看不改，SecCheck.swift）
//
// Contract with the AI tools that call us (hooks): this must NEVER slow them down or fail them.
//   • always exits 0, prints nothing on success
//   • gives up after 200 ms if the agent isn't there
//   • never reads stdin (hook JSON may be large; we don't need it)
import Foundation
import Darwin
import Orbit42Core

func usage() -> Never {
    FileHandle.standardError.write(Data("usage: orbit emit <working|done|input|clear> [--agent NAME] [--tty PATH]\n".utf8))
    exit(0)
}

var args = Array(CommandLine.arguments.dropFirst())
nonisolated(unsafe) var permitReqPath: UnsafePointer<CChar>?   // SIGTERM 時刪請求檔
// 11-26 改名相容：舊名環境變數照讀；舊設定 suite 一次性複製（做過就不再做）
Legacy.adoptEnv()
Legacy.migrateDefaults()
// 12-08 T1208193927 ①：內部子指令帶 --help／-h 一律只印用法就結束（放行閘門把這種當無害直接放行，所以這裡要保證真的什麼都不做；
// 原本沒有一個內部子指令認得 --help：orbit migrate --help 會真的搬檔、orbit emit --help 會真的送狀態）
if let sub = args.first, !CaptainLink.aiCommands.contains(sub), args.dropFirst().contains(where: { $0 == "--help" || $0 == "-h" }) {
    let internalHelp: [String: String] = [
        "sat": "用法：orbit sat new <claude|chatgpt|antigravity|grok> [--cwd 資料夾] [--name 名字] [--fg]（只有秘書能開新衛星；--fg＝Claude 開前景，碰得到鑰匙圈／模擬器／別的 App，但 Orbit42 重開會跟著關）",
        "migrate": "用法：orbit migrate [--dry-run]   舊資料夾複製到新資料夾（合併不覆蓋）",
        "cost": "用法：orbit cost [--today|--week|--days N] [--json]｜orbit cost tasks [--days N]｜orbit cost weekly [--save]",
        "usage": "用法：orbit usage [--json]   匿名使用統計",
        "downloads": "用法：orbit downloads [--repo Okle42/Orbit42] [--json]   GitHub Release 下載次數",
        "seccheck": "用法：orbit seccheck [--card] [--json] [--wait] [--accept-network] [--open]   本機資安體檢（只看不改）",
        "learn": "用法：orbit learn scan [--days 2]｜list [--all]｜approve <編號…>｜reject <編號…>｜reminders",
        "skill": "用法：orbit skill search \"<關鍵字>\"｜list <owner/repo>｜preview <owner/repo> [資料夾]｜install <名字> --yes",
        "search": "用法：orbit search \"<問題>\" [--source mail,calendar,drive,imessage] [--limit N] [--json]｜orbit search import <來源> <檔>",
        "morning": "用法：orbit morning [--no-ai] [--mp3 <檔>] [--json]｜orbit morning set <HH:MM|off|on>",
        "triage": "用法：orbit triage [--json]   待修清單（只整理、不派工）",
    ]
    print(internalHelp[sub] ?? "orbit \(sub)：Orbit42 內部指令（給 hook 或 App 用），沒有說明頁。可以給 AI 用的指令見 orbit help")
    exit(0)
}
// 11-29 Keng「加 orbit 指令，讓 AI 能替我開衛星」：orbit sat new <claude|chatgpt|antigravity|grok> [--cwd 資料夾] [--name 名字]
// 寫請求給 Orbit42（SatRequest），等它開好回報；Orbit42 沒在跑就說沒開成
if args.first == "sat" {
    let usage = "用法：orbit sat new <claude|chatgpt|antigravity|grok> [--cwd 資料夾] [--name 名字] [--fg]\n  --fg：Claude 開前景衛星（不帶＝背景 session）。前景碰得到鑰匙圈、DNS、xcodebuild、模擬器、launchctl、點得到別的 App；代價是 Orbit42 重開會跟著關\n"
    guard args.count >= 3, args[1] == "new", let brain = SatRequest.brain(args[2]) else { FileHandle.standardError.write(Data(usage.utf8)); exit(2) }
    var cwd: String?, name: String?, fg = false, i = 3
    while i < args.count {
        let k = args[i], v = i + 1 < args.count ? args[i + 1] : nil
        if k == "--fg" { fg = true; i += 1 }      // 12-11 T1211204145
        else if k == "--cwd", let v { cwd = v; i += 2 } else if k == "--name", let v { name = v; i += 2 }
        else { FileHandle.standardError.write(Data(("看不懂的參數：\(k)\n" + usage).utf8)); exit(2) }
    }
    if let c = cwd {
        let full = URL(fileURLWithPath: (c as NSString).expandingTildeInPath, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)).standardized.path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue else { FileHandle.standardError.write(Data("沒有這個資料夾：\(full)\n".utf8)); exit(1) }
        cwd = full
    }
    let r = SatRequest(brain: brain, cwd: cwd, name: SatRequest.cleanName(name), fg: fg ? true : nil)
    do { try r.write() } catch { FileHandle.standardError.write(Data("寫不進請求：\(error)\n".utf8)); exit(1) }
    guard let got = SatRequest.waitReply(r.id) else {
        print("沒開成：Orbit42 沒在跑，或還是不會這個指令的舊版（8 秒內沒回應）")
        exit(1)
    }
    print(got.message)
    exit(got.ok ? 0 : 1)
}
// orbit migrate [--dry-run]：舊資料夾複製到新資料夾（合併不覆蓋），逐檔比對；舊資料夾不刪
if args.first == "migrate" {
    let r = Legacy.migrate(dryRun: args.contains("--dry-run"))
    print("\(args.contains("--dry-run") ? "會複製" : "複製") \(r.copied.count) 個、新資料夾已有而略過 \(r.skipped.count) 個、比對不符 \(r.mismatched.count) 個")
    for m in r.mismatched { print("不符：\(m)") }
    if args.contains("--verbose") { for c in r.copied { print("複製：\(c)") }; for s in r.skipped { print("略過：\(s)") } }
    exit(r.mismatched.isEmpty ? 0 : 1)
}

// Orbit42：`orbit brief`（SessionStart hook 印給 AI 的說明）、`orbit card …`（AI 每輪的自報）
// 審核員自己（ORBIT_REVIEWER=1）不參與，免得審核也上看板、也被要求自報。
// `claude -p` 這類無頭呼叫（審核員、其他自動化腳本叫的無頭 Claude⋯）CLAUDE_CODE_ENTRYPOINT 是 sdk-*，不上看板也不用自報
// 例外：Orbit42自己持有的 session（11-08 SessionHost，啟動時帶 ORBIT_OWNED=1）也是 sdk-cli，但它就是使用者的工作，
// 權限要進收件匣（不然 -p 模式直接被拒）、要自報、要亮狀態
let isReviewer = ProcessInfo.processInfo.environment["ORBIT_REVIEWER"] != nil
    || ((ProcessInfo.processInfo.environment["CLAUDE_CODE_ENTRYPOINT"] ?? "").hasPrefix("sdk")
        && ProcessInfo.processInfo.environment["ORBIT_OWNED"] == nil)
// App 問這支 orbit 會什麼（舊版不認得，什麼都不印到 stdout）：會 typed-mark 才准把答案卡打進終端機，不然放行會提早
// 防冒充方案 A 的狀態。關閉只能在 Orbit42 選單按（系統驗證），指令列做不到
if args.first == "guard" {
    if args.count > 1, args[1] != "status" { FileHandle.standardError.write(Data("orbit guard：只看得到狀態。要關請在 Orbit42 選單按「暫停防冒充檢查⋯」\n".utf8)); exit(1) }
    print("防冒充檢查：" + (GuardOff.current().map { "暫停到 \($0.formatted(date: .omitted, time: .shortened))" } ?? "開")); exit(0)
}
if args.first == "caps" { print("typed-mark"); exit(0) }
if args.first == "brief" {
    if !isReviewer {
        var sid = ProcessInfo.processInfo.environment["CLAUDE_CODE_SESSION_ID"].flatMap { $0.isEmpty ? nil : $0 }
        // 自動接手（Handover.swift ③）：hook JSON 的 session_id／source／cwd；/clear 後 sid 會換，以 JSON 為準
        var source: String?, cwdPath: String?
        if isatty(0) == 0, let o = try? JSONSerialization.jsonObject(with: FileHandle.standardInput.readData(ofLength: 1 << 20)) as? [String: Any] {
            sid = (o["session_id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? sid
            source = o["source"] as? String
            cwdPath = o["cwd"] as? String
        }
        if let sid {
            let pid = Handover.claudePID()
            JobStore.begin(sid, source: source, pid: pid, cwd: cwdPath)
            if CaptainStore.follow(newSid: sid, source: source, pid: pid) {
                print("【秘書】/clear 後已自動接上秘書登記。先跑 \"\(URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path)\" captain 看守則與收件匣。")
            } else { CaptainStore.noteLeft(sid: sid, source: source, pid: pid); CaptainStore.stamp(sid: sid, pid: pid) }
        }
        if let sid, let ctx = Handover.claim(sid: sid, pid: Handover.claudePID(), cwd: cwdPath, source: source) {
            print(ctx)
        }
        let named = sid.map { NicknameStore.ensure($0) }
        print(CardRules.brief(orbit: URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path,
                              name: named?.name))
        // 11-23 Keng：剛開、還沒交代工作的 session 標題沒有英文名（Quinn 閒置 148 分鐘，Orbit42報卡住卻找不到是哪個視窗）
        // ⇒ 一開就把標題寫成「✳ 英文名」；等 Claude Code 啟動畫完自己的標題再寫，閒置時它不會再改
        if let named, let sid { writeTitleLater(named, done: true, delay: 3, label: WorkLabels.current()[sid]?.line) }
    }
    exit(0)
}
if args.first == "card" {
    if isReviewer { exit(0) }
    let env = ProcessInfo.processInfo.environment
    guard let sid = env["CLAUDE_CODE_SESSION_ID"], !sid.isEmpty else {
        FileHandle.standardError.write(Data("orbit card：找不到 CLAUDE_CODE_SESSION_ID（要在 Claude Code 裡跑）\n".utf8)); exit(1)
    }
    if let why = Caller.check(sid) { FileHandle.standardError.write(Data("orbit card：\(why)，沒有發卡（已記錄）\n".utf8)); exit(1) }
    switch SelfReport.parse(args: Array(args.dropFirst())) {
    case .failure(let e):
        FileHandle.standardError.write(Data("orbit card：\(e.message)\n".utf8)); exit(1)
    case .success(let r):
        let isCaptain = CaptainStore.captain()?.sessionId == sid
        if let why = SelfReport.delegationProblem(r.options, isCaptain: isCaptain) {
            FileHandle.standardError.write(Data("orbit card：\(why)。這張卡沒有發出，改好再發一次\n".utf8)); exit(1)
        }
        // 11-28：派出去的事只在組員卡片問使用者；秘書重問組員同一張單的題 ⇒ 擋下（TaskNotes.captainDuplicate）
        let allAsks = isCaptain && r.ask != nil ? AskQueue.all() : [:]
        if isCaptain, r.ask != nil, let d = TaskNotes.captainDuplicate(captain: sid, report: r, tasks: CaptainStore.tasks(), asks: allAsks,
                                                                       names: Dictionary(uniqueKeysWithValues: allAsks.keys.compactMap { s in NicknameStore.get(s).map { (s, $0.name) } })) {
            let who = NicknameStore.get(d.sid)?.name ?? String(d.sid.prefix(8))
            let me = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
            FileHandle.standardError.write(Data("orbit card：\(TaskNotes.duplicateMessage(d, name: who, orbit: me))。這張卡沒有發出\n".utf8)); exit(1)
        }
        // 12-08 T1208192213 ②：秘書的卡提到某個組員，而那個組員的派工單有秘書還沒看過的新紀錄 ⇒ 擋下、印出來（印了就算看過，改寫後再發會過）
        if isCaptain {
            let now = Date(), stale = TaskNews.staleMentions(summary: r.summary, ask: r.ask, items: TaskNews.current(now: now))
            if !stale.isEmpty {
                TaskNews.markSeen(Array(Set(stale.map(\.task))), at: now)
                let me = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
                FileHandle.standardError.write(Data("orbit card：\(TaskNews.blockMessage(stale, orbit: me))\n".utf8)); exit(1)
            }
        }
        let dir = Paths.supportDir.appendingPathComponent("board/cards", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let e = BoardJSON.encoder
        guard let d = try? e.encode(r), (try? d.write(to: dir.appendingPathComponent(sid + ".json"), options: .atomic)) != nil else {
            FileHandle.standardError.write(Data("orbit card：寫不進 \(dir.path)\n".utf8)); exit(1)
        }
        JobStore.note(sid, r, cwd: FileManager.default.currentDirectoryPath, pid: Handover.claudePID())      // 固定標示：只有開工卡會換標題（WorkLabel.swift）
        let asksBefore = r.ask == nil ? [] : AskQueue.live(AskQueue.load(sid), now: Date())
        let asksAfter = AskQueue.record(sid: sid, report: r)      // --ask 另外排隊：後來的卡片不會蓋掉還沒回答的題（Asks.swift）
        // 12-08 T1208193927 ②：併題／沿用編號／撤舊題要讓 AI 知道（不然它以為沒發出去又發一次）；組員問了，秘書卡同一張單的題撤掉
        if let note = AskDedup.note(before: asksBefore, after: asksAfter, report: r) { FileHandle.standardError.write(Data("orbit card：\(note)\n".utf8)) }
        if !isCaptain, r.ask != nil {
            AskDedup.dropCaptainCovered(crew: sid, crewName: NicknameStore.get(sid)?.name ?? String(sid.prefix(8)), report: r, captain: CaptainStore.captain()?.sessionId)
        }
        if let id = r.task {
            if var t = CaptainStore.task(id) { t.apply(r); CaptainStore.save(t) }
            else { FileHandle.standardError.write(Data("orbit card：找不到派工單 \(id)（自報已存）\n".utf8)) }
        }
        if r.isStart {     // 開工卡也進秘書收件匣（看板轉送成功才標已送；新秘書 orbit captain 會看到沒送到的）
            CaptainInbox.save(CaptainInboxItem(id: CaptainInbox.newID(.start), kind: .start, at: r.at, sid: sid, name: NicknameStore.ensure(sid).name,
                                               project: CaptainStore.roster()?.entries.first { $0.sessionId == sid }?.project,
                                               text: [r.doing, r.summary].compactMap { $0 }.joined(separator: "：")))
        }
        if r.isWrapup, let h = r.handoff {   // 收尾完（Handover.swift ②）：看板等它閒下來送 /clear
            let pid = Handover.claudePID() ?? 0
            let cwd = NicknameStore.liveSessions().first { $0.sessionId == sid }?.cwd ?? FileManager.default.currentDirectoryPath
            Handover.save(HandoverRecord(sid: sid, pid: pid, cwd: cwd, name: NicknameStore.ensure(sid).name, handoff: h, summary: r.summary, at: r.at))
        }
        let n = NicknameStore.update(sid, doing: r.doing)
        if r.isWrapup { print("ok（\(n.name)：已登記交接，停下來後看板會自動 /clear，新 context 自動接手）"); exit(0) }
        print(r.doing == nil ? "ok（\(n.name)：沒帶 --doing，卡片標題的任務沒更新）" : "ok（\(n.name)-\(n.doing ?? "")）")
        exit(0)
    }
}

// hook：把 Ghostty 視窗標題改成「職責 · 主專案｜工作標題」（UserPromptSubmit／PostToolUse＝工作中，Stop＝做完）。
// 這個子指令要讀 stdin 的 hook JSON 拿 session_id（環境變數有就不讀）；還沒取名的 session 不輸出，標題照 Claude 原本的。
if args.first == "title" {
    if isReviewer { exit(0) }
    let done = args.contains("--done")
    var sid = ProcessInfo.processInfo.environment["CLAUDE_CODE_SESSION_ID"].flatMap { $0.isEmpty ? nil : $0 }
    var event: String?, prompt: String?, cwdPath: String?
    if isatty(0) == 0, let o = try? JSONSerialization.jsonObject(with: FileHandle.standardInput.readData(ofLength: 1 << 20)) as? [String: Any] {
        sid = sid ?? o["session_id"] as? String
        event = o["hook_event_name"] as? String
        if event == "UserPromptSubmit", let s = o["session_id"] as? String, CaptainStore.captain()?.sessionId == s { CaptainStore.stamp(sid: s, pid: Handover.claudePID()) }
        prompt = o["prompt"] as? String
        cwdPath = o["cwd"] as? String
        // T1210014519：PostToolUse＝指令真的跑了 ⇒ 放行單這時才標已用（gate 那邊只記 tried；被別道守衛擋掉的不會有 PostToolUse）
        if event == "PostToolUse", let s = o["session_id"] as? String, o["tool_name"] as? String == "Bash",
           let c = (o["tool_input"] as? [String: Any])?["command"] as? String {
            CaptainInbox.confirmRan(sid: s, command: c, now: Date())
        }
    }
    // 開工卡（T1024033803 ①）：使用者直接下的指令 ⇒ 提醒動手前先發；秘書自己不用（秘書只審不做）；local.json 的 noKickoffRepos（例如 LINE 秘書）不發
    //   距上一道使用者指令超過 10 分鐘＝完整提醒；10 分鐘內＝只在換了任務時才發
    //   使用者打「放行！」／「放行！<單號>」＝放行這個 session 被擋下的指令（寫 board/permits/releases.jsonl）
    // 收尾後只有使用者本人又下指令才不自動 /clear；其他 session／看板的訊息回一段「交接中」提醒（T1026230337）
    // 放行只認「放行！」開頭（ReleaseWord，Keng 11-25）；其他話不記任何放行。其他 session／系統訊息（needsStart 擋掉的 <…> 標籤）不算。
    var hookRejected = false
    let release: CaptainInbox.Decision = {
        guard event == "UserPromptSubmit", let sid, CaptainLink.needsStart(prompt: prompt) else { return .none }
        guard Caller.isHook(of: sid) else { hookRejected = true; return .none }
        return CaptainInbox.typedPrompt(sid: sid, prompt: prompt ?? "", who: NicknameStore.get(sid)?.name ?? "使用者", now: Date())
    }()
    let handoverNote = event == "UserPromptSubmit" ? sid.flatMap { Handover.noteNewPrompt(sid: $0, prompt: prompt) } : nil
    // 11-14 使用者：在終端機回答了，Orbit42「等你回答」的題還掛著 ⇒ 本人在這個 session 打字就清掉（Asks.swift）
    // 11-28 Keng「答了要自動知道」：只有一題就收掉；好幾題對不上的，提醒 AI 自己判斷、自己撤回
    let askNote: String? = {
        guard event == "UserPromptSubmit", let sid else { return nil }
        AskQueue.answeredInTerminal(sid: sid, prompt: prompt, captain: CaptainStore.captain()?.sessionId)
        return AskQueue.leftoverNote(sid: sid, prompt: prompt, orbit: URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path)
    }()
    let startNag: String? = {
        guard event == "UserPromptSubmit", let sid, CaptainLink.needsStart(prompt: prompt) else { return nil }
        let p = (prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch release {
        case .released(let i):
            let who = NicknameStore.get(sid)?.name ?? "使用者"
            if let cap = CaptainStore.captain(), cap.sessionId != sid, let to = Peer.find(cap.sessionId) {
                _ = Peer.send(to: to, text: "【已放行 \(i.id)】使用者在 \(who) 的終端機放行：\(i.text)", fromName: "Orbit42（動作預告）")
            }
            return "使用者剛放行了單號 \(i.id)（\(i.text)）。現在可以再跑一次剛才被擋下的同一個指令（30 分鐘內有效；真的跑成功一次就用掉，被別道關卡擋掉沒跑的可以照原樣再跑）。"
        case .releasedAll(let xs, let asking):
            CaptainInbox.announceAll(xs, asking: asking, except: sid, whereSaid: "在 \(NicknameStore.get(sid)?.name ?? "使用者") 的終端機")
            let mine = xs.filter { $0.sid == sid }.map(\.id)
            return "使用者打了「放行！全部」。" + CaptainInbox.allDetail(xs, asking: asking) + "\n"
                + (mine.isEmpty ? "" : "你自己的是 \(mine.joined(separator: "、"))：現在可以再跑一次剛才被擋下的同一個指令（30 分鐘內有效；真的跑成功一次就用掉，被別道關卡擋掉沒跑的可以照原樣再跑）。")
                + (asking.isEmpty ? "" : "對外的單在 Orbit42 的勾選答案卡上等使用者勾選確認，不要替他答、不要撤回那張卡。")
                + "請把上面的明細照抄回報給使用者。之後才出現的新單不算，照樣要再放行。"
        case .recorded(let k): return "使用者事先放行了：\(k)（30 分鐘內、一次）。"
        case .missed(let m): return m
        case .none:
            // 11-30 T1130160355：像放行的話被身分檢查擋下時要講出來（以前默默變成開工卡，AI 和使用者都不知道為什麼沒放）
            if hookRejected, ReleaseWord.parse(p) != .none {
                return "這句「放行！」沒有生效：Orbit42 認不出這次 hook 是這個 session 的 Claude Code 叫的（記在 board/guard/identity.jsonl）。不要重試、不要繞過；用 SendMessage 告訴秘書，請秘書核對使用者原文後 orbit release。"
            }
            if ReleaseWord.nearMiss(p) { return "這句沒有放行任何東西。" + ReleaseWord.how + "。" }
        }
        guard CaptainStore.captain()?.sessionId != sid, !LocalConfig.current.skipsKickoff(cwd: cwdPath ?? "") else { return nil }
        let last = CaptainLink.lastPrompt(sid)
        CaptainLink.touchPrompt(sid)
        let orbit = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
        if let last, Date().timeIntervalSince(last) < CaptainLink.newTaskGap {
            return CaptainLink.sameTaskContext(orbit: orbit, doing: NicknameStore.get(sid)?.doing)
        }
        return CaptainLink.startContext(orbit: orbit)
    }()
    // 12-08 T1208192213 ①：秘書每收到一則（使用者輸入或跨 session 訊息），把上次看過之後各派工單的變化塞進 context（TaskNews.swift）
    let captainNews: String? = {
        guard event == "UserPromptSubmit", let sid, CaptainStore.captain()?.sessionId == sid else { return nil }
        let now = Date(), xs = TaskNews.current(now: now)
        guard let s = TaskNews.context(xs, orbit: URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path) else { return nil }
        TaskNews.markSeen(Array(Set(xs.map(\.task))), at: now)
        return s
    }()
    let context = [startNag, handoverNote, askNote, captainNews].compactMap { $0 }.joined(separator: "\n")
    let ctx: String? = context.isEmpty ? nil : context
    if let sid, NicknameStore.get(sid) == nil, let ctx {
        print(Nicknames.hookOutput(nil, done: done, event: event, context: ctx))
    }
    if let sid, var n = NicknameStore.get(sid) {
        NicknameStore.touch(sid)
        if CaptainStore.captain()?.sessionId == sid { n.name = Nicknames.captainTitle }      // 秘書的標題與收件地址都只叫「秘書」
        print(Nicknames.hookOutput(n, done: done, event: event, context: ctx, label: WorkLabels.current()[sid]?.line))
        // 做完時 Claude Code 會在 Stop hook 之後把標題改回它自己的 session 標題（10-19 實測：Dora 一閒下來就變回「✳ Handoff 88」），
        // 所以 1.5 秒後直接寫一次 OSC 0 到這個 session 的 tty；閒置時 Claude 不會再動標題
        if done { writeTitleLater(n, done: true, delay: 1.5, label: WorkLabels.current()[sid]?.line) }
    }
    exit(0)
}

/// 過 delay 秒後直接寫 OSC 0 到這個 session 的 tty（Claude Code 會在 hook 之後改標題，所以要晚一點寫）
func writeTitleLater(_ n: Nickname, done: Bool, delay: Double, label: String? = nil) {
    guard let tty = TTYFinder.find()?.tty else { return }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", #"sleep "$SW_DELAY"; printf '\033]0;%s\007' "$SW_TITLE" > "$SW_TTY""#]
    p.environment = ["SW_TITLE": Nicknames.terminalTitle(n, done: done, label: label), "SW_TTY": tty, "SW_DELAY": String(delay)]
    p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try? p.run()
}

/// guard-push 用：跑外部指令拿輸出（git、gh）
func hookRun(_ exe: String, _ a: [String], dir: String?, timeout: Double? = nil) -> (code: Int32, out: String) {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = a
    if let dir { p.currentDirectoryURL = URL(fileURLWithPath: dir) }
    p.standardOutput = pipe; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return (127, "") }
    if let timeout { DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } } }   // gh 卡網路 ⇒ 判不出來＝擋
    let d = pipe.fileHandleForReading.readDataToEndOfFile()     // 先讀完再等，免得輸出塞滿管子卡住
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: d, as: UTF8.self))
}
func hookGit(_ dir: String, _ a: [String]) -> (code: Int32, out: String) { hookRun("/usr/bin/git", ["-C", dir] + a, dir: nil) }

/// 動作預告命中「GitHub 公開發言」時細判：目標全是 Okle42 私有 repo ⇒ 從 hs 拿掉、回 nil；否則留著、回擋的原因（GHGuard）
func ghExempt(_ hs: inout [(rule: CaptainLink.Rule, segment: String)], _ cmd: String, cwd: String) -> String? {
    guard let i = hs.firstIndex(where: { $0.rule.name == GHGuard.ruleName }) else { return nil }
    let why = GHGuard.blockReason(cmd, cwd: cwd, rule: hs[i].rule, git: hookGit, view: { repo in
        let r = hookRun("/opt/homebrew/bin/gh", ["repo", "view", repo, "--json", "isPrivate,owner"], dir: nil, timeout: 8)
        guard r.code == 0, let j = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any],
              let priv = j["isPrivate"] as? Bool, let owner = (j["owner"] as? [String: Any])?["login"] as? String else { return nil }
        return (owner, priv)
    })
    if why == nil { hs.remove(at: i) }
    return why
}

// PreToolUse(Bash) hook：1 樓保全的 push 守門（規則在 Orbit42Core/PushGuard.swift）。不是 git push 就馬上安靜離開。
// 同一個 hook 也做秘書連動②「動作預告」：高風險指令執行前通知秘書（不阻擋，規則在 Orbit42Core/CaptainLink.swift）
if args.first == "guard-push" {
    guard isatty(0) == 0, let o = try? JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile()) as? [String: Any],
          let cmd = (o["tool_input"] as? [String: Any])?["command"] as? String else { exit(0) }
    // 11-28 B 組⑥：gh 留言／LINE／寄信 的內容掃密鑰（擋）與個資（警告＋遮好的版本），規則在 OutboundScan.swift
    if !isReviewer {
        let hits = OutboundScan.check(cmd, cwd: o["cwd"] as? String ?? FileManager.default.currentDirectoryPath,
                                      keywords: PushGuard.list(PushGuard.dir.appendingPathComponent("keywords.txt")),
                                      read: { try? String(contentsOfFile: $0, encoding: .utf8) })
        if !hits.isEmpty {
            let sid = o["session_id"] as? String
            let acked = !hits.contains(where: \.blocked) && OutboundScan.acknowledged(OutboundScan.fingerprint(cmd, session: sid))
            OutboundScan.log(hits, session: sid, released: acked)
            if let out = OutboundScan.hookOutput(hits, acked: acked) { print(out); exit(0) }
        }
    }
    // T1201223327：orbit sat（開新衛星）只有秘書能用；讀不到是哪個 session 叫的 ⇒ 直接擋（下面整段要有 session_id 才會檢查）
    if !isReviewer, CaptainLink.satGate(cmd, sid: o["session_id"] as? String, captain: CaptainStore.captain()?.sessionId) == .deny {
        let o: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PreToolUse", "permissionDecision": "deny",
                                                       "permissionDecisionReason": "⛔️ orbit sat（開新衛星）只有秘書能用；這次讀不到是哪個 session 在叫，所以擋下。要開新組員請交給秘書。"]]
        print(String(decoding: (try? JSONSerialization.data(withJSONObject: o)) ?? Data(), as: UTF8.self))
        exit(0)
    }
    if !isReviewer, let sid = o["session_id"] as? String, CaptainStore.captain()?.sessionId != sid {   // 秘書自己不擋不預告（秘書只審不做）
        var hs = CaptainLink.hits(cmd, rules: CaptainLink.loadRules())
        let ghWhy = ghExempt(&hs, cmd, cwd: o["cwd"] as? String ?? FileManager.default.currentDirectoryPath)
        // 12-08 T1208193927 ①：--help、唯讀 orbit 子指令、刪這個 session 自己剛建（git 沒追蹤）的檔 ⇒ 不擋，只記秘書收件匣（HarmlessGate.swift）
        if hs.contains(where: { $0.rule.block && HarmlessGate.relaxes($0.rule.name) }) {
            let probe = HarmlessGate.liveProbe(cwd: o["cwd"] as? String ?? FileManager.default.currentDirectoryPath, sid: sid, transcript: o["transcript_path"] as? String)
            let all = hs, r = HarmlessGate.relax(cmd, hits: hs, probe: probe)
            if !r.relaxed.isEmpty {
                hs = r.kept
                CaptainInbox.save(CaptainInboxItem(id: CaptainInbox.newID(.notice), kind: .notice, at: Date(), sid: sid, name: NicknameStore.get(sid)?.name ?? String(sid.prefix(8)),
                                                   project: CaptainStore.roster()?.entries.first { $0.sessionId == sid }?.project,
                                                   kinds: r.relaxed.map { $0.rule + "（無害，直接放行）" },
                                                   text: CaptainLink.hitSummary(cmd, all.filter { h in r.relaxed.contains { $0.rule == h.rule.name } }) + "｜" + r.relaxed.map(\.why).joined(separator: "；")))
            }
        }
        let hits = hs.map(\.rule)
        if !hits.isEmpty {
            let now = Date(), fp = CaptainLink.blockFingerprint(cmd, rules: hs.map(\.rule))
            let project = CaptainStore.roster()?.entries.first { $0.sessionId == sid }?.project
            let name = NicknameStore.get(sid)?.name ?? String(sid.prefix(8))
            let blocks = hits.filter(\.block), notices = hits.filter { !$0.block }
            // 放行單只查一次：consume 會把單記成已用，兩個分支各查一次的話，第一次用掉、第二次查不到又開新單（B3PZF→BQYPM）
            let released = !blocks.isEmpty && CaptainInbox.consume(sid: sid, fingerprint: fp, now: now, command: cmd)
            if !blocks.isEmpty, !released,
               let pre = CaptainInbox.usePreapproval(sid: sid, rules: blocks.map(\.name), now: now) {
                // 使用者事先放行（放行！種類）：記成已放行＋已用、通知秘書，照常往下跑
                let base = CaptainInbox.waiting(sid: sid, fingerprint: fp, now: now) ?? CaptainInboxItem(id: CaptainInbox.newID(.block), kind: .block, at: now, sid: sid, name: name,
                                                                                               project: project, kinds: hits.map(\.name), text: CaptainLink.hitSummary(cmd, hs), fingerprint: fp)
                var item = CaptainInbox.releaseByAnswer(base, answer: pre, now: now)
                if let cap = CaptainStore.captain(), let to = Peer.find(cap.sessionId),
                   case .success = Peer.send(to: to, text: "【已放行 \(item.id)】\(CaptainLink.label(name, project))：使用者事先放行「\(pre.answer)」・\(item.text)", fromName: "Orbit42（動作預告）") {
                    item.delivered = true; CaptainInbox.save(item)
                }
            } else if !blocks.isEmpty, !released {
                // 擋下等放行：同一個指令重試不再開新單；第一次立即送秘書（不在線就留在收件匣）
                var item = CaptainInbox.waiting(sid: sid, fingerprint: fp, now: now) ?? CaptainInboxItem(id: CaptainInbox.newID(.block), kind: .block, at: now, sid: sid, name: name,
                                                                                               project: project, kinds: hits.map(\.name), text: CaptainLink.hitSummary(cmd, hs) + (ghWhy.map { "（\($0)）" } ?? ""), fingerprint: fp)
                if CaptainLink.pushNow(item), let cap = CaptainStore.captain(), let to = Peer.find(cap.sessionId),
                   case .success = Peer.send(to: to, text: CaptainLink.blockText(item), fromName: "Orbit42（動作預告）") { item.delivered = true }
                CaptainInbox.save(item)
                let o: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": CaptainLink.denyReason(item)]]
                print(String(decoding: (try? JSONSerialization.data(withJSONObject: o)) ?? Data(), as: UTF8.self))
                exit(0)
            }
            // 不擋的：只進收件匣，不叫醒秘書（11-24）
            if !notices.isEmpty {
                CaptainInbox.save(CaptainInboxItem(id: CaptainInbox.newID(.notice), kind: .notice, at: now, sid: sid, name: name, project: project,
                                                   kinds: notices.map(\.name), text: CaptainLink.hitSummary(cmd, hs.filter { !$0.rule.block })))
            }
        }
    }
    guard cmd.contains("push") || cmd.contains("git") else { exit(0) }       // git 也要看：alias（git p）指令裡可能沒有 push 字樣（T1209203508）
    let git: PushGuard.Git = hookGit
    let calls = PushGuard.calls(command: cmd, cwd: o["cwd"] as? String ?? FileManager.default.currentDirectoryPath).compactMap { PushGuard.resolve($0, git: git) }
    if calls.isEmpty { exit(0) }
    let sid = o["session_id"] as? String
    let kw = PushGuard.list(PushGuard.dir.appendingPathComponent("keywords.txt"))
    let strict = PushGuard.list(PushGuard.dir.appendingPathComponent("strict-repos.txt"))
    var evs: [PushEvent] = [], gated: [String] = []
    for c in calls {
        var e = PushGuard.check(c, git: git, keywords: kw, strict: strict)
        e.session = sid; e.name = sid.flatMap { NicknameStore.get($0)?.name }
        if e.verdict == .block {
            let xs = PushGuard.allows()
            let rest = PushGuard.apply(&e, allows: xs, now: Date())
            if rest != xs { PushGuard.saveAllows(rest) }
        }
        // 11-28 資安體檢第 12 項：內容被擋（金鑰、客戶資料）⇒ 走動作預告的放行單，Keng 打「放行！單號」才推
        if e.verdict == .block, let sid {
            let now = Date(), repo = e.repo, name = e.name ?? String(sid.prefix(8))
            let project = CaptainStore.roster()?.entries.first { $0.sessionId == sid }?.project
            let why = PushGuard.gate(&e, consume: { CaptainInbox.consume(sid: sid, fingerprint: $0, now: now, command: cmd) }, open: { fp, text in
                var item = CaptainInbox.waiting(sid: sid, fingerprint: fp, now: now)
                    ?? CaptainInboxItem(id: CaptainInbox.newID(.block), kind: .block, at: now, sid: sid, name: name, project: project,
                                        kinds: ["push 掃到密鑰／客戶資料"], text: "\(repo)：\(text)", fingerprint: fp)
                if !item.delivered, CaptainLink.pushNow(item), let cap = CaptainStore.captain(), let to = Peer.find(cap.sessionId),
                   case .success = Peer.send(to: to, text: CaptainLink.blockText(item), fromName: "Orbit42（push 保全）") { item.delivered = true }
                CaptainInbox.save(item)
                return item.id
            })
            if let why { gated.append(why) }
        }
        PushGuard.append(e)
        evs.append(e)
    }
    if !gated.isEmpty {
        let other = evs.filter { $0.verdict == .block && $0.contentOnly != true }.flatMap(\.reasons)
        let text = gated.joined(separator: "\n\n") + (other.isEmpty ? "" : "\n另外還有不能用放行解決的：\n" + other.map { "・" + $0 }.joined(separator: "\n"))
        let o: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": text]]
        print(String(decoding: (try? JSONSerialization.data(withJSONObject: o)) ?? Data(), as: UTF8.self))
        exit(0)
    }
    if let out = PushGuard.hookOutput(evs) { print(out) }
    exit(0)
}

// 動作預告的分類試算（不擋、不送、不寫檔；改 preview.tsv 後驗規則用）：orbit preview-check "<指令>"
if args.first == "preview-check" {
    for c in args.dropFirst() {
        var hs = CaptainLink.hits(c, rules: CaptainLink.loadRules())
        let gh = ghExempt(&hs, c, cwd: FileManager.default.currentDirectoryPath)
        print((hs.isEmpty ? "不擋" : hs.map { ($0.rule.block ? "擋：" : "告：") + $0.rule.name }.joined(separator: "、")) + "\t" + (hs.isEmpty ? CaptainLink.summary(c) : CaptainLink.hitSummary(c, hs)) + (gh.map { "（\($0)）" } ?? ""))
    }
    exit(0)
}

// PermissionRequest hook：把要求寫給Orbit42，等你在收件匣按「允許／一律允許／拒絕」（規則與實測在 Orbit42Core/Permit.swift）。
// 終端機的對話框照常出現；先在終端機答了、AI 結束、等超過一小時，就安靜離開（不回 decision，交還給終端機）。
if args.first == "permit" {
    if isReviewer || isatty(0) != 0 { exit(0) }
    guard let o = try? JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile()) as? [String: Any],
          // AskUserQuestion／ExitPlanMode 也走這條：收件匣顯示題目選項／計畫內容，回答時改 updatedInput（10-25，Permit.swift）。
          // 10-22 曾因為收件匣只會顯示「要用 AskUserQuestion，可以嗎？」＋一坨 JSON 而排除
          let req = Permit.request(hook: o, pid: TTYFinder.find()?.pid), Permit.write(req) else { exit(0) }
    let reqPath = strdup(Permit.requestURL(req.id).path)!
    signal(SIGTERM) { _ in if let p = permitReqPath { unlink(p) }; _exit(0) }
    permitReqPath = UnsafePointer(reqPath)
    let input = o["tool_input"] as? [String: Any] ?? [:]
    // 終端機先答了沒：看 transcript 出現這個 tool_use 的 tool_result。新 session 第一次跳權限時檔案可能還沒寫出來（10-21 實測），每輪重試開檔；
    // 開得到時就在的內容只用來找 tool_use id，「任何 tool_result 都算」的退路只看 hook 開始之後新增的
    let tpath = o["transcript_path"] as? String
    var transcript: FileHandle?
    var seen = Data(), fresh = Data()
    var offset: UInt64 = 0
    var useId: String?
    let start = Date()
    while Date().timeIntervalSince(start) < Permit.maxWait {
        if let a = Permit.readAnswer(req.id) {
            print(Permit.hookOutput(a, request: req))
            Permit.remove(req.id); exit(0)
        }
        if !FileManager.default.fileExists(atPath: Permit.requestURL(req.id).path) { exit(0) }
        if let p = req.pid, kill(p, 0) != 0, errno == ESRCH { break }
        if transcript == nil, let tpath, let t = FileHandle(forReadingAtPath: tpath) {
            transcript = t
            let end = t.seekToEndOfFile(), from = end > 2 << 20 ? end - (2 << 20) : 0
            t.seek(toFileOffset: from)
            seen = t.readData(ofLength: Int(end - from)); offset = end
        }
        if let t = transcript {
            let end = t.seekToEndOfFile()
            if end > offset {
                t.seek(toFileOffset: offset)
                let d = t.readData(ofLength: Int(end - offset))
                offset = end; seen.append(d); fresh.append(d)
                if seen.count > 4 << 20 { seen = seen.suffix(2 << 20) }
            }
            if useId == nil { useId = Permit.toolUseId(transcript: seen, tool: req.tool, input: input) }
            if let id = useId, Permit.resolved(appended: seen, toolUseId: id) { break }      // 終端機那邊答了
            if useId == nil, Date().timeIntervalSince(start) > 5, Permit.resolved(appended: fresh, toolUseId: nil) { break }
        }
        usleep(400_000)
    }
    Permit.remove(req.id)
    exit(0)
}

// 排隊中的 --ask（Asks.swift）：列出／撤回。只看得到、撤得掉自己這個 session 的
if args.first == "asks" {
    guard let sid = ProcessInfo.processInfo.environment["CLAUDE_CODE_SESSION_ID"], !sid.isEmpty else {
        FileHandle.standardError.write(Data("orbit asks：找不到 CLAUDE_CODE_SESSION_ID（要在 Claude Code 裡跑）\n".utf8)); exit(1)
    }
    if let why = Caller.check(sid) { FileHandle.standardError.write(Data("orbit asks：\(why)（已記錄）\n".utf8)); exit(1) }
    // 11-28 只看不撤：哪些題看板會當成「已在別處處理」自動撤（StaleAsks.swift；cwd 用 session 啟動的資料夾，看板用最後做事的資料夾）
    if args.count >= 2, args[1] == "stale" {
        let all = AskQueue.all(), tasks = CaptainStore.tasks()
        let cdir = Paths.supportDir.appendingPathComponent("board/cards", isDirectory: true)
        let cards = all.keys.reduce(into: [String: SelfReport]()) { m, s in
            m[s] = (try? Data(contentsOf: cdir.appendingPathComponent(s + ".json"))).flatMap { try? BoardJSON.decoder.decode(SelfReport.self, from: $0) }
        }
        let cwd = Dictionary(Peer.sessions().map { ($0.sessionId, $0.cwd) }, uniquingKeysWith: { a, _ in a })
        let names = NicknameStore.all().mapValues(\.name)
        var hits = StaleAsks.closedTasks(asks: all, tasks: tasks)
        for (s, xs) in all.sorted(by: { $0.key < $1.key }) {
            for q in AskQueue.live(xs, now: Date()) where !hits.contains(where: { $0.ask.id == q.id }) {
                if let why = StaleAsks.shipped(q, card: cards[s], cwd: cwd[s], installed: nil, git: SystemGit()) { hits.append(.init(sid: s, ask: q, why: why)) }
            }
        }
        if hits.isEmpty { print("（沒有會被自動撤的題）") }
        for h in hits { print("\(names[h.sid] ?? String(h.sid.prefix(8)))\t\(h.ask.id)\t\(h.ask.ask.prefix(60))\n\t→ \(StaleAsks.boardNote(h))") }
        exit(0)
    }
    if args.count >= 2, args[1] == "withdraw" {
        guard args.count >= 3 else { FileHandle.standardError.write(Data("用法：orbit asks withdraw <編號|all>\n".utf8)); exit(1) }
        let n = AskQueue.withdraw(sid: sid, id: args[2])
        print(n == 0 ? "沒有撤掉任何題（orbit asks 看編號）" : "已撤回 \(n) 題")
        exit(0)
    }
    let xs = AskQueue.live(AskQueue.load(sid), now: Date())
    if xs.isEmpty { print("（沒有排隊中的問題）") }
    let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"
    for q in xs { print("\(q.id)\t\(f.string(from: q.at))\t\(q.ask)") }
    exit(0)
}

// 11-22 職稱：`orbit role 秘書`（設自己的）、`orbit role --clear`、`orbit role --for <英文名> 審核員`（設別人的）
// 畫面上有職稱就顯示職稱，沒有就「專案 · 任務」；英文名只當收件地址
if args.first == "role" {
    var rest = Array(args.dropFirst()), target = ProcessInfo.processInfo.environment["CLAUDE_CODE_SESSION_ID"]
    if rest.first == "--for", rest.count >= 2 {
        let who = rest[1]; rest.removeFirst(2)
        let names = NicknameStore.all()
        let live = NicknameStore.liveSessions()
        let hit = ShortName.match(who, among: live.map { ($0.sessionId, $0.name) }, nick: names.mapValues(\.name), captain: CaptainStore.captain()?.sessionId)
        guard hit.count == 1 else { FileHandle.standardError.write(Data("找不到（或不只一個）叫 \(who) 的 session\n".utf8)); exit(1) }
        target = hit[0]
    }
    guard let sid = target, !sid.isEmpty else { FileHandle.standardError.write(Data("用法：orbit role <職稱>｜--clear｜--for <英文名> <職稱>（要在 Claude Code 裡跑，或用 --for）\n".utf8)); exit(1) }
    let role = rest.first == "--clear" ? nil : rest.joined(separator: " ")
    let n = NicknameStore.setRole(sid, role)
    print(n.role.map { "\(n.name) 的職稱設為「\($0)」：畫面上會顯示這個" } ?? "\(n.name) 的職稱已清掉：畫面上改顯示「專案 · 任務」")
    exit(0)
}

if args.first == "names" {
    let names = NicknameStore.all()
    let rows = NicknameStore.liveSessions().sorted { (names[$0.sessionId]?.name ?? "~") < (names[$1.sessionId]?.name ?? "~") }
    let labels = WorkLabels.current()
    let owned = SessionHost.shared.boardLiveIds()     // Orbit42持有的 sdk-cli session 也列
    for r in rows where r.entrypoint != "sdk-cli" || owned.contains(r.sessionId) {
        let n = names[r.sessionId]
        print("\(n?.name ?? "（還沒取名）")\t\(r.name ?? "-")\t\(labels[r.sessionId]?.line ?? "待命")\t\(n?.doing ?? "（還沒報任務）")")
    }
    exit(0)
}

if args.first == "web" {
    exit(WebCLI.run(args))
}

if args.first == "cost" {
    exit(CostCLI.run(args))
}
if args.first == "downloads" {
    exit(DownloadsCLI.run(args))
}
if args.first == "usage" {
    exit(UsageCLI.run(args))
}
// 12-02 T1202160349：orbit front [--last N] [--json]  最近幾次換前景（App、Space、Orbit42 內部視窗）、原因、誰叫的（front.log）
if args.first == "front" {
    var n = 20, json = false
    var i = 1
    while i < args.count {
        if args[i] == "--last", i + 1 < args.count, let v = Int(args[i + 1]) { n = v; i += 2; continue }
        if args[i] == "--json" { json = true; i += 1; continue }
        FileHandle.standardError.write(Data("用法：orbit front [--last N] [--json]\n".utf8)); exit(2)
    }
    let rows = FrontLog.last(n)
    if rows.isEmpty { print("還沒有紀錄（\(FrontLog.url.path)）"); exit(0) }
    if json { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]; print(String(decoding: (try? e.encode(rows)) ?? Data(), as: UTF8.self)) }
    else { for r in rows { print(FrontLog.human(r)) } }
    exit(0)
}
// 12-06 Orbit42 自帶的 Claude 狀態列：讀 stdin 的 JSON，存額度快照、context 用量，印 Context 刻度（StatusLineSave.swift）
if args.first == "statusline" {
    print(StatusLineSave.handle(input: FileHandle.standardInput.readDataToEndOfFile(), claudeDir: StatusLineSave.defaultClaudeDir))
    exit(0)
}
// 12-06 cool42 併進 Orbit42（P3）：cool 子指令（status|check|wait|top|doctor|hook|mcp|key…）轉給 App 包裡的 orbit-cool（CoolCLI.swift）
if args.first == "cool" {
    exit(CoolCLI.run(args))
}
if args.first == "3d" {
    exit(View3DCLI.run(args))
}
if args.first == "triage" {
    exit(TriageCLI.run(args))
}
if args.first == "learn" {
    exit(LearnCLI.run(args))
}
if args.first == "skill" {
    exit(SkillCLI.run(args))
}
if args.first == "b1" {
    exit(B1CLI.run(args))
}

// 11-28 OpenJarvis 升級 A 組：個人資料搜尋、語音晨報（PersonalCLI.swift）
if args.first == "search" { exit(PersonalCLI.search(args)) }
if args.first == "morning" { exit(PersonalCLI.morning(args)) }

if args.first == "seccheck" {
    exit(SecCheckCLI.run(args, orbit: URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path))
}

if ["captain", "roster", "task", "tasks", "release", "void"].contains(args.first ?? "") {
    exit(CaptainCLI.run(args, orbit: URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path))
}

guard args.first == "emit", args.count >= 2, let event = WorkEvent(rawValue: args[1]) else { usage() }
args.removeFirst(2)

var agent = "generic"
var ttyOverride: String?
var pidOverride: Int32?
while let a = args.first {
    args.removeFirst()
    switch a {
    case "--agent": agent = args.first ?? agent; if !args.isEmpty { args.removeFirst() }
    case "--tty": ttyOverride = args.first; if !args.isEmpty { args.removeFirst() }
    case "--pid": pidOverride = args.first.flatMap { Int32($0) }; if !args.isEmpty { args.removeFirst() }   // the AI process (liveness)
    default: break
    }
}

let found = ttyOverride.map { TTYFinder.Found(tty: $0, pid: getppid()) } ?? TTYFinder.find()
guard var found else { exit(0) }                       // not in a terminal: nothing to light up
if let p = pidOverride { found = TTYFinder.Found(tty: found.tty, pid: p) }
guard let line = try? WireMessage(event: event, tty: found.tty, agent: agent, pid: found.pid).encodedLine() else { exit(0) }

// Unix socket, non-blocking connect with a hard deadline.
let fd = socket(AF_UNIX, SOCK_STREAM, 0)
guard fd >= 0 else { exit(0) }
var on: Int32 = 1
setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
_ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

var addr = sockaddr_un()
addr.sun_family = sa_family_t(AF_UNIX)
let path = Paths.socket.path
guard path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { exit(0) }
withUnsafeMutableBytes(of: &addr.sun_path) { buf in
    path.utf8.enumerated().forEach { buf[$0.offset] = $0.element }
}
let rc = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
}
if rc != 0 {
    guard errno == EINPROGRESS else { close(fd); exit(0) }    // no agent running: fine
    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
    guard poll(&pfd, 1, 200) == 1 else { close(fd); exit(0) }
}
line.withUnsafeBytes { _ = write(fd, $0.baseAddress, line.count) }
close(fd)
exit(0)
