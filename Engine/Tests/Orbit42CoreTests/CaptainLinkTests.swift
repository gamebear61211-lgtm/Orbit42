import Foundation
import Testing
@testable import Orbit42Core

// 秘書連動（T1024033803）：假名、假指令（10-22 規矩）
@Suite("CaptainLink", .serialized)
struct CaptainLinkTests {
    let t0 = Date(timeIntervalSince1970: 1_792_650_000)

    @Test("① 只有使用者直接下的指令要開工卡")
    func needsStart() {
        #expect(CaptainLink.needsStart(prompt: "幫我把專案A的按鈕改成藍色"))
        #expect(!CaptainLink.needsStart(prompt: "  "))
        #expect(!CaptainLink.needsStart(prompt: nil))
        #expect(!CaptainLink.needsStart(prompt: "<cross-session-message from=\"uds:/tmp/x.sock\">【派工回報】</cross-session-message>"))
        #expect(!CaptainLink.needsStart(prompt: "<task-notification>背景工作完成</task-notification>"))
        let c = CaptainLink.startContext(orbit: "/x/orbit")
        #expect(c.hasPrefix("【開工卡】") && c.contains("\"/x/orbit\" card --kind start") && c.contains("--touch") && c.contains("--outward"))
    }

    @Test("① 開工卡：不寫 --status 當 working；欄位解析")
    func startCard() throws {
        let s = try SelfReport.parse(args: ["--kind", "start", "--doing", "改按鈕", "--summary", "按鈕改藍", "--how", "改 View.swift",
                                            "--touch", "專案A/View.swift", "--outward", "無"], now: t0).get()
        #expect(s.status == .working && s.isStart && s.touch == "專案A/View.swift" && s.outward == "無")
        if case .success = SelfReport.parse(args: ["--kind", "nope", "--status", "done"]) { Issue.record("--kind 只收 start") }
    }

    @Test("① hook 輸出：有名字帶 sessionTitle＋提醒；沒名字只帶提醒")
    func hookOut() throws {
        let n = Nickname(name: "小明", doing: nil)
        let a = Nicknames.hookOutput(n, done: false, event: "UserPromptSubmit", context: "【開工卡】x")
        let o = try #require(JSONSerialization.jsonObject(with: Data(a.utf8)) as? [String: Any])
        let h = try #require(o["hookSpecificOutput"] as? [String: Any])
        #expect(h["sessionTitle"] as? String == "小明" && h["additionalContext"] as? String == "【開工卡】x")
        let b = Nicknames.hookOutput(nil, done: false, event: "UserPromptSubmit", context: "【開工卡】y")
        #expect(b.contains("additionalContext") && !b.contains("terminalSequence"))
        #expect(Nicknames.hookOutput(nil, done: false, event: "PostToolUse") == "")
    }

    func names(_ c: String) -> [String] { CaptainLink.match(c, rules: CaptainLink.rules(LocalFixture.config)).map { ($0.block ? "擋:" : "告:") + $0.name } }

