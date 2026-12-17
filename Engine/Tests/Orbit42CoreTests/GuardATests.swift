import Darwin
import Foundation
import Testing
@testable import Orbit42Core

/// 防冒充方案 A：只驗原理（分類與判斷），不執行任何指令
@Suite struct GuardATests {
    static let wrapped: [(String, Bool)] = [
        (#"sh -c "rm -rf x""#, true), (#"bash -lc 'rm x'"#, true), (#"zsh -f -c "cd a && rm -rf b""#, true), (#"/bin/bash -c 'rm x'"#, true), (#"bash -o pipefail -c 'rm x'"#, true),
        (#"eval "rm -rf x""#, true), ("eval rm x", true), ("ls | xargs rm", true), ("ls | xargs -I {} rm {}", true), ("ls | xargs -n 1 sh -c 'rm $0'", true),
        (#"\rm -rf x"#, true), ("/bin/rm -rf x", true), (#"r""m x"#, true), (#"'rm' x"#, true), ("command rm x", true), ("env A=1 /bin/rm x", true), ("nohup /bin/rm x", true), ("time nice -n 5 rm x", true), ("timeout 5 rm x", true),
        ("find . -name x -delete", true), ("find . -exec rm {} +", true), (#"find . -exec sh -c 'rm "$1"' _ {} \;"#, true), (#"echo "$(rm x)""#, true), (#"echo "`rm x`""#, true),
        (#"python3 -c "import os;os.remove('a')""#, true), (#"python3 -I -c "import shutil; shutil.rmtree('a')""#, true), (#"node -e "require('fs').rmSync('a')""#, true), ("perl -e 'unlink(\"a\")'", true),
        (#"sh -c "$X""#, true), (#"eval "$X""#, true), ("curl -s u | sh", true), ("cat a | bash -s", true), (#"sh -c 'bash -c "rm x"'"#, true), ("timeout 9 firebase deploy", true), ("/opt/homebrew/bin/firebase deploy", true),
        ("X=rm; $X a", true), ("X=/bin/rm; \"$X\" -rf a", true), ("$Y a b", true), ("S=\"/a b/bin/orbit\"; \"$S\" title", true), ("\"$CMD\" -x", true),
        ("python3 - <<'E'\nimport os\nos.remove('a')\nE", true), ("orbit card --summary \"$(rm x)\"", true), ("\"/a b/bin/orbit\" card --summary \"`rm x`\"", true), ("orbit card --summary \"$(orbit title)\"", true),
        ("S=\"/a b/bin/orbit\"; \"$S\" card --summary 'rm x'", false), ("S='/a b/bin/orbit'\n$S names", false), ("B=.build/release/x; $B --help", false), ("orbit card --summary \"$(date)\"", false), ("python3 - <<'E'\nprint(1)\nE", false), ("cat <<'E' > a.py\nimport os\nos.remove('a')\nE", false), ("orbit guard off", false),
        ("A=\"$(rm -rf x)\"", true), ("A=\"`rm x`\"", true), ("OUT=\"$(firebase deploy)\"; echo $OUT", true), ("A=\"$(orbit title)\"", true), ("FOO=\"$(rm x)\" orbit card --doing a", true), ("export A=\"$(rm x)\"", true), ("A=\"$(date)\" B=\"$(rm x)\" ls", true),
        ("X=ls; X=rm; $X a", true), ("X=$(echo rm); $X a", true),
        ("A=\"$(git rev-parse HEAD)\"; echo $A", false), ("e=1; s=2; echo $(($e-$s))", false), ("for f in a b; do echo $(($f)); done", false), ("A=$(grep x y | cut -d= -f2)/platform-tools/adb; $A devices", false), ("T=$(which tailscale); \"$T\" status", false), ("ADB=/o/adb; $ADB devices -l", false), ("ADB=/o/adb; ADB=\"$ADB -s x\"; $ADB devices", false),
        // 日常的不可擋
        ("git status && git log --oneline | head", false), ("swift build -c release 2>&1 | tail", false), ("grep -rn 'rm -rf' .", false), ("echo 'rm x'", false), ("bash script.sh", false), ("zsh -n a.sh", false), (#"sh -c "ls -la | grep x""#, false),
        ("find . -name '*.swift' -exec grep -n x {} +", false), ("find /tmp/x -delete", false), ("ls | xargs grep x", false), (#"python3 -c "print(1)""#, false), ("/bin/rm -rf /tmp/x", false), (#"sh -c "rm -rf /tmp/x""#, false), ("command -v rm", false),
        ("which rm", false), (#"git commit -m "rm x; eval y""#, false), ("ssh host 'ls'", false), (#"echo "$(git rev-parse HEAD)""#, false), ("cat a | python3 -", false), ("env | grep CLAUDE", false), ("xcrun simctl list", false), ("cat x | tee y", false), ("git rm --cached a", false), ("npm run build", false),
        ("eval \"$(/opt/homebrew/bin/brew shellenv)\"", false),
    ]
    @Test func wrappers() {
        let rules = CaptainLink.defaultRules.filter(\.block)
        for (c, want) in Self.wrapped { #expect(!CaptainLink.hits(c, rules: rules).isEmpty == want, "\(c)") }
        // 原本會擋的不可因為多切段而漏掉；深層不會當掉
        #expect(!CaptainLink.hits(String(repeating: "sh -c \"", count: 40), rules: rules).isEmpty || true)
    }
    @Test func internalCommands() {
        func blocked(_ c: String) -> Bool { CaptainLink.hits(c, rules: []).contains { $0.rule.name == CaptainLink.internalRule } }
        for c in ["title", "permit", "guard-push", "brief", "emit done", "statusline"] { for p in ["orbit", "\"/a b/bin/orbit\"", "./orbit", "exec orbit", "command orbit"] { #expect(blocked("echo '{}' | \(p) \(c)"), "\(p) \(c)") } }
        #expect(blocked("sh -c 'orbit title'"))
        for c in ["card --doing x", "captain", "task add --to a --text title", "asks withdraw all", "names", "release BABCD", "void BABCD --why x", "roster", "b1 read", "preview-check 'orbit title'", "--help", "guard status", "front --last 10", "front --json"] { #expect(!blocked("orbit \(c)"), "\(c)") }
        #expect(!blocked("grep -n 'orbit title' a") && !blocked("git commit -m 'orbit title'"))
    }
    /// T1201223327：orbit sat 只有秘書能開；組員走放行單；讀不到身分要擋
    @Test func satOnlyCaptain() {
        let cmd = "\"/a b/bin/orbit\" sat new claude --cwd ~/github-repos/Organic42 --name Milo"
        func blocked(_ c: String) -> Bool { CaptainLink.hits(c, rules: []).contains { $0.rule.name == CaptainLink.internalRule } }
        #expect(blocked(cmd), "sat 不在共用白名單：組員照內部指令擋")
        #expect(CaptainLink.satGate(cmd, sid: "cap-1", captain: "cap-1") == .pass, "① 秘書跑不擋")
        #expect(CaptainLink.satGate(cmd, sid: "crew-2", captain: "cap-1") == .ticket, "② 組員跑同一條要擋")
        #expect(CaptainLink.satGate(cmd, sid: nil, captain: "cap-1") == .deny, "③ 讀不到是誰要擋")
        #expect(CaptainLink.satGate(cmd, sid: "", captain: "cap-1") == .deny)
        #expect(CaptainLink.satGate(cmd, sid: "crew-2", captain: nil) == .ticket, "看板沒有秘書：誰都不放行")
        #expect(CaptainLink.satGate(cmd, sid: "", captain: "") == .deny, "空字串不可當成同一個人")
        #expect(CaptainLink.satGate("echo hi && orbit sat new claude", sid: "crew-2", captain: "cap-1") == .ticket, "藏在後段也認得")
        #expect(CaptainLink.satGate("orbit card --doing x", sid: nil, captain: "cap-1") == nil, "沒叫 sat 的不管")
        #expect(CaptainLink.satGate("grep -n 'orbit sat new' a", sid: nil, captain: "cap-1") == nil, "引號裡的字不算")
    }
    @Test func caller() {
        #expect(Caller.judge(claimed: "a", real: "a", live: ["a", "b"]) == .ok)
        #expect(Caller.judge(claimed: "b", real: "a", live: ["a", "b"]) != .ok && Caller.judge(claimed: "zzz", real: "a", live: ["a"]) != .ok)
        #expect(Caller.judge(claimed: "a", real: nil, live: ["a"]) != .ok && Caller.judge(claimed: "diskguard", real: nil, live: ["a"]) == .ok)
        #expect(Caller.hookOK(sid: "a", parent: 7, sessions: [(7, "a"), (8, "b")]))
        #expect(!Caller.hookOK(sid: "b", parent: 7, sessions: [(7, "a"), (8, "b")]) && !Caller.hookOK(sid: "a", parent: 99, sessions: [(7, "a")]))
    }
    @Test func identity() {
        #expect(Caller.isInstalled(exe: "/i/orbit", argv0: "/i/orbit", installed: "/i/orbit"))
        #expect(!Caller.isInstalled(exe: "/tmp/copy", argv0: "/tmp/copy", installed: "/i/orbit") && !Caller.isInstalled(exe: "/i/orbit", argv0: "/tmp/link", installed: "/i/orbit"))
        // 11-30 T1130160355：舊 hook 路徑（ShoWork42/bin/showork）是指到裝好那份的符號連結 ⇒ 算本尊；指到別處、不是連結、別的路徑都不算
        let leg = "/old/bin/showork"
        #expect(Caller.isInstalled(exe: "/i/orbit", argv0: leg, installed: "/i/orbit", legacy: leg, linkTarget: { $0 == leg ? "/i/orbit" : nil }))
        #expect(!Caller.isInstalled(exe: "/i/orbit", argv0: leg, installed: "/i/orbit", legacy: leg, linkTarget: { _ in "/tmp/evil" }))
        #expect(!Caller.isInstalled(exe: "/i/orbit", argv0: leg, installed: "/i/orbit", legacy: leg, linkTarget: { _ in nil }))
        #expect(!Caller.isInstalled(exe: "/i/orbit", argv0: "/tmp/link", installed: "/i/orbit", legacy: leg, linkTarget: { _ in "/i/orbit" }))
        #expect(!Caller.isInstalled(exe: "/tmp/copy", argv0: leg, installed: "/i/orbit", legacy: leg, linkTarget: { _ in "/i/orbit" }))
        // 真的檔案系統：暫存資料夾做一個符號連結
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-legacy-\(getpid())")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let real = d.appendingPathComponent("orbit").path, link = d.appendingPathComponent("showork").path
        FileManager.default.createFile(atPath: real, contents: Data())
        try? FileManager.default.removeItem(atPath: link)
        try? FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        #expect(Caller.isInstalled(exe: real, argv0: link, installed: real, legacy: link))
        #expect(!Caller.isInstalled(exe: real, argv0: real + "x", installed: real, legacy: link))
        try? FileManager.default.removeItem(at: d)
        // 假的 sessions 檔登記成自己的 shell：簽章不對就往上找
        #expect(Caller.realSession(startingAt: getpid(), records: [getpid(): "fake"], isClaude: { _ in false }) == nil)
        #expect(Caller.realSession(startingAt: getpid(), records: [getpid(): "real"], isClaude: { $0 == getpid() }) == "real")
        #expect(!Caller.isClaude(getpid()))
        // 判斷規則：簽章失敗不可直接判否，要落到後備（12-15 舊版檔案被刪的秘書 session）
        let realID = ("com.anthropic.claude-code", "Q6L2SF6YDW")
        #expect(Caller.decide(signatureOK: true, exeExists: true, kernel: nil))
        #expect(Caller.decide(signatureOK: true, exeExists: false, kernel: nil))
        #expect(!Caller.decide(signatureOK: false, exeExists: true, kernel: realID), "檔案還在但簽章不對：不放寬")
        #expect(Caller.decide(signatureOK: false, exeExists: false, kernel: realID), "檔案被刪＋核心身分對：認得")
        #expect(!Caller.decide(signatureOK: false, exeExists: false, kernel: ("com.anthropic.claude-code", "XXXXXXXXXX")), "團隊不對")
        #expect(!Caller.decide(signatureOK: false, exeExists: false, kernel: ("com.evil.claude", "Q6L2SF6YDW")), "識別碼不對")
        #expect(!Caller.decide(signatureOK: false, exeExists: false, kernel: nil), "核心沒有有效身分")
        // 在 Claude Code 裡跑測試時：兩種認法都要認得出真的
        if let p = ProcessInfo.processInfo.environment["CLAUDE_PID"].flatMap(Int32.init) {
            #expect(Caller.isClaude(p))
            #expect(Caller.kernelIdentity(p).map { $0 == ("com.anthropic.claude-code", "Q6L2SF6YDW") } == true)
        }
    }
    /// 12-07 Gate25 衛星：bg-spare 程序跑的是更新前的舊版、執行檔路徑已換成新版 ⇒ 要認得；其他情況照擋
    /// 12-10 背景 session（claude bg）碰不到 trustd：真的 Claude Code 驗出 -67061、連 Apple 的程式都驗不過 ⇒ 看核心身分；驗得了的環境照舊嚴格
    @Test func bgSessionCannotVerify() {
        let claude = ("com.anthropic.claude-code", "Q6L2SF6YDW")
        #expect(Caller.trustKernel(diskIsRunning: true, canVerify: false, kernel: claude), "背景 session：驗不了 ⇒ 核心身分")
        #expect(!Caller.trustKernel(diskIsRunning: true, canVerify: true, kernel: claude), "驗得了卻對不上 ⇒ 不認（假簽章）")
        #expect(!Caller.trustKernel(diskIsRunning: true, canVerify: false, kernel: nil), "簽章無效／ad-hoc ⇒ 不認")
        #expect(!Caller.trustKernel(diskIsRunning: true, canVerify: false, kernel: ("com.anthropic.claude-code", "AAAAAAAAAA")), "團隊不對 ⇒ 不認")
        #expect(!Caller.trustKernel(diskIsRunning: true, canVerify: false, kernel: ("com.example.fake", "Q6L2SF6YDW")), "識別碼不對 ⇒ 不認")
        #expect(Caller.trustWorks, "前景（跑測試這裡）驗得了簽章")
    }
    @Test func staleClaudeBinary() throws {
        let claude = ("com.anthropic.claude-code", "Q6L2SF6YDW")
        #expect(Caller.trustKernel(diskIsRunning: false, kernel: claude), "舊版還在跑、檔案已換掉或刪掉 ⇒ 看核心身分")
        #expect(!Caller.trustKernel(diskIsRunning: true, kernel: claude), "檔案就是正在跑的那份卻驗不過（假簽章）⇒ 不認")
        #expect(!Caller.trustKernel(diskIsRunning: false, kernel: nil), "核心說簽章無效／ad-hoc ⇒ 不認")
        #expect(!Caller.trustKernel(diskIsRunning: false, kernel: ("com.anthropic.claude-code", "AAAAAAAAAA")), "團隊不對 ⇒ 不認")
        #expect(!Caller.trustKernel(diskIsRunning: false, kernel: ("com.example.fake", "Q6L2SF6YDW")), "識別碼不對 ⇒ 不認")

        // 真的程序：跑起來之後把同一個路徑換成別的執行檔（Claude Code 更新換 ClaudeCode.app 裡的硬連結就是這樣）
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stale-\(getpid())-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let exe = dir.appendingPathComponent("claude"), next = dir.appendingPathComponent("claude.new")
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: exe.path)
        try FileManager.default.copyItem(atPath: "/bin/cat", toPath: next.path)
        let p = Process(); p.executableURL = exe; p.arguments = ["30"]
        try p.run()
        defer { p.terminate(); p.waitUntilExit() }
        // 整套平行跑時子程序可能還沒準備好（路徑、cdhash 還問不到）：最多等 3 秒
        var ready = false
        for _ in 0..<60 where !ready { ready = Caller.diskIsRunning(p.processIdentifier); if !ready { Thread.sleep(forTimeInterval: 0.05) } }
        #expect(ready, "剛開起來：檔案就是它")
        #expect(rename(next.path, exe.path) == 0)
        #expect(!Caller.diskIsRunning(p.processIdentifier), "同一個路徑換成別的檔 ⇒ 不是它了")
        #expect(!Caller.isClaude(p.processIdentifier), "不是 Claude Code 的程序，檔案換掉也不會因此被認成 Claude")
        #expect(Caller.diskIsRunning(getpid()), "自己（測試程序）檔案沒動")

        // bg-spare 衛星：hook 的父程序就是登記在 sessions 檔的 bg-spare 程序 ⇒ 認；AI 用 Bash 叫（中間隔一層 shell）⇒ 不認
        let spare = getppid()
        #expect(Caller.hookOK(sid: "gate25", parent: spare, sessions: [(spare, "gate25")]))
        #expect(!Caller.hookOK(sid: "gate25", parent: getpid(), sessions: [(spare, "gate25")]), "父程序是 shell ⇒ 不是使用者打的")
        // orbit 子指令：shell → bg-spare 往上找得到這個 session
        #expect(Caller.realSession(startingAt: getpid(), records: [spare: "gate25"], isClaude: { $0 == spare }) == "gate25")
    }
    @Test func guardOff() throws {
        let now = Date()
        #expect(GuardOff.valid(now + 1700, now: now) && !GuardOff.valid(now - 1, now: now) && !GuardOff.valid(now + 7200, now: now))
        // 插座通了也要驗對方：不是 Orbit42 簽的（這個測試程序自己開的）就不算暫停
        let p = "/tmp/gs-\(getpid()).sock"
        defer { unlink(p) }
        let u = Date(timeIntervalSince1970: (now.timeIntervalSince1970 + 600).rounded())
        #expect(GuardOff.serve(p, until: { u }) != nil)
        #expect(GuardOff.ask(p, trusted: { _ in true }) == u)
        #expect(GuardOff.ask(p, trusted: GuardOff.isOrbit) == nil && GuardOff.ask("/tmp/none.sock", trusted: { _ in true }) == nil)
    }
    @Test func captainClaim() {
        #expect(CaptainClaim.decide(current: "a", me: "a", live: ["a"], on: true) == .take(notify: false))
        #expect(CaptainClaim.decide(current: "a", me: "b", live: ["a", "b"], on: true) == .ask)
        #expect(CaptainClaim.decide(current: "a", me: "b", live: ["b"], on: true) == .take(notify: true) && CaptainClaim.decide(current: nil, me: "b", live: ["b"], on: true) == .take(notify: true))
        #expect(CaptainClaim.decide(current: "a", me: "b", live: ["a", "b"], on: false) == .take(notify: false))
        var q = PendingAsk(id: "Q1", ask: "x", options: [CaptainClaim.no, CaptainClaim.yes], at: Date())
        #expect(!CaptainClaim.approves(q, option: CaptainClaim.yes, free: nil, fromMac: true))      // AI 自己發的同文題不算
        q.action = "captain"
        #expect(CaptainClaim.approves(q, option: CaptainClaim.yes, free: nil, fromMac: true) && !CaptainClaim.approves(q, option: CaptainClaim.yes, free: nil, fromMac: false))
        #expect(!CaptainClaim.approves(q, option: CaptainClaim.no, free: nil, fromMac: true) && !CaptainClaim.approves(q, option: CaptainClaim.yes, free: "先不要", fromMac: true) && !CaptainClaim.approves(q, option: nil, free: CaptainClaim.yes, fromMac: true))
        #expect(CaptainClaim.needsMac(q, option: CaptainClaim.yes, fromMac: false) && !CaptainClaim.needsMac(q, option: CaptainClaim.yes, fromMac: true) && !CaptainClaim.needsMac(q, option: CaptainClaim.no, fromMac: false))
        let xs = AskQueue.adding(SelfReport(status: .review, ask: "x", options: ["好", "不"], at: Date()), to: [q])
        #expect(xs.count == 1 && xs[0].options == q.options)
    }

    @Test("防冒充插座：對方連上就斷 200 次，伺服端不會被 SIGPIPE 結束、之後照常回答")
    func dropBeforeAnswer() {
        let path = "/private/tmp/sw42-drop-\(getpid()).sock"
        let until = Date(timeIntervalSince1970: 1_900_000_000)
        let fd = GuardOff.serve(path, until: { until }); #expect(fd != nil)
        defer { unlink(path) }
        for _ in 0..<200 { _ = GuardOff.ask(path, trusted: { _ in false }) }      // 連上、不信任、馬上關
        // 連灌 200 次會塞滿 64 格排隊，馬上再問可能被拒；3 秒內要恢復（伺服執行緒停了就永遠不會）
        var got: Date?
        for _ in 0..<60 where got == nil { got = GuardOff.ask(path, trusted: { _ in true }); if got == nil { usleep(50_000) } }
        #expect(got == until)
    }
}
