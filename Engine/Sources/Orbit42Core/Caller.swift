import Darwin
import Foundation
import Security

/// 誰叫的 orbit（防冒充方案 A，11-25）：往上找 Claude Code 程序，看它真的是哪個 session。
/// 擋順手冒充；同帳號的程式改 sessions 檔、換執行檔、改 hook，這裡擋不住。
public enum Caller {
    public static var log: URL { Captain.dir.appendingPathComponent("guard/identity.jsonl") }
    /// Claude Code 的簽章（Anthropic 的 Developer ID）；改名、複製別的程式冒充都對不上
    static let requirement = #"identifier "com.anthropic.claude-code" and anchor apple generic and certificate leaf[subject.OU] = Q6L2SF6YDW"#
    /// 這個執行中的程序是不是真的 Claude Code
    static func isClaude(_ pid: Int32) -> Bool {
        var code: SecCode?, req: SecRequirement?
        // 簽章路徑任何一步失敗都不直接判否，交給 decide 看後備
        // 12-15：舊版 2.1.340 檔案被刪，SecCodeCopyGuestWithAttributes 回 100002、proc_pidpath 讀不到，以前在 guard 就 return false，後備走不到
        let signatureOK = SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code) == errSecSuccess
            && SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess
            && code.flatMap { c in req.map { SecCodeCheckValidity(c, [], $0) == errSecSuccess } } == true
        if signatureOK { return true }
        // 檔案被刪（①）或同路徑換成新版（②，0018）都算「硬碟上的不是正在跑的那份」⇒ 改看核心身分
        return trustKernel(diskIsRunning: diskIsRunning(pid), canVerify: trustWorks, kernel: kernelIdentity(pid))
    }
    /// 判斷規則（純函式好測）：簽章對就是；簽章不對但執行檔還在 ⇒ 不是（不放寬）；
    /// Claude Code 自己更新後舊版檔案被刪、程序還在跑：讀不到檔就驗不了 ⇒ 改看核心記的身分（比較弱，只在檔案不在時用）
    static func decide(signatureOK: Bool, exeExists: Bool, kernel: (String, String)?) -> Bool {
        signatureOK || trustKernel(diskIsRunning: exeExists, kernel: kernel)      // 檔案還在＝當成同一份（不放寬）
    }
    /// 金絲雀：這個環境驗得了簽章嗎（拿 Apple 自己的 launchd 驗 anchor apple）。一個程序只問一次。
    /// 12-10 實證（秘書 pid 741）：claude bg 背景 session 碰不到 trustd，連 /bin/zsh、launchd 都回 CSSMERR_TP_NOT_TRUSTED，
    /// 真的 Claude Code 回 -67061（看起來像「簽章被改」）；同一個 pid 在前景驗是 0、csops 身分兩邊都對。
    static let trustWorks: Bool = {
        var code: SecCode?, req: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: 1] as CFDictionary, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString("anchor apple" as CFString, [], &req) == errSecSuccess, let req else { return false }
        return SecCodeCheckValidity(code, [], req) == errSecSuccess
    }()
    /// Claude Code 自己更新後，舊版程序還在跑、硬碟上那一份卻已經不是它：
    ///   ① 檔案被刪（versions/2.1.332 清掉）；
    ///   ② 同一個路徑換成新版（ClaudeCode.app/Contents/MacOS/claude 是跟 versions/<新版> 的硬連結，更新時整個換掉）。
    /// 12-07 Gate25 衛星（bg-spare，2.1.334 開到 12-06 還在跑）就是 ②：路徑還在、驗的是新版檔案 ⇒ 對不上，
    /// 舊版只看「檔案在不在」不會退回核心身分 ⇒ 使用者在那個視窗打「放行！」被當成不是 Claude Code。
    /// 只有「硬碟上的不是正在跑的那份」才改看核心記的身分（比較弱）；檔案還是它卻驗不過（假簽章）照樣不認。
    /// canVerify＝金絲雀：環境連 Apple 自己的程式都驗不了（背景 session）⇒ 驗不過不代表假的，也改看核心身分。
    /// 驗得了的環境、檔案又是正在跑的那份卻驗不過 ⇒ 照樣不認（防冒充不削弱）。
    static func trustKernel(diskIsRunning: Bool, canVerify: Bool = true, kernel: (String, String)?) -> Bool {
        (!diskIsRunning || !canVerify) && kernel.map { $0 == ("com.anthropic.claude-code", "Q6L2SF6YDW") } == true
    }
    /// 執行檔路徑上的檔案是不是這個程序正在跑的那一份（比核心記的 cdhash 和檔案簽章裡的 cdhash）
    static func diskIsRunning(_ pid: Int32) -> Bool {
        let path = exe(pid)
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return false }
        guard let k = kernelCDHash(pid) else { return true }            // 問不到核心 ⇒ 當成是同一份（不放寬）
        return diskCDHashes(path).contains { $0.prefix(k.count) == k }
    }
    static func kernelCDHash(_ pid: Int32) -> Data? {
        guard let csops = csopsFn else { return nil }
        var b = [UInt8](repeating: 0, count: 20)
        guard csops(pid, 5, &b, b.count) == 0, b.contains(where: { $0 != 0 }) else { return nil }   // CS_OPS_CDHASH
        return Data(b)
    }
    /// 檔案簽章裡所有雜湊種類的 cdhash；沒簽章／讀不到＝空
    static func diskCDHashes(_ path: String) -> [Data] {
        var sc: SecStaticCode?, info: CFDictionary?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &sc) == errSecSuccess, let sc,
              SecCodeCopySigningInformation(sc, [], &info) == errSecSuccess, let d = info as? [String: Any] else { return [] }
        return ((d[kSecCodeInfoCdHashes as String] as? [Data]) ?? []) + [d[kSecCodeInfoUnique as String] as? Data].compactMap { $0 }
    }
    typealias CSOps = @convention(c) (Int32, UInt32, UnsafeMutableRawPointer?, Int) -> Int32
    static let csopsFn: CSOps? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "csops").map { unsafeBitCast($0, to: CSOps.self) }
    /// 核心記的簽章身分（識別碼、團隊）；簽章無效或只是 ad-hoc 簽就 nil
    static func kernelIdentity(_ pid: Int32) -> (String, String)? {
        guard let csops = csopsFn else { return nil }
        var flags: UInt32 = 0
        guard csops(pid, 0, &flags, 4) == 0, flags & 1 == 1, flags & 2 == 0 else { return nil }   // CS_OPS_STATUS、CS_VALID、非 CS_ADHOC
        func text(_ op: UInt32) -> String? {
            var b = [UInt8](repeating: 0, count: 1024)
            guard csops(pid, op, &b, b.count) == 0 else { return nil }
            return String(decoding: b.dropFirst(8).prefix { $0 != 0 }, as: UTF8.self)   // 前 8 位元組是標頭
        }
        guard let id = text(11), let team = text(14) else { return nil }
        return (id, team)
    }
    /// 自己是不是裝好的那一份 orbit：實際執行檔和叫的名字都要是它（複製、改名、捷徑都不算）
    /// 11-30（T1130160355）：~/.claude/settings.json 的 hook 還是改名前裝的舊路徑（ShoWork42/bin/showork，符號連結指到 bin/orbit），
    /// 組員終端機打的「放行！單號」因 argv0 對不上全被當冒充。只多認這一個舊路徑，而且它必須是直接指到裝好那份的符號連結；其他捷徑、複製照樣不算
    static func isInstalled(exe: String, argv0: String, installed: String, legacy: String? = nil,
                            linkTarget: (String) -> String? = { try? FileManager.default.destinationOfSymbolicLink(atPath: $0) }) -> Bool {
        guard exe == installed else { return false }
        if argv0 == installed { return true }
        guard let legacy, argv0 == legacy else { return false }
        return linkTarget(legacy) == installed
    }
    static var legacyPath: String { Legacy.supportDir.appendingPathComponent("bin/" + Legacy.cliName).path }
    static func exe(_ pid: Int32) -> String {
        var b = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &b, UInt32(b.count)) > 0 ? String(cString: b) : ""
    }
    static var myExe: String { exe(getpid()) }
    static var installedPath: String { Paths.supportDir.appendingPathComponent("bin/orbit").path }
    public enum Verdict: Equatable, Sendable { case ok, reject(String) }

    /// claimed＝自稱的 session；real＝程序鏈上最近的 Claude Code 的 session；live＝活著的 session。
    /// 沒有 Claude Code、編號也不是活著的 session（launchd 的空間守門員）⇒ 可以發卡
    public static func judge(claimed: String, real: String?, live: Set<String>) -> Verdict {
        if let real { return real == claimed ? .ok : .reject("自稱的 session 跟實際的不同") }
        return live.contains(claimed) ? .reject("找不到叫這個指令的 Claude Code，但自稱是開著的 session（脫離的背景程序請改在前景發）") : .ok
    }
    /// 程序鏈上最近的、簽章對得上的 Claude Code 是哪個 session（有 Claude Code 但沒登記＝空字串）
    static func realSession(startingAt pid: Int32 = getppid(), records: [Int32: String]? = nil, isClaude: (Int32) -> Bool = Caller.isClaude) -> String? {
        let recs = records ?? Dictionary(NicknameStore.liveSessions().map { ($0.pid, $0.sessionId) }, uniquingKeysWith: { a, _ in a })
        var p = pid
        for _ in 0..<16 {
            guard p > 1, let info = TTYFinder.kinfo(p) else { return nil }
            if isClaude(p), let s = recs[p] { return s }
            p = info.kp_eproc.e_ppid
        }
        return nil
    }
    /// 子指令用：對不上回原因並記錄
    public static func check(_ claimed: String) -> String? {
        guard CaptainLink.guardA, case .reject(let why) = judge(claimed: claimed, real: realSession(), live: Set(NicknameStore.liveSessions().map(\.sessionId))) else { return nil }
        note(why, claimed)
        return why
    }
    /// hook 用：父程序就是這個 session 的 Claude Code（AI 用 Bash 叫的中間會隔一層 shell）
    public static func isHook(of sid: String, parent: Int32 = getppid()) -> Bool {
        guard CaptainLink.guardA else { return true }
        let ok = hookOK(sid: sid, parent: parent, sessions: NicknameStore.liveSessions().map { ($0.pid, $0.sessionId) }) && isClaude(parent)
            && isInstalled(exe: myExe, argv0: CommandLine.arguments[0], installed: installedPath, legacy: legacyPath)
        if !ok { note("hook 的呼叫者不是這個 session 的 Claude Code，不給放行效果", sid) }
        return ok
    }
    static func hookOK(sid: String, parent: Int32, sessions: [(pid: Int32, sid: String)]) -> Bool {
        sessions.contains { $0.pid == parent && $0.sid == sid }
    }
    public static func record(_ what: String, sid: String) { note(what, sid) }
    static func note(_ why: String, _ sid: String) {
        let o: [String: Any] = ["at": ISO8601DateFormatter().string(from: Date()), "sid": sid, "why": why, "ppid": Int(getppid())]
        guard var d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return }
        d.append(0x0A)
        try? FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let h = try? FileHandle(forWritingTo: log) { _ = try? h.seekToEnd(); try? h.write(contentsOf: d); try? h.close() } else { try? d.write(to: log) }
    }
}