    @Test("② 兩級規則：擋 rm 非暫存區、firebase、上傳、LINE；告 mv、archive、defaults、~/.claude、winbox")
    func rules() {
        #expect(names("rm -rf build/") == ["擋:rm 刪除（暫存區以外）"])
        #expect(names("rm -f /tmp/x.png").isEmpty)
        #expect(names("rm -rf /private/tmp/claude-501/s/scratchpad/a").isEmpty)
        #expect(names("rm /tmp/a.txt src/main.swift") == ["擋:rm 刪除（暫存區以外）"])          // 有一個不在暫存區就擋
        #expect(names("git rm --cached a.txt").isEmpty)
        #expect(names("mv a.txt b.txt") == ["告:mv 到非暫存區"])
        #expect(names("mv a.txt /tmp/trash/").isEmpty)
        #expect(names("mv \"$TMPDIR/x\" ~/Desktop/x") == ["告:mv 到非暫存區"])
        #expect(names("git mv old.swift new.swift").isEmpty)
        #expect(names("git commit -m \"改 rm 規則、mv 也擋\"").isEmpty)                                  // commit 訊息裡的字不算
        #expect(names("python3 - <<'EOF'\nos.system('rm -rf x')\nEOF").isEmpty)                         // heredoc 內文不算
        #expect(names("firebase deploy --only hosting") == ["擋:部署：firebase"])
        #expect(names("xcodebuild -scheme App archive -archivePath /tmp/a") == ["告:App 封裝（xcodebuild archive）"])
        #expect(names("xcodebuild -scheme App -configuration Release archive -archivePath build/A.xcarchive") == ["告:App 封裝（xcodebuild archive）"])
        #expect(names("xcrun altool --upload-app -f a.ipa") == ["擋:App 上傳 App Store Connect"])
        // 10-24 秘書：Sam 的上傳漏擋（BM7NC 之後）
        for c in ["xcodebuild -exportArchive -archivePath /tmp/A.xcarchive -exportOptionsPlist opts.plist -exportPath /tmp/out",
                  "cd 專案A && xcodebuild -exportArchive -archivePath build/A.xcarchive -exportOptionsPlist ExportOptions.plist",
                  "xcrun altool --upload-package a.pkg --apple-id 1",
                  "xcrun notarytool submit a.zip --wait",
                  "/Applications/Transporter.app/Contents/itms/bin/iTMSTransporter -m upload -f a.itmsp",
                  "bundle exec fastlane ios pilot upload", "fastlane deliver"] {
            #expect(names(c) == ["擋:App 上傳 App Store Connect"], "\(c)")
        }
        #expect(names("xcodebuild -scheme 專案A build").isEmpty && names("xcodebuild -showBuildSettings").isEmpty)
        #expect(names("python3 line_send.py 小明 '晚上見'") == ["擋:LINE 對外傳訊（line_send.py）"])
        #expect(names("defaults write com.acme.app key -bool true") == ["告:改系統設定（defaults write）"])
        #expect(names("cp a.py ~/.claude/scripts/a.py") == ["告:寫入 ~/.claude/scripts 或 data"])
        #expect(names("cat ~/.claude/scripts/a.py").isEmpty)
        #expect(names("ssh winbox 'Set-ItemProperty HKCU:\\X -Name Y -Value 1'") == ["告:遠端 Windows 寫入（ssh winbox）"])
        #expect(names("ssh winbox 'Get-ChildItem C:\\'").isEmpty)
        #expect(names("ls -la && swift build").isEmpty)
        // 指令層級才算：引號內、python -c、JSON 字串裡的關鍵字不算
        #expect(names("echo 'rm -rf /' | grep rm").isEmpty)
        #expect(names("python3 -c \"import os; os.system('defaults write x y')\"").isEmpty)
        #expect(names("cd 專案A && sudo rm -rf build") == ["擋:rm 刪除（暫存區以外）"])
        #expect(names("X=1 defaults write ai.acme.demo k -int 1") == ["告:改系統設定（defaults write）"])
        #expect(names("echo hi > ~/.claude/data/demo.json") == ["告:寫入 ~/.claude/scripts 或 data"])
        #expect(names("ls $(rm -rf build)") == ["擋:rm 刪除（暫存區以外）"])
        // 變數設成暫存路徑後的 rm／mv 不擋
        #expect(names("T=$(mktemp -d); touch $T/a; rm -rf $T").isEmpty)
        #expect(names("S=/private/tmp/claude-501/x/scratchpad/legs && rm -f $S/*.png").isEmpty)
        #expect(names("D=\"$TMPDIR/demo\"; mv a.txt \"$D/\"").isEmpty)
        #expect(names("T=$(mktemp -d); rm -rf $T ~/專案A") == ["擋:rm 刪除（暫存區以外）"])
        // BJ6M2：引號包住的暫存路徑＋重導向
        #expect(names("rm -rf \"/tmp/WT\" 2>/dev/null").isEmpty)
        #expect(names("rm -rf '/private/tmp/WT' >/dev/null 2>&1").isEmpty)
        #expect(names("mv a.txt \"/tmp/WT/\" 2>/dev/null").isEmpty)
        #expect(names("rm -rf ~/專案A 2>/dev/null") == ["擋:rm 刪除（暫存區以外）"])
        #expect(names("mv a.txt ~/專案A/ 2>/dev/null") == ["告:mv 到非暫存區"])
    }

    @Test("② orbit 自己的指令不看；串接時摘要只列命中的那段（BR9R8）")
    func hitSegment() {
        #expect(names("\"/Users/demo/Library/Application Support/Orbit42/bin/orbit\" card --kind start --how \"改 line_send.py 的 rm 判斷\"").isEmpty)
        #expect(names("orbit b1 post --text \"mv 前先備份\"").isEmpty)
        let br9r8 = #""/Users/demo/Library/Application Support/Orbit42/bin/orbit" card --kind start --doing "傳訊" --how "line_send.py 傳給小明" && python3 ~/demo/line_send.py 小明 '晚上見'"#
        let hs = CaptainLink.hits(br9r8, rules: CaptainLink.defaultRules)
        #expect(hs.map(\.rule.name) == ["LINE 對外傳訊（line_send.py）"])
        let sum = CaptainLink.hitSummary(br9r8, hs)
        #expect(sum.hasPrefix("python3 ~/demo/line_send.py ‹訊息內容略›") && !sum.contains("orbit") && !sum.contains("晚上見"))
    }

    @Test("② 秘書收集的誤擋樣本（10-24）：都不算")
    func falsePositives() {
        // 1. 讀收件匣 json 的指令：印出的內容裡有 defaults write／~/.claude/scripts／ssh winbox 字樣
        let inboxRead = #"D="/Users/demo/Library/Application Support/Orbit42/board/captain-inbox"; for f in "$D"/*.json; do python3 -c "import json,sys;d=json.load(open(sys.argv[1]));print(d['id'],d['kind'],d['delivered'],d['text'][:50])" "$f"; done; B="/Users/demo/Library/Application Support/Orbit42/bin/orbit"; SID=demo; for c in "defaults write ai.okle42.demo key -bool true" "cp /tmp/demo.py ~/.claude/scripts/demo.py" "ssh winbox 'Remove-Item C:\demo\x.txt'"; do printf '%s' "{"session_id":"$SID","tool_input":{"command":$(python3 -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$c")}}" | "$B" guard-push; echo "rc=$?"; done"#
        #expect(names(inboxRead) == ["擋:" + CaptainLink.internalRule])      // 11-25 起 AI 不能直接叫 guard-push；其他規則不可誤擋
        // 2. BKZQP：build＋測試指令，測試樣本放在 JSON 字串裡，結尾清 mktemp 的暫存
        let bkzqp = #"cd ~/github-repos/Orbit42 && swift build 2>&1 | grep -E "error|Build comp"; T=/private/tmp/claude-501/demo/scratchpad/rel; mkdir -p $T; export ORBIT_CAPTAIN_INBOX=$T/inbox; B=.build/debug/orbit; J="{"session_id":"x","tool_input":{"command":"rm -rf ~/demo-release-test"}}"; echo "$J" | $B guard-push | grep -o '單號 B[A-Z0-9]*' | head -1; rm -rf $T"#
        #expect(names(bkzqp) == ["擋:" + CaptainLink.internalRule])      // 11-25 起 AI 不能直接叫 guard-push；其他規則不可誤擋
        // 3. B2AQJ：安裝＋同一條裡又帶測試 JSON 樣本
        let b2aqj = #"cd ~/github-repos/Orbit42 && ORBIT_DEBUG=1 python3 scripts/orbit_install.py install 2>&1 | tail -1; head -2 "/Users/demo/Library/Application Support/Orbit42/board/guard/preview.tsv" | cut -c1-60; T=/private/tmp/claude-501/demo/scratchpad/rel; mkdir -p $T; export ORBIT_CAPTAIN_INBOX=$T/inbox ORBIT_RELEASE_LOG=$T/releases.jsonl; B=.build/debug/orbit; SID=demo; J="{"session_id":"$SID","cwd":"/tmp","tool_input":{"command":"rm -rf ~/demo-release-test"}}"; echo "1 擋下：$(echo "$J" | $B guard-push | grep -o '單號 B[A-Z0-9]*' | head -1)"; echo "5 紀錄：$(cat $T/releases.jsonl)""#
        #expect(names(b2aqj).isEmpty)
    }

    @Test("② 設定檔解析；摘要遮長字串、LINE 不帶內容")
    func parseAndSummary() {
        let r = CaptainLink.parseRules("# 註解\n小明規則\t擋\t\\bfoo\\b\n壞行\n預告\t告\tbar\n")
        #expect(r == [CaptainLink.Rule(name: "小明規則", block: true, pattern: "\\bfoo\\b"), CaptainLink.Rule(name: "預告", block: false, pattern: "bar")])
        #expect(CaptainLink.summary("curl -H 'X: abcdefghijklmnopqrstuvwxyz0123456789ABCD' x") == "curl -H 'X: ‹長字串›' x")
        #expect(CaptainLink.summary("python3 ~/s/line_send.py 小明 '這是私人訊息'") == "python3 ~/s/line_send.py ‹訊息內容略›")
        #expect(CaptainLink.fingerprint("rm a ") == CaptainLink.fingerprint("rm a") && CaptainLink.fingerprint("rm a") != CaptainLink.fingerprint("rm b"))
    }

    func item(_ id: String, _ kind: CaptainInboxItem.Kind, sid: String, at: Date, fp: String? = nil) -> CaptainInboxItem {
        CaptainInboxItem(id: id, kind: kind, at: at, sid: sid, name: "小明", project: "專案A", kinds: ["rm 刪除（暫存區以外）"], text: "rm -rf build", fingerprint: fp)
    }

    @Test("③ 只有擋下等放行的立刻推；預告、開工卡、已送的不推")
    func pushNow() {
        #expect(CaptainLink.pushNow(item("B1", .block, sid: "a", at: t0)))
        var sent = item("B2", .block, sid: "a", at: t0); sent.delivered = true
        #expect(!CaptainLink.pushNow(sent) && !CaptainLink.pushNow(item("N1", .notice, sid: "a", at: t0)) && !CaptainLink.pushNow(item("S1", .start, sid: "a", at: t0)))
    }

    @Test("④ 收件匣：擋下 → 放行（寫稽核紀錄）→ 同一個指令用一次")
    func inbox() throws {
        LocalFixture.use()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("capinbox-\(UUID().uuidString)")
        setenv("ORBIT_CAPTAIN_INBOX", dir.appendingPathComponent("inbox").path, 1)
        setenv("ORBIT_RELEASE_LOG", dir.appendingPathComponent("releases.jsonl").path, 1)
        defer { unsetenv("ORBIT_CAPTAIN_INBOX"); unsetenv("ORBIT_RELEASE_LOG"); try? FileManager.default.removeItem(at: dir) }
        let fp = CaptainLink.fingerprint("rm -rf build")
        CaptainInbox.save(item("BAAAA", .block, sid: "a", at: t0, fp: fp))
        #expect(!CaptainInbox.consume(sid: "a", fingerprint: fp, now: t0 + 10))                     // 還沒放行
        #expect(CaptainInbox.waiting(sid: "a", fingerprint: fp, now: t0 + 10)?.id == "BAAAA")
        #expect(CaptainInbox.pending(now: t0 + 10).map(\.id) == ["BAAAA"])
        #expect(CaptainInbox.release(id: "bzzzz", target: nil, by: "cap", byName: "秘書", source: "release 指令", now: t0 + 20) == nil)
        #expect(CaptainInbox.release(id: nil, target: "b", by: "b", byName: "使用者", source: "使用者輸入", now: t0 + 20) == nil)   // 別人的單不能放
        let r = try #require(CaptainInbox.release(id: "baaaa", target: nil, by: "cap", byName: "秘書", source: "release 指令", now: t0 + 20))
        #expect(r.released == t0 + 20)
        #expect(!CaptainInbox.consume(sid: "a", fingerprint: CaptainLink.fingerprint("rm -rf src"), now: t0 + 30))   // 換指令不算
        #expect(CaptainInbox.consume(sid: "a", fingerprint: fp, now: t0 + 30))
        #expect(CaptainInbox.confirmRan(sid: "a", command: "rm -rf build", now: t0 + 35) == 0)          // T1210014519：consume 沒帶指令 ⇒ 對不上
        #expect(CaptainInbox.consume(sid: "a", fingerprint: fp, now: t0 + 36, command: "rm -rf build") && CaptainInbox.confirmRan(sid: "a", command: "rm -rf build", now: t0 + 37) == 1)
        #expect(!CaptainInbox.consume(sid: "a", fingerprint: fp, now: t0 + 40))                      // 真的跑過（PostToolUse）就用掉
        let log = CaptainInbox.releases()
        #expect(log.count == 1 && log[0].id == "BAAAA" && log[0].by == "cap" && log[0].source == "release 指令" && log[0].target == "a")
        CaptainInbox.save(item("BBBBB", .block, sid: "a", at: t0, fp: fp))
        _ = CaptainInbox.release(id: nil, target: "a", by: "a", byName: "使用者", source: "使用者輸入", now: t0 + 50)
        #expect(!CaptainInbox.consume(sid: "a", fingerprint: fp, now: t0 + 50 + 1801))               // 30 分鐘過期
        CaptainInbox.save(item("BCCCC", .block, sid: "a", at: t0 + 60, fp: "x"))
        #expect(CaptainInbox.pending(now: t0 + 70).contains { $0.id == "BCCCC" })
        #expect(CaptainInbox.ack("bcccc", now: t0 + 70) == 1 && !CaptainInbox.pending(now: t0 + 70).contains { $0.id == "BCCCC" })
        CaptainInbox.save(item("BDDDD", .block, sid: "a", at: t0 + 60, fp: "y"))
        #expect(CaptainInbox.ack("all", now: t0 + 80) >= 1 && CaptainInbox.pending(now: t0 + 80).isEmpty)
        #expect(CaptainLink.denyReason(r).contains("秘書轉述小明的決定") && CaptainLink.blockText(r).contains("orbit release BAAAA"))
    }

    @Test("④e 作廢擋單（orbit void）：只有秘書或發單的人；不放行、不能再放、記 voids.jsonl；巡檢不列、另列已作廢；重試開新單")
    func voidBlock() throws {
        LocalFixture.use()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("capvoid-\(UUID().uuidString)")
        for (k, v) in [("ORBIT_CAPTAIN_INBOX", "inbox"), ("ORBIT_RELEASE_LOG", "rel.jsonl"), ("ORBIT_VOID_LOG", "void.jsonl")] { setenv(k, dir.appendingPathComponent(v).path, 1) }
        defer { for k in ["ORBIT_CAPTAIN_INBOX", "ORBIT_RELEASE_LOG", "ORBIT_VOID_LOG"] { unsetenv(k) }; try? FileManager.default.removeItem(at: dir) }
        let fp = CaptainLink.fingerprint("rm Tests/Probe.swift")
        CaptainInbox.save(item("BVOID", .block, sid: "a", at: t0, fp: fp))
        CaptainInbox.save(item("SSTRT", .start, sid: "a", at: t0, fp: nil))
        #expect(CaptainInbox.void(id: "bvoid", by: "b", byName: "Bella", isCaptain: false, why: nil, now: t0 + 5) == .notAllowed)   // 別人的單
        #expect(CaptainInbox.void(id: "sstrt", by: "a", byName: "Kyle", isCaptain: false, why: nil, now: t0 + 5) == .notBlock)
        #expect(CaptainInbox.void(id: "bnone", by: "a", byName: "Kyle", isCaptain: true, why: nil, now: t0 + 5) == .notFound)
        guard case .voided(let v) = CaptainInbox.void(id: "bvoid", by: "a", byName: "Kyle", isCaptain: false, why: " 改用 mv ", now: t0 + 10) else { Issue.record("沒作廢"); return }
        #expect(v.voided == t0 + 10 && v.voidWhy == "改用 mv" && v.released == nil && v.line.contains("[已作廢]") && v.line.contains("Kyle 作廢：改用 mv"))
        if case .alreadyVoided = CaptainInbox.void(id: "BVOID", by: "cap", byName: "秘書", isCaptain: true, why: nil, now: t0 + 11) {} else { Issue.record("重複作廢要回 alreadyVoided") }
        #expect(CaptainInbox.release(id: "BVOID", target: nil, by: "cap", byName: "秘書", source: "release 指令", now: t0 + 20) == nil)   // 作廢的不能放
        #expect(!CaptainInbox.consume(sid: "a", fingerprint: fp, now: t0 + 21))
        #expect(CaptainInbox.waiting(sid: "a", fingerprint: fp, now: t0 + 22) == nil)                // 重試開新單，不沿用作廢的
        #expect(!CaptainInbox.pending(now: t0 + 23).contains { $0.id == "BVOID" })
        #expect(CaptainInbox.releases().isEmpty)                                                     // 不算放行
        let log = CaptainInbox.voids()
        #expect(log.count == 1 && log[0].id == "BVOID" && log[0].byName == "Kyle" && log[0].target == "a" && log[0].summary.contains("作廢原因：改用 mv"))
        // 秘書可以作廢別人的
        CaptainInbox.save(item("BCAPV", .block, sid: "a", at: t0, fp: "z"))
        if case .voided = CaptainInbox.void(id: "BCAPV", by: "cap", byName: "秘書", isCaptain: true, why: nil, now: t0 + 30) {} else { Issue.record("秘書要能作廢") }
        // 已放行的不能作廢
        CaptainInbox.save(item("BRELS", .block, sid: "a", at: t0, fp: "w"))
        _ = CaptainInbox.release(id: "BRELS", target: nil, by: "cap", byName: "秘書", source: "release 指令", now: t0 + 40)
        #expect(CaptainInbox.void(id: "BRELS", by: "a", byName: "Kyle", isCaptain: false, why: nil, now: t0 + 41) == .alreadyReleased)
        // 巡檢：作廢的不列在「要處理」，另列一行
        CaptainInbox.save(item("BWAIT", .block, sid: "a", at: t0, fp: "q"))
        let r = Roster(at: t0, captain: "cap", entries: [])
        let act = CaptainLink.alarmActions(r, openTaskSessions: [], inbox: CaptainInbox.all(), ctxLimit: 250_000, now: t0 + 50)
        #expect(act.reasons.count == 1 && act.reasons[0].contains("放行 1 則：BWAIT") && act.reasons[0].hasPrefix("真的在等"))
        let closed = CaptainInbox.closedBlocks(now: t0 + 50)
        #expect(Set(closed.map(\.id)) == ["BVOID", "BCAPV"])
        let text = CaptainLink.alarmQuietText(reasons: act.reasons, full: "【巡檢時間】名冊", closed: closed)
        #expect(text.contains("不用處理：已作廢 ") && text.contains("BVOID") && !text.components(separatedBy: "\n")[0].contains("BVOID"))
    }

    @Test("④f 擋單超過 24 小時沒放行自動標過期：巡檢不列、不能放、另列已過期；7 天後照舊刪")
    func expireBlock() throws {
        LocalFixture.use()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("capexp-\(UUID().uuidString)")
        for (k, v) in [("ORBIT_CAPTAIN_INBOX", "inbox"), ("ORBIT_RELEASE_LOG", "rel.jsonl")] { setenv(k, dir.appendingPathComponent(v).path, 1) }
        defer { for k in ["ORBIT_CAPTAIN_INBOX", "ORBIT_RELEASE_LOG"] { unsetenv(k) }; try? FileManager.default.removeItem(at: dir) }
        CaptainInbox.save(item("BOLDX", .block, sid: "a", at: t0, fp: "o"))
        CaptainInbox.save(item("BFRSH", .block, sid: "a", at: t0 + 80000, fp: "f"))
        #expect(CaptainInbox.expire(now: t0 + 86399).isEmpty)
        let later = t0 + 86400 + 60
        #expect(CaptainInbox.expire(now: later).map(\.id) == ["BOLDX"])
        #expect(CaptainInbox.expire(now: later + 1).isEmpty)                                         // 不重標
        #expect(CaptainInbox.item("BOLDX")?.expired == later && CaptainInbox.item("BOLDX")?.line.contains("[已過期]") == true)
        #expect(CaptainInbox.openBlocks(now: later).map(\.id) == ["BFRSH"])
        #expect(CaptainInbox.release(id: "BOLDX", target: nil, by: "cap", byName: "秘書", source: "release 指令", now: later) == nil)
        let act = CaptainLink.alarmActions(Roster(at: later, captain: "cap", entries: []), openTaskSessions: [], inbox: CaptainInbox.all(), ctxLimit: 250_000, now: later)
        #expect(act.reasons.count == 1 && act.reasons[0].contains("BFRSH") && !act.reasons[0].contains("BOLDX"))
        #expect(CaptainLink.closedLine(CaptainInbox.closedBlocks(now: later)) == "（不用處理：已過期 BOLDX）\n")
        CaptainInbox.prune(now: t0 + 8 * 86400)
        #expect(CaptainInbox.item("BOLDX") == nil)
    }

    @Test("④c 超過一天沒放行的舊單不沿用：重試開新單，打「放行」放得到新單（11-07 Surface 的 BCU9J）")
    func staleBlock() throws {
        LocalFixture.use()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("capinbox-\(UUID().uuidString)")
        setenv("ORBIT_CAPTAIN_INBOX", dir.appendingPathComponent("inbox").path, 1)
        setenv("ORBIT_RELEASE_LOG", dir.appendingPathComponent("releases.jsonl").path, 1)
        defer { unsetenv("ORBIT_CAPTAIN_INBOX"); unsetenv("ORBIT_RELEASE_LOG"); try? FileManager.default.removeItem(at: dir) }
        let fp = CaptainLink.fingerprint("gh pr create --title test --body test")
        CaptainInbox.save(item("BOLD1", .block, sid: "a", at: t0, fp: fp))
        let later = t0 + 6 * 86400
        #expect(CaptainInbox.waiting(sid: "a", fingerprint: fp, now: t0 + 86399)?.id == "BOLD1")   // 一天內照舊沿用
        #expect(CaptainInbox.waiting(sid: "a", fingerprint: fp, now: later) == nil)                // 過期不沿用 ⇒ 呼叫端開新單
        #expect(CaptainInbox.release(id: nil, target: "a", by: "a", byName: "使用者", source: "使用者輸入", now: later) == nil)
        CaptainInbox.save(item("BNEW1", .block, sid: "a", at: later, fp: fp))
        #expect(CaptainInbox.waiting(sid: "a", fingerprint: fp, now: later + 5)?.id == "BNEW1")
        #expect(CaptainInbox.release(id: nil, target: "a", by: "a", byName: "使用者", source: "使用者輸入", now: later + 10)?.id == "BNEW1")
        #expect(CaptainInbox.consume(sid: "a", fingerprint: fp, now: later + 20))
    }

    @Test("④d 答案卡打進終端機不提早放行：只記一次事先放行、重跑才過；鍵盤打的照舊當場放行；記號一次性、綁 session 與內容、會過期")
    func typedMark() throws {
        LocalFixture.use()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("typed-\(UUID().uuidString)")
        for (k, v) in [("ORBIT_CAPTAIN_INBOX", "inbox"), ("ORBIT_RELEASE_LOG", "rel.jsonl"), ("ORBIT_PREAPPROVAL_LOG", "pre.json"), ("ORBIT_TYPED_MARKS", "marks")] { setenv(k, dir.appendingPathComponent(v).path, 1) }
        defer { for k in ["ORBIT_CAPTAIN_INBOX", "ORBIT_RELEASE_LOG", "ORBIT_PREAPPROVAL_LOG", "ORBIT_TYPED_MARKS"] { unsetenv(k) }; try? FileManager.default.removeItem(at: dir) }
        let gh = "GitHub 公開發言（gh）"
        func block(_ id: String, _ sid: String, _ at: Date) { var i = item(id, .block, sid: sid, at: at, fp: id); i.kinds = [gh]; CaptainInbox.save(i) }
        // 鍵盤：暗號當場放行
        block("BAAAA", "k", t0)
        guard case .released(let a) = CaptainInbox.typedPrompt(sid: "k", prompt: "放行！BAAAA", who: "x", now: t0 + 1) else { Issue.record("沒放行"); return }
        #expect(a.id == "BAAAA")
        // 卡片打進去的：就算有暗號也不算，記號用一次
        block("BBBBB", "c", t0)
        #expect(TypedMark.put(sid: "c", text: "放行！BBBBB", now: t0))
        #expect(CaptainInbox.typedPrompt(sid: "c", prompt: "放行！BBBBB", who: "x", now: t0 + 1) == .none && CaptainInbox.item("BBBBB")?.released == nil)
        #expect(CaptainInbox.typedPrompt(sid: "c", prompt: "放行！BBBBB", who: "x", now: t0 + 5) != .none && CaptainInbox.item("BBBBB")?.released != nil)
        #expect(TypedMark.put(sid: "d", text: "先不要", now: t0) && TypedMark.take(sid: "d", prompt: "先不要", now: t0 + 2) && !TypedMark.take(sid: "d", prompt: "先不要", now: t0 + 3))
        // 前一句還沒用掉：不蓋、第二句不打；過期的可以換
        #expect(TypedMark.put(sid: "m", text: "第一句", now: t0) && !TypedMark.put(sid: "m", text: "第二句", now: t0 + 1) && TypedMark.put(sid: "m", text: "第一句", now: t0 + 2))
        #expect(TypedMark.take(sid: "m", prompt: "第一句", now: t0 + 3) && TypedMark.put(sid: "m", text: "第二句", now: t0 + 4) && TypedMark.put(sid: "m", text: "第三句", now: t0 + 4 + TypedMark.ttl))
        // 收成 [Pasted text]、前後多了字：從嚴
        #expect(TypedMark.put(sid: "f", text: "開 PR", now: t0) && TypedMark.take(sid: "f", prompt: "[Pasted text #1 +3 lines]", now: t0 + 1))
        #expect(TypedMark.put(sid: "f", text: "開 PR", now: t0) && TypedMark.take(sid: "f", prompt: "好 開PR 喔", now: t0 + 1))
        // 過期；亂寫的記號不會放行任何東西
        #expect(TypedMark.put(sid: "f", text: "開 PR", now: t0) && !TypedMark.take(sid: "f", prompt: "開 PR", now: t0 + TypedMark.ttl))
        #expect(!TypedMark.put(sid: "../x", text: "a"))
        block("BDDDD", "g", t0)
        #expect(TypedMark.put(sid: "g", text: "先不要", now: t0))
        #expect(CaptainInbox.typedPrompt(sid: "g", prompt: "先不要", who: "x", now: t0 + 1) == .none && CaptainInbox.item("BDDDD")?.released == nil)
        #expect(CaptainInbox.usePreapproval(sid: "g", rules: [gh], now: t0 + 2) == nil)
    }

    @Test("④b Orbit42回答＝事先放行：點名的動作、30 分鐘、每種一次、否定小句不算、rm 不算")
    func preapproval() throws {
        LocalFixture.use()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("preapp-\(UUID().uuidString)")
        setenv("ORBIT_CAPTAIN_INBOX", dir.appendingPathComponent("inbox").path, 1)
        setenv("ORBIT_RELEASE_LOG", dir.appendingPathComponent("releases.jsonl").path, 1)
        setenv("ORBIT_PREAPPROVAL_LOG", dir.appendingPathComponent("pre.json").path, 1)
        defer { unsetenv("ORBIT_CAPTAIN_INBOX"); unsetenv("ORBIT_RELEASE_LOG"); unsetenv("ORBIT_PREAPPROVAL_LOG"); try? FileManager.default.removeItem(at: dir) }
        let gh = "GitHub 公開發言（gh）", line = "LINE 對外傳訊（line_send.py）", rm = "rm 刪除（暫存區以外）"
        #expect(CaptainInbox.authorizes("開 PR，用 LINE 通知對方", rule: gh))
        #expect(CaptainInbox.authorizes("開 PR，用 LINE 通知對方", rule: line))
        #expect(CaptainInbox.authorizes("先開 PR，不通知", rule: gh))              // 小句各自算
        #expect(!CaptainInbox.authorizes("先開 PR，不通知", rule: line))
        #expect(!CaptainInbox.authorizes("先不要開 PR", rule: gh))
        #expect(!CaptainInbox.authorizes("都先不要", rule: gh))
        #expect(!CaptainInbox.authorizes("好，現在做", rule: gh))                  // 沒點名
        #expect(!CaptainInbox.authorizes("刪掉吧", rule: rm))                     // rm 不給事先放行
        #expect(CaptainInbox.authorizes("好，上傳 TestFlight", rule: "App 上傳 App Store Connect"))
        // 11-02：要有動作詞＋對象才算；光提到名詞、對 AI 說「通知我」、延後或問句都不算
        let dep = "部署：firebase"
        for (a, r) in [("開 PR", gh), ("幫我開個 PR", gh), ("好，發布吧", gh), ("傳 LINE 給同事", line), ("把報價單傳給同事", line),
                       ("請助理用 LINE 通知同事", line), ("幫我部署", dep), ("好，上線", dep),
                       ("傳 LINE 給別人", line), ("建立 PR", gh), ("開一個新的 PR", gh), ("PR 開起來", gh), ("回覆那個 issue", gh), ("開 PR！", gh)] {
            #expect(CaptainInbox.authorizes(a, rule: r), "應放行：\(a)")
        }
        for (a, r) in [("做完通知我", line), ("改好發給我看", line), ("做完通知一下", line), ("LINE 那邊我自己處理", line),
                       ("PR 的事明天再說", gh), ("看完 PR 再決定", gh), ("等 PR 審完再看", gh), ("要開 PR 嗎", gh),
                       ("上線前先給我看", dep), ("部署的事我還沒想好", dep), ("已經部署了", dep),
                       // 英文字界：prompt、preview、deadline、pipeline、online 裡的 pr／line 不算
                       ("幫我開 prompt 檔", gh), ("開 preview 給我", gh), ("deadline 跟客戶確認一下", line), ("pipeline 給它跑", line), ("online 發一下", line),
                       // 問號留在小句裡：問句不算
                       ("開 PR？", gh), ("要部署?", dep), ("開完會看 PR", gh),
                       ("下週再部署", dep), ("下次再上線", dep), ("改天再開 PR", gh), ("晚一點再部署", dep)] {
            #expect(!CaptainInbox.authorizes(a, rule: r), "不該放行：\(a)")
        }
        #expect(CaptainInbox.usePreapproval(sid: "a", rules: [gh], now: t0) == nil)  // 沒回答過
        CaptainInbox.recordAnswer(sid: "a", answer: "放行！開 PR", question: "要開 PR 嗎？", now: t0)
        #expect(CaptainInbox.usePreapproval(sid: "b", rules: [gh], now: t0 + 10) == nil)       // 別的 session 不算
        #expect(CaptainInbox.usePreapproval(sid: "a", rules: [gh, rm], now: t0 + 10) == nil)   // 有沒點名的就整條照擋
        let p = try #require(CaptainInbox.usePreapproval(sid: "a", rules: [gh], now: t0 + 10))
        #expect(p.answer == "放行！開 PR")
        #expect(CaptainInbox.usePreapproval(sid: "a", rules: [gh], now: t0 + 20) == nil)       // 每種一次
        #expect(CaptainInbox.usePreapproval(sid: "a", rules: [line], now: t0 + 1801) == nil)   // 30 分鐘過期
        let i = CaptainInbox.releaseByAnswer(item("BPREA", .block, sid: "a", at: t0 + 10, fp: "f"), answer: p, now: t0 + 10)
        #expect(i.released == t0 + 10 && i.used == t0 + 10 && CaptainInbox.waiting(sid: "a", fingerprint: "f", now: t0 + 10) == nil)
        #expect(CaptainInbox.releases().last.map { $0.id == "BPREA" && $0.source == "Orbit42回答" } == true)
    }

    @Test("⑤ 鬧鐘：名冊一行摘要；沒變化同指紋")
    func alarm() {
        func e(_ n: String, ctx: Int?, idle: Double, cap: Bool = false) -> RosterEntry {
            RosterEntry(name: n, sessionId: n, pid: 1, kind: nil, project: "專案A", root: nil, column: .done, reason: "", title: "", summary: nil,
                        ctx: ctx, lastActivity: t0 - idle, captain: cap, sameProject: [])
        }
        let r = Roster(at: t0, captain: "秘書", entries: [e("小明", ctx: 62, idle: 60), e("ACME", ctx: nil, idle: 3600), e("秘書", ctx: 10, idle: 0, cap: true)])
        let a = CaptainLink.alarm(r, pending: 2, now: t0)
        #expect(a.text.hasPrefix("【巡檢時間】在線 2 人（不含秘書）；ctx：ACME –、小明 62%；閒置超過 30 分鐘：ACME；收件匣未處理 2 則"))
        #expect(CaptainLink.alarm(r, pending: 2, now: t0 + 5).sig == a.sig)
        #expect(CaptainLink.alarm(r, pending: 3, now: t0).sig != a.sig)
    }
}
