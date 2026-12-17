import Foundation

// 秘書連動（派工 T1024033803，10-24 Kang 拍板）：秘書原本只在組員發卡後才知道，開工與高風險步驟都事後才看到。
//   ① 開工卡：使用者直接下指令（UserPromptSubmit，不含 cross-session 訊息、看板轉送、背景通知）⇒ hook 提醒組員動手前先發
//      orbit card --kind start（--doing／--how／--touch／--outward），看板轉給秘書時前綴【開工】（CardRelay.text）。
//      組員不等秘書；秘書的修正下一輪送達。只轉組員寫的摘要，不轉使用者指令全文。
//   ② 動作預告：PreToolUse(Bash) 比對高風險指令（清單在 board/guard/preview.tsv，可改），執行前送「【動作預告】名字：類別・指令摘要」給秘書，不阻擋。
//      git push 不在這裡（1 樓保全守門照舊）。只看 Bash；Write／Edit 工具寫進 ~/.claude 不會經過這裡。
public enum CaptainLink {
    // MARK: ① 開工卡

    /// 這則 prompt 是不是使用者直接下的指令（要發開工卡）
    public static func needsStart(prompt: String?) -> Bool {
        guard let p = prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty else { return false }
        // 其他 session 的訊息、看板轉送、背景工作通知、系統訊息：都是包在 <…> 標籤裡進來的
        for tag in ["<cross-session-message", "<task-notification", "<system-reminder", "<local-command", "<command-name>", "<bash-"] where p.hasPrefix(tag) { return false }
        return true
    }

    /// 距上一道使用者指令多久以上算新任務（Penny 補規格 ②）
    public static let newTaskGap: TimeInterval = 10 * 60
    static func promptMark(_ sid: String) -> URL { Captain.dir.appendingPathComponent("prompts/\(sid)") }
    public static func lastPrompt(_ sid: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: promptMark(sid).path))?[.modificationDate] as? Date
    }
    public static func touchPrompt(_ sid: String) {
        let f = promptMark(sid)
        try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data().write(to: f)
    }

    /// 10 分鐘內的連續指令：只有換了任務才發
    public static func sameTaskContext(orbit: String, doing: String?) -> String {
        "【開工卡】你手上的任務是「\(doing ?? "（還沒報）")」。這道指令如果是同一件事接著做，不用發開工卡；換成新任務才在動手前發："
            + "\"\(orbit)\" card --kind start --role <修改|複核|設計|測試|研究|維運> --doing \"<新任務>\" --summary \"<要做什麼>\" --how \"<打算怎麼做>\" --touch \"<會動到什麼>\" --outward \"<對外動作或「無」>\""
    }

    /// 注入給組員的提醒（UserPromptSubmit 的 additionalContext）
    public static func startContext(orbit: String) -> String {
        """
        【開工卡】這是使用者直接下的指令。動手（讀檔以外的任何改動、跑會改東西的指令）之前，先用 Bash 發一張開工卡給秘書，發完直接開始做、不用等回覆：
        "\(orbit)" card --kind start --role <修改|複核|設計|測試|研究|維運> --doing "<這件事，10 個字內>" --summary "<要做什麼，一句話>" --how "<打算怎麼做>" --touch "<會動到哪些檔／repo／系統設定；沒有寫「無」>" --outward "<要不要 push、部署、對外傳訊息；沒有寫「無」>"
        只是聊天、回答問題、不動手的回合不用發。不要把使用者的原話整段貼進卡片。
        """
    }

    // MARK: ② 動作預告（兩級：擋＝等放行；告＝只通知）

    public struct Rule: Sendable, Equatable {
        public var name: String
        public var block: Bool               // true＝擋下等放行；false＝只預告
        public var pattern: String
        public init(name: String, block: Bool, pattern: String) { self.name = name; self.block = block; self.pattern = pattern }
    }

    /// 暫存區（rm 到這些地方不擋、mv 到這些地方不通知）
    static let temp = #"['"]?(?:/tmp/|/private/tmp/|/private/var/folders/|/var/folders/|\$\{?TMPDIR|\$TMP\b|[^\s;&|]*scratchpad)"#
    static let claudeDir = #"(?:~|\$HOME|\$\{HOME\}|/Users/[^/\s]+)/\.claude/(?:scripts|data)\b"#

    /// 預設清單（第一次用會寫成 preview.tsv，之後以檔案為準）。
    /// 比對的對象是「一段指令」（見 segments：以 ; && || | 換行切開、去掉 sudo／env 這類前綴、引號內容換成 Q），所以 ^ 就是指令的第一個詞
    public static var defaultRules: [Rule] { rules(LocalConfig.current) }
    public static func rules(_ local: LocalConfig) -> [Rule] { [
        Rule(name: "rm 刪除（暫存區以外）", block: true,
             // 重導向（2>/dev/null、>log）不是要刪的目標（10-24 BJ6M2：rm -rf "/tmp/WT" 2>/dev/null 被擋）
             pattern: #"^rm\s+(?:-[a-zA-Z]+\s+)*(?:[^\s;&|]+\s+)*?(?!"# + temp + #")(?!-)(?![0-9&]*[<>])[^\s;&|]+"#),
        // 10-31 使用者：mv 可以復原，改成只通知不擋（rm 刪了救不回來，照擋）
        Rule(name: "mv 到非暫存區", block: false,
             pattern: #"^mv\s+(?:[^\n]*?\s)?(?!"# + temp + #")(?![0-9&]*[<>])[^\s]+(?:\s+[0-9&]*[<>]>?\s*\S+)*\s*$"#),
        // 12-09 T1209040105（Vera 04:00 npx --yes wrangler@4 deploy 把 triplekill 上線沒被擋）：會改線上服務的部署／寫入都擋，名字一律「部署：」開頭，
        // 「放行！部署」（ReleaseWord、preapprovalActions 的「部署」）用字首一次涵蓋。npx／bunx／pnpm dlx／npm exec 前綴、@版本 都認（runner）
        Rule(name: "部署：firebase", block: true,
             pattern: #"^"# + runner + #"firebase(?:-tools)?(?:@\S+)?\s+(?:-\S+(?:\s+[^-\s]\S*)?\s+)*(?:deploy|hosting:channel:deploy|hosting:disable|\S+:delete|functions:secrets:(?:set|destroy)|database:(?:set|update|remove|push)|apphosting:\S+:create|appdistribution:distribute)\b"#),
        Rule(name: "部署：Cloudflare（wrangler）", block: true,
             // wrangler dev、kv … --local、d1 execute 沒帶 --remote（v4 預設本機）不算；kv／r2 put／delete 沒帶 --local 就當線上（v3 預設線上）
             pattern: #"^"# + runner + #"wrangler(?:@\S+)?\s+(?:-\S+(?:\s+[^-\s]\S*)?\s+)*(?:(?:deploy|publish|rollback)\b|versions\s+(?:deploy|upload|secret\s+(?:put|delete|bulk))\b|triggers\s+deploy\b|secret(?::bulk|\s+(?:put|delete|bulk))\b|pages\s+(?:deploy|publish|project\s+(?:create|delete|upload)|secret\s+(?:put|delete|bulk))\b|(?:kv(?::|\s+)(?:key|bulk)|r2\s+object)\s+(?:put|delete)\b(?=.*\s--remote\b|(?!.*\s--local\b))|d1\s+(?:execute|migrations\s+apply)\b(?=.*\s--remote\b)|d1\s+time-travel\s+restore\b|(?:d1|kv(?::|\s+)namespace|r2\s+bucket|queues|vectorize|hyperdrive)\s+(?:create|delete|rename)\b)"#),
        Rule(name: "部署：vercel／netlify／fly 等平台", block: true,
             pattern: #"^"# + runner + #"(?:vercel(?:@\S+)?(?![^\n]*?\s(?:dev|login|logout|whoami|ls|list|logs|inspect|build|link|pull|help|switch|teams|init|env\s+(?:ls|pull)|domains\s+ls|project\s+ls)\b)(?:\s|$)|(?:netlify|ntl)(?:@\S+)?\s+(?:-\S+\s+)*(?:deploy|env:(?:set|unset|import|clone)|sites:(?:create|delete)|functions:deploy)\b|(?:fly|flyctl)\s+(?:-\S+\s+)*(?:deploy|launch|scale|secrets\s+(?:set|unset|import)|apps\s+(?:create|destroy)|volumes\s+(?:create|destroy)|machines?\s+(?:run|update|destroy|start|stop|clone))\b|railway\s+(?:up|redeploy|variables\s+set|down)\b|surge\b|gh-pages\b|supabase\s+(?:-\S+\s+)*(?:db\s+(?:push|reset\s+--linked)|functions\s+(?:deploy|delete)|secrets\s+(?:set|unset)|projects\s+(?:create|delete))\b|heroku\s+(?:config:(?:set|unset)|releases:rollback|apps:(?:create|destroy)|ps:scale|container:(?:push|release))\b)"#),
        Rule(name: "部署：雲端主機與基礎設施", block: true,
             pattern: #"^"# + runner + #"(?:gcloud\s+(?!config\b|auth\b)(?:\S+\s+)*?(?:deploy|create|delete|update|patch|set-iam-policy|add-iam-policy-binding|remove-iam-policy-binding|replace|import)\b|aws\s+(?:-\S+\s+(?:[^-\s]\S*\s+)?)*(?:s3\s+(?:cp|sync|mv|rm|rb|mb)\b|s3api\s+(?:put|delete|create)-|cloudformation\s+(?:deploy|create-|update-|delete-)|\S+\s+(?:create|delete|put|update|publish)-)|(?:terraform|tofu)\s+(?:-\S+\s+)*(?:apply|destroy|import)\b|pulumi\s+(?:up|destroy|refresh)\b|cdk\s+(?:deploy|destroy)\b|(?:serverless|sls)\s+(?:deploy|remove)\b|kubectl\s+(?:\S+\s+)*?(?:apply|create|delete|replace|patch|scale|rollout\s+(?:restart|undo)|set|edit|annotate|label)\b|helm\s+(?:install|upgrade|uninstall|rollback|delete)\b)"#),
        Rule(name: "部署：發布套件與映像", block: true,
             pattern: #"^"# + runner + #"(?:(?:npm|pnpm|bun)\s+(?:-\S+\s+)*(?:publish|unpublish|deprecate|dist-tag\s+(?:add|rm))\b|yarn\s+(?:npm\s+)?publish\b|docker\s+(?:-\S+\s+)*(?:push|buildx\s+build\b.*\s--push)\b|cargo\s+publish\b|twine\s+upload\b|gem\s+push\b|pod\s+trunk\s+push\b)"#),
        Rule(name: "部署：package 腳本（npm run deploy…）", block: true,
                          // npm publish 本身歸「發布套件」；這條只管 package.json 裡叫 deploy／release／ship（或 run publish）的腳本
             pattern: #"^(?:npm\s+run(?:-script)?\s+|(?:pnpm|yarn|bun)\s+(?:run\s+)?)(?:deploy|release|ship|(?<=run\s)publish)(?:[:\-_]\S*)?(?:\s|$)"#),
        // 10-31 使用者：xcodebuild archive 只是本機打包、不對外，改成只通知；真正會上傳的 -exportArchive／altool 等照擋
        Rule(name: "App 封裝（xcodebuild archive）", block: false, pattern: #"^xcodebuild\b(?!.*\s-exportArchive\b).*\barchive\b"#),
        Rule(name: "App 上傳 App Store Connect", block: true,
             // 10-24 秘書：-exportArchive 前面是「-」，原本的 \b(-exportArchive) 永遠比不到 ⇒ Sam 的上傳沒擋到。匯出不論有沒有 upload 都擋
             pattern: #"^xcodebuild\b.*\s-exportArchive\b|^(?:xcrun\s+)?(?:altool\b|notarytool\s+submit\b)|^\S*(?:iTMSTransporter|Transporter)\b|^(?:bundle\s+exec\s+)?fastlane\s+(?:\S+\s+)?(?:deliver|pilot|upload_to_app_store|upload_to_testflight)\b"#),
        Rule(name: "LINE 對外傳訊（line_send.py）", block: true, pattern: #"^(?:python3?\s+(?:-\S+\s+)*)?\S*line_send\.py\b"#),
        // 10-24 秘書：Sam 在公開 repo 用 gh 留言／開 PR，開工卡回覆前就送出去了。這裡粗篩，Okle42 私有 repo 免擋的細判在 GHGuard
        Rule(name: "GitHub 公開發言（gh）", block: true,
             pattern: #"^(?:\S*/)?gh\s+(?:.*\s)?(?:issue\s+(?:comment|create)|pr\s+(?:create|comment|review)|release\s+create)\b|^(?:\S*/)?gh\s+(?:.*\s)?api\b.*\s(?:-X\s*|--method[\s=]+)(?:POST|PATCH|PUT|DELETE)\b|^(?:\S*/)?gh\s+(?:.*\s)?api\b.*\s(?:-f|-F|--field|--raw-field|--input)(?:\s|=)"#),
        Rule(name: "改系統設定（defaults write）", block: false, pattern: #"^defaults\s+(?:-currentHost\s+)?write\b"#),
        Rule(name: "寫入 ~/.claude/scripts 或 data", block: false,
             pattern: #"^(?:cp|mv|tee|install|ln|rsync)\b.*\s"# + claudeDir + #"\S*\s*$|>>?\s*"# + claudeDir + #"|^sed\s+-i\S*\s.*"# + claudeDir),
    ] + (local.winHosts ?? []).map { h in
        // 遠端 Windows 主機別名在本機設定 local.json 的 winHosts（LocalConfig）
        Rule(name: "遠端 Windows 寫入（ssh \(h)）", block: false,
             pattern: #"^ssh\s+"# + NSRegularExpression.escapedPattern(for: h) + #"\b.*\b(?:Set-|Remove-|New-Item|Rename-|Move-Item|Copy-Item|Stop-|Restart-|Install-|Uninstall-|reg(?:\.exe)?\s+(?:add|delete|import))"#)
    } }
    /// 套件執行器前綴：npx／bunx／pnpx（含 --yes、-p 套件 這類參數）、pnpm／yarn／bun dlx|exec|x、npm exec（--）；路徑（node_modules/.bin/）也認
    static let runner = #"(?:(?:npx|bunx|pnpx)\s+(?:-\S+(?:\s+[^-\s]\S*)?\s+)*|(?:pnpm|yarn|bun)\s+(?:dlx|exec|x)\s+(?:-\S+\s+)*|npm\s+exec\s+(?:-\S+(?:\s+[^-\s]\S*)?\s+)*(?:--\s+)?)?(?:\S*/)?"#
    /// preview.tsv 格式版本（舊格式的檔案會被換成新的預設）。v7：12-09 部署規則擴大（wrangler、vercel⋯），名字改成「部署：」開頭
    /// v8：12-10 本機補丁 0020／0022 先前也寫過「格式 v7」的檔（rm 規則放寬到所有 jobs/<id>/tmp、沒有部署規則）。
    /// 同名不同內容 ⇒ 那份檔不會被換掉，所以升 v8，換回 main 的預設（部署規則進來、rm 照 HarmlessGate 只放行自己剛建的檔）。
    /// 改了預設規則就要升一版、而且不能跟別處用過的名字撞（12-08 BSU6K、12-10）
    static let rulesVersion = "格式 v8"

    public static var rulesFile: URL {
        if let p = TestEnv.path("ORBIT_PREVIEW_RULES") { return URL(fileURLWithPath: p) }
        return Captain.dir.appendingPathComponent("guard/preview.tsv")
    }

    /// preview.tsv：一行「類別<TAB>擋|告<TAB>正規表示式」，# 開頭是註解；檔案不在就寫預設的
    public static func loadRules() -> [Rule] {
        let f = rulesFile
        guard let d = FileManager.default.contents(atPath: f.path), String(decoding: d, as: UTF8.self).contains(rulesVersion) else {
            let owner = LocalConfig.current.ownerName
            let head = "# 動作預告（T1024033803 ②，\(rulesVersion)）：一行「類別<TAB>擋|告<TAB>正規表示式」，不分大小寫。\n"
                + "# 比對的是「一段指令」：以 ; && || | 換行切開、去掉 sudo／env／VAR=值 前綴，引號內容換成 Q（ssh 那段保留引號內容），heredoc 內文拿掉 ⇒ ^ 就是指令的第一個詞。\n"
                + "# 擋＝先擋下、等秘書轉述\(owner)的決定（orbit release）或\(owner)在那個 session 打「放行！單號」；告＝只通知秘書不擋。# 開頭是註解，刪掉這個檔會重寫預設\n"
            let body = defaultRules.map { "\($0.name)\t\($0.block ? "擋" : "告")\t\($0.pattern)" }.joined(separator: "\n") + "\n"
            try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? (head + body).write(to: f, atomically: true, encoding: .utf8)
            return defaultRules
        }
        return parseRules(String(decoding: d, as: UTF8.self))
    }

    public static func parseRules(_ text: String) -> [Rule] {
        text.split(separator: "\n").compactMap { line in
            guard !line.hasPrefix("#") else { return nil }
            let f = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard f.count == 3, !f[0].isEmpty, !f[2].isEmpty else { return nil }
            return Rule(name: f[0], block: f[1] == "擋", pattern: f[2])
        }
    }

    /// 把整條 Bash 指令切成會被執行的「一段段指令」（秘書 10-24：關鍵字只算出現在指令層級的，引號、heredoc、python -c 參數內的不算）
    ///   1. 拿掉 heredoc 內文  2. 依引號外的 ; && || | & 換行切段  3. 去掉 sudo／env／VAR=值／time／nohup／( { ! 這類前綴
    ///   4. 引號內容換成 Q（ssh 開頭的那段保留：遠端要跑的指令就在引號裡）
    public static func segments(_ cmd: String) -> [String] { segmentPairs(cmd).map(\.norm) }

    /// (原文, 比對用)：原文給預告摘要（秘書要看到「命中的那一段」，10-24 BR9R8 只看開頭判錯）
    public static func segmentPairs(_ cmd: String) -> [(raw: String, norm: String)] {
        var heredoc = false
        let (segs, piped, assigns) = split(cmd)
        if guardA, let code = Unwrap.heredocCode(cmd), Unwrap.deletes(code) { heredoc = true }
        var out: [(raw: String, norm: String)] = []
        for (k, s) in segs.enumerated() {
            if isOrbit(s) { if let sub = internalOrbit(s) { out.append((s, sub)) }
                if guardA { for x in Unwrap.substitutions(s).flatMap({ Unwrap.all($0, depth: 1) }) { out.append((s, internalOrbit(x) ?? (isOrbit(x) ? "Q" : x))) } }        // 參數裡的 $( … )、` … ` 照看
                continue }        // orbit 自己的指令（card／b1／release…）整段不看；內部子指令要擋
            let norm = s.hasPrefix("ssh ") ? s : blankQuotes(s)        // 引號內容換成 Q（ssh 那段保留：遠端指令在引號裡）
            out.append((s, norm))
            if guardA { for v in Unwrap.variable(s, in: cmd) {        // 變數當指令名
                if isOrbit(v) { if let sub = internalOrbit(v) { out.append((s, sub)) } } else { for x in v == Unwrap.opaque ? [v] : [blankQuotes(v)] + Unwrap.inner(v) { out.append((s, x)) } }
            } }
            if guardA { for x in Unwrap.inner(s) where x != norm { out.append((s, internalOrbit(x) ?? (isOrbit(x) ? "Q" : x))) } }
            if guardA, piped.contains(k), Unwrap.shells.contains(Unwrap.base(Unwrap.tokens(s).first ?? "")), Unwrap.tokens(s).dropFirst().allSatisfy({ $0 == "-" || $0 == "-s" }) { out.append((s, Unwrap.opaque)) }
        }
        // 前面被拿掉的賦值（A="$( … )"）裡的替換也會跑
        if guardA { for a in assigns { for x in Unwrap.substitutions(a).flatMap({ Unwrap.all($0, depth: 1) }) { out.append((a, internalOrbit(x) ?? (isOrbit(x) ? "Q" : x))) } } }
        if heredoc { out.append(("程式 heredoc 刪檔", "rm ‹程式刪檔›")) }
        return out
    }
    /// 內建規則（不看 preview.tsv）：解不開的包裝、hook 用的內部子指令
    static let builtin = [Rule(name: opaqueRule, block: true, pattern: "^" + Unwrap.opaque),
                          Rule(name: internalRule, block: true, pattern: "^‹orbit 內部指令›")]
    static let opaqueRule = "包裝指令（看不出要跑什麼）"
    public static let internalRule = "orbit 內部指令"
    /// AI 可以用的子指令；其他都是給 hook 或人用的
    public static let aiCommands: Set<String> = ["card", "task", "tasks", "roster", "captain", "asks", "b1", "names", "role", "release", "preview-check", "caps", "web", "guard", "help", "3d", "front", "cool", "void"]   // void：撤自己的放行單（T1208 Kyle）。cool：12-06 溫度風扇守門員（= cool42 指令；改風扇只寫設定檔或要 sudo）。front：T1202160349 唯讀，看 front.log 最近幾次換前景。3d：T1130215434 給使用者看 3D／圖片（含 --replace、--close），只動自己衛星的面板。sat 不在這裡：只有秘書能開新衛星（satGate）
    /// T1201223327（Keng 12-01「只讓秘書能開新衛星，組員不行」）：orbit sat 不放進 aiCommands，照內部指令擋；
    /// 看板的秘書（CaptainStore.captain 的 sessionId）跑 ⇒ pass（hook 本來就不擋秘書）；其他組員 ⇒ ticket（照舊擋、走放行單）；
    /// 讀不到是誰（hook 沒帶 session_id）⇒ deny，不可因為沒有身分就整段不檢查而放行。指令裡沒有 orbit sat ⇒ nil（不管）
    public enum SatGate: Equatable, Sendable { case pass, ticket, deny }
    public static func satGate(_ cmd: String, sid: String?, captain: String?) -> SatGate? {
        guard segmentPairs(cmd).contains(where: { $0.norm == "‹orbit 內部指令›sat" }) else { return nil }
        guard let sid, !sid.isEmpty else { return .deny }
        guard let captain, !captain.isEmpty, sid == captain else { return .ticket }
        return .pass
    }
    static func internalOrbit(_ s: String) -> String? {
        guard guardA, isOrbit(s) else { return nil }
        let t = Unwrap.tokens(s)
        guard t.count > 1, !t[1].hasPrefix("-"), !t[1].hasPrefix(">"), !t[1].hasPrefix("2>"), !aiCommands.contains(t[1]) else { return nil }
        return "‹orbit 內部指令›" + t[1]
    }
    /// 包裝裡面再切一次用（去前綴、不含 orbit 判斷）
    static func rawSegments(_ cmd: String) -> [String] { split(cmd).segs }
    /// 防冒充方案 A 開著嗎（Keng 在 Orbit42 選單關、系統驗證過才關，30 分鐘自動恢復：GuardOff）
    public static var guardA: Bool { GuardOff.current() == nil }

    static func split(_ cmd: String) -> (segs: [String], piped: Set<Int>, assigns: [String]) {
        var t = cmd
        // 同一條指令前面把變數設成暫存路徑（T=$(mktemp -d)、S=/private/tmp/…、D="$TMPDIR/x"）⇒ 後面的 $T、${T} 當成 /tmp/ 底下（秘書 10-24：BKZQP 誤擋）
        if let re = try? NSRegularExpression(pattern: #"(?:^|[;&|\n(]|\s)(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)=["']?(?:\$\(\s*mktemp\b|/tmp/|/private/tmp/|/private/var/folders/|/var/folders/|\$\{?TMPDIR\b|\$\{?TMP\b|[^\s;&|"']*scratchpad)"#) {
            let names = Set(re.matches(in: t, range: NSRange(t.startIndex..., in: t)).compactMap { Range($0.range(at: 1), in: t).map { String(t[$0]) } })
            for n in names {
                if let v = try? NSRegularExpression(pattern: "\\$\\{?" + n + "\\b\\}?") {
                    t = v.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "/tmp/" + n)
                }
            }
        }
        if let re = try? NSRegularExpression(pattern: #"<<-?\s*['"]?(\w+)['"]?([^\n]*)\n.*?\n\s*\1\b"#, options: [.dotMatchesLineSeparators]) {
            t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "$2")
        }
        // 引號外的分隔符切段（保留原文，第 4 步才換引號內容）
        var raw: [String] = [], afterPipe: Set<Int> = [], cur = "", q: Character? = nil, esc = false
        let cs = Array(t)
        var i = 0
        while i < cs.count {
            let c = cs[i]
            if esc { cur.append(c); esc = false; i += 1; continue }
            if c == "\\", q != "'" { esc = true; cur.append(c); i += 1; continue }
            if let qq = q { if c == qq { q = nil }; cur.append(c); i += 1; continue }
            if c == "'" || c == "\"" { q = c; cur.append(c); i += 1; continue }
            if c == ";" || c == "|" || c == "&" || c == "\n" || c == "(" || c == ")" || c == "`" {
                raw.append(cur); cur = ""
                if i + 1 < cs.count, (c == "|" || c == "&"), cs[i + 1] == c { i += 1 } else if c == "|" { afterPipe.insert(raw.count) }
                i += 1; continue
            }
            if c == "$", i + 1 < cs.count, cs[i + 1] == "(" { raw.append(cur); cur = ""; i += 2; continue }   // $( … ) 裡也是指令
            cur.append(c); i += 1
        }
        raw.append(cur)
        let prefix = try? NSRegularExpression(pattern: #"^(?:\s+|[{!]\s*|(?:sudo|env|time|nohup|exec|command|then|do|else|if|while|until)\s+(?:-\S+\s+)*|[A-Za-z_][A-Za-z0-9_]*=(?:'[^']*'|"(?:[^"\\]|\\.)*"|\S*)\s*)+"#)
        var segs: [String] = [], piped: Set<Int> = [], assigns: [String] = []
        for (k, seg) in raw.enumerated() {
            var s = seg
            if let prefix { s = prefix.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "") }
            s = s.trimmingCharacters(in: .whitespaces)
            let cut = seg.hasSuffix(s) || s.isEmpty ? String(seg.dropLast(s.count)) : seg.trimmingCharacters(in: .whitespaces).hasSuffix(s) ? String(seg.trimmingCharacters(in: .whitespaces).dropLast(s.count)) : seg
            if cut.contains("\"") { assigns.append(cut) }
            guard !s.isEmpty else { continue }
            if afterPipe.contains(k) { piped.insert(segs.count) }
            segs.append(s)
        }
        return (segs, piped, assigns)
    }

    /// 這段指令是不是 orbit 本身（"…/Orbit42/bin/orbit" card …、orbit b1 post …）
    static func isOrbit(_ s: String) -> Bool {
        var first = s
        if let q = s.first, q == "\"" || q == "'" { first = String(s.dropFirst().prefix { $0 != q }) }
        else { first = String(s.prefix { !$0.isWhitespace }) }
        return first == "orbit" || first.hasSuffix("/orbit")
            || first == Legacy.cliName || first.hasSuffix("/" + Legacy.cliName)      // 11-26 改名前的舊路徑（轉接到 orbit）照樣認
    }

    /// 引號內容換成 Q，但開頭的暫存路徑字首留著（"/tmp/… → "/tmp/Q"），讓 rm／mv 的暫存區判斷還看得到
    static func blankQuotes(_ s: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"(['"])([^'"]*)\1"#) else { return s }
        var out = "", last = s.startIndex
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let r = Range(m.range, in: s), let br = Range(m.range(at: 2), in: s), let qr = Range(m.range(at: 1), in: s) else { continue }
            out += s[last..<r.lowerBound]
            let body = String(s[br]), qc = String(s[qr])
            let keep = ["/tmp/", "/private/tmp/", "/private/var/folders/", "/var/folders/", "$TMPDIR", "${TMPDIR", "$TMP/"].first { body.hasPrefix($0) }
                ?? (body.contains("scratchpad") ? "scratchpad/" : nil)
            out += qc + (keep ?? "") + "Q" + qc
            last = r.upperBound
        }
        return out + s[last...]
    }

    /// 命中的規則（依清單順序；任一段指令符合就算）
    public static func match(_ cmd: String, rules: [Rule]) -> [Rule] { hits(cmd, rules: rules).map(\.rule) }

    /// 命中的規則＋命中的那一段原文（第一段符合的）
    public static func hits(_ cmd: String, rules: [Rule]) -> [(rule: Rule, segment: String)] {
        let segs = segmentPairs(cmd)
        return (rules + builtin).compactMap { r in
            guard let re = try? NSRegularExpression(pattern: r.pattern, options: [.caseInsensitive]),
                  let seg = segs.first(where: { re.firstMatch(in: $0.norm, range: NSRange($0.norm.startIndex..., in: $0.norm)) != nil }) else { return nil }
            return (r, seg.raw)
        }
    }

    /// 預告摘要：命中的那幾段（去重複）；整條指令比命中段長就標「（整條共 N 段）」
    public static func hitSummary(_ cmd: String, _ hs: [(rule: Rule, segment: String)]) -> String {
        var segs: [String] = []
        for h in hs where !segs.contains(h.segment) { segs.append(h.segment) }
        let n = segmentPairs(cmd).count
        return segs.map { summary($0) }.joined(separator: " ／ ") + (n > segs.count ? "（整條共 \(n) 段，只列命中的）" : "")
    }

    /// 指令摘要：壓成一行、長字串（金鑰、token 長相）遮掉、LINE 訊息內容不帶、最多 160 字
    public static func summary(_ cmd: String) -> String {
        var t = cmd
        if let r = t.range(of: "line_send.py") { t = String(t[..<r.upperBound]) + " ‹訊息內容略›" }
        t = t.replacingOccurrences(of: "\n", with: " ⏎ ")
        if let re = try? NSRegularExpression(pattern: #"[A-Za-z0-9_\-+=]{32,}"#) {
            t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "‹長字串›")
        }
        t = t.trimmingCharacters(in: .whitespaces)
        return t.count > 160 ? String(t.prefix(160)) + "⋯" : t
    }

    /// 擋下等放行用的指紋：只看命中「擋」規則的那幾段（規則名＋那段原文，去掉多的空白）。
    /// T1025044431（10-24 Tina BKDDE → B6Q44）：原本拿整條指令算，第一次前面多一行 orbit card（開工卡）、重跑時沒有，
    /// 指紋就對不上 ⇒ 放行後一字不差重跑又被擋。cd、tail、orbit 這些沒命中的段落不影響；真的換了要擋的動作才算新指令
    public static func blockFingerprint(_ cmd: String, rules: [Rule]) -> String {
        let segs = segmentPairs(cmd)
        var parts: [String] = []
        for r in rules where r.block {
            guard let re = try? NSRegularExpression(pattern: r.pattern, options: [.caseInsensitive]) else { continue }
            for sg in segs where re.firstMatch(in: sg.norm, range: NSRange(sg.norm.startIndex..., in: sg.norm)) != nil {
                parts.append(r.name + "\t" + sg.raw.split(whereSeparator: \.isWhitespace).joined(separator: " "))
            }
        }
        return parts.isEmpty ? fingerprint(cmd) : fingerprint(parts.joined(separator: "\n"))
    }

    /// 指令指紋（放行比對用；FNV-1a 64）
    public static func fingerprint(_ cmd: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in cmd.trimmingCharacters(in: .whitespacesAndNewlines).utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    public static func label(_ name: String, _ project: String?) -> String { name + ((project ?? "").isEmpty ? "" : "（\(project!)）") }

    /// 擋下時給 AI 的理由
    public static func denyReason(_ item: CaptainInboxItem) -> String {
        let owner = LocalConfig.current.ownerName
        return "⛔️ 這個指令需要放行才能跑（\(item.kinds.joined(separator: "、"))，單號 \(item.id)）。已通知秘書，不要重試、不要換寫法繞過，也不要自己跑 orbit release。\n"
            + "要放行請秘書轉述\(owner)的決定（秘書跑 orbit release \(item.id)），或\(owner)在這個 session 打：放行！\(item.id)（一次放行所有在等的單＝放行！全部；要用打的、要有驚嘆號；說「部署」「push」不算，語音聽寫通常沒有驚嘆號）。放行後再跑一次同一個指令（30 分鐘內有效；真的跑成功一次就用掉，被別道關卡擋掉沒跑的可以照原樣再跑）。\n"
            + (item.kinds.contains(opaqueRule) ? "這次是看不出要跑什麼：請把當指令用的變數、eval、sh -c \"$變數\"、管線餵給 sh 這類寫法，換成實際的指令直接寫出來再跑，就會照內容判斷（這不算繞過）。\n" : "")
            + (CaptainStore.captain()?.sessionId == item.sid ? "等的時候用 orbit card --status blocked 回報卡在哪"
               // T1130205236：組員卡也放「放行！單號」⇒ 同一張單在 Keng 面前出現兩次、按兩次
               : "等的時候只發 orbit card --status blocked 狀態卡說卡在哪；卡片 --ask 不要放「放行！\(item.id)」選項，由秘書那邊問")
            + "；能改用暫存區（scratchpad、/tmp）的就改用。"
    }

    /// 擋下：立即送秘書
    public static func blockText(_ item: CaptainInboxItem) -> String {
        let owner = LocalConfig.current.ownerName
        return "【動作預告・擋下 \(item.id)】\(label(item.name, item.project))：\(item.kinds.joined(separator: "、"))・\(item.text)\n"
            + "（已擋下等放行。\(owner)說「放行！」才可 orbit release \(item.id)；秘書不能自己決定放行對外動作）"
    }

    /// 要不要立刻推給秘書：只有擋下等放行的；開工卡和不擋的預告只寫收件匣（11-24 Keng）
    public static func pushNow(_ i: CaptainInboxItem) -> Bool { i.kind == .block && !i.delivered }

    // MARK: ③ 秘書鬧鐘

    public static let alarmKey = "captain.alarmMinutes"
    /// 11-26 秘書省用量：預設 120 分鐘（原本 30）；沒事不送（alarmShouldPush 比對簽章）。設 0 或負數＝關
    public static let alarmDefaultMinutes: Double = 120
    public static func alarmMinutes(_ d: UserDefaults?) -> Double {
        (d?.object(forKey: alarmKey) as? NSNumber)?.doubleValue ?? alarmDefaultMinutes
    }
    public static let idleAfter: TimeInterval = 30 * 60

    /// 名冊一行摘要＋指紋（沒變化就只送一行）
    public static func alarm(_ r: Roster, pending: Int, now: Date) -> (text: String, sig: String) {
        let crew = r.entries.filter { !$0.captain }.sorted { $0.name < $1.name }
        let idle = crew.filter { e in e.lastActivity.map { now.timeIntervalSince($0) > idleAfter } ?? true }.map(\.name)
        let ctx = crew.map { "\($0.name) \($0.ctx.map { "\($0)%" } ?? "–")" }
        let base = crew.map { "\($0.name):\(($0.ctx ?? -10) / 10)" }.joined(separator: ",") + "|" + idle.joined(separator: ",") + "|\(pending)"
        let wrapped = crew.compactMap { e in e.handover.map { "\(e.name)（\($0)）" } }
        let sig = base + "|" + wrapped.joined(separator: ",")
        var t = "【巡檢時間】在線 \(crew.count) 人（不含秘書）"
        if !ctx.isEmpty { t += "；ctx：" + ctx.joined(separator: "、") }
        t += "；閒置超過 30 分鐘：" + (idle.isEmpty ? "沒有" : idle.joined(separator: "、"))
        if !wrapped.isEmpty { t += "；已收尾、還沒 /clear：" + wrapped.joined(separator: "、") }
        if pending > 0 { t += "；收件匣未處理 \(pending) 則（orbit captain 看）" }
        t += "\n（看 orbit roster、orbit tasks、orbit b1 read）"
        return (t, sig)
    }
    public static func alarmUnchanged(crew n: Int) -> String { "【巡檢時間】無變化（在線 \(n) 人，跟上次一樣）" }

    // MARK: ③' 安靜巡檢（11-10：秘書被巡檢叫醒一週 228 次，多半「無變化」）
    //   captain.alarmQuiet（預設 true）：只有要秘書動手的事才推——有人卡住／待審、ctx 到門檻、有派工單卻閒太久、
    //   收件匣有沒 ack 的擋下。要處理的事跟上次推的一樣（或沒有）⇒ 不推。設 false 回到每次都推（含「無變化」）。
    public static let alarmQuietKey = "captain.alarmQuiet"

    /// 要秘書處理的事（每項一句）＋指紋；空的＝不用推
    public static func alarmActions(_ r: Roster, openTaskSessions: Set<String>, inbox: [CaptainInboxItem], ctxLimit: Int, now: Date) -> (reasons: [String], sig: String) {
        let crew = r.entries.filter { !$0.captain }.sorted { $0.name < $1.name }
        let stuck = crew.filter { $0.column == .stuck }.map(\.name)
        let review = crew.filter { $0.column == .review }.map(\.name)
        let full = crew.filter { $0.handover == nil && ($0.ctxTokens ?? 0) >= ctxLimit }
        let idle = crew.filter { e in openTaskSessions.contains(e.sessionId) && (e.lastActivity.map { now.timeIntervalSince($0) > idleAfter } ?? true) }.map(\.name)
        // 擋下：還沒放行、沒 ack（開工卡、不擋的預告只留收件匣，不為它們叫醒秘書）
        let open = inbox.filter { $0.acked == nil && $0.waitingRelease(now: now) }
        var out: [String] = []
        if !stuck.isEmpty { out.append("卡住：" + stuck.joined(separator: "、")) }
        if !review.isEmpty { out.append("待審／等回答：" + review.joined(separator: "、")) }
        if !full.isEmpty { out.append("ctx 到門檻 \(ctxLimit / 1000)k：" + full.map { "\($0.name) \(($0.ctxTokens ?? 0) / 1000)k" }.joined(separator: "、")) }
        if !idle.isEmpty { out.append("有派工單卻閒置超過 30 分鐘：" + idle.joined(separator: "、")) }
        if !open.isEmpty { out.append("真的在等\(LocalConfig.current.ownerName)放行 \(open.count) 則：" + open.map(\.id).joined(separator: "、")) }
        let sig = [stuck.joined(separator: ","), review.joined(separator: ","), full.map(\.name).joined(separator: ","),
                   idle.joined(separator: ","), open.map(\.id).sorted().joined(separator: ",")].joined(separator: "|")
        return (out, out.isEmpty ? "" : sig)
    }

    /// 有要處理的事、而且跟上次推的不一樣才推
    public static func alarmShouldPush(reasons: [String], sig: String, last: String?) -> Bool { !reasons.isEmpty && sig != last }

    /// 上次巡檢的指紋（存檔：App 重開後一樣的事不重推）
    public static func loadAlarmSig(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    public static func saveAlarmSig(_ sig: String, _ url: URL) { try? sig.write(to: url, atomically: true, encoding: .utf8) }

    /// 安靜巡檢全文：要處理的事放最前面，再接原本的名冊摘要
    public static func alarmQuietText(reasons: [String], full: String, closed: [CaptainInboxItem] = []) -> String {
        "【巡檢時間】要處理：" + reasons.joined(separator: "；") + "\n" + closedLine(closed) + full.replacingOccurrences(of: "【巡檢時間】", with: "")
    }

    /// 12-01：已過期／作廢的擋單另列一行（只是告知、不用處理、不會因為它叫醒秘書）
    public static func closedLine(_ xs: [CaptainInboxItem]) -> String {
        let v = xs.filter { $0.voided != nil }.map(\.id), e = xs.filter { $0.voided == nil && $0.expired != nil }.map(\.id)
        var parts: [String] = []
        if !v.isEmpty { parts.append("作廢 " + v.joined(separator: "、")) }
        if !e.isEmpty { parts.append("過期 " + e.joined(separator: "、")) }
        return parts.isEmpty ? "" : "（不用處理：已" + parts.joined(separator: "；已") + "）\n"
    }

    // MARK: ⑥ 秘書換哨提醒（11-10：組員到 board.ctxTokens 會自動收尾，秘書沒有；秘書不自動 /clear，只提醒一次）
    //   captain.ctxTokens（沒設過＝300k〔11-26 從 750k 降〕；Keng 本機設 750k。範圍同 ContextGuard 250k–1000k；設負數＝關）
    //   守則文字讀實際值（Captain.manual），不要再寫死數字（11-30 T1130220551）
    public static let captainCtxKey = "captain.ctxTokens"
    public static let captainCtxDefault = 300_000
    public static func captainCtxLimit(_ d: UserDefaults?) -> Int? {
        let v = d?.object(forKey: captainCtxKey) as? Int ?? captainCtxDefault
        return v < 0 ? nil : ContextGuard.clamp(v == 0 ? captainCtxDefault : v)
    }

    /// 這次要不要送【換哨提醒】：秘書 ctx 過門檻、這個 session 還沒送過。回傳要送的文字＋更新後的已送集合
    public static func shiftReminder(_ r: Roster, limit: Int?, sent: Set<String>, owner: String = LocalConfig.current.ownerName,
                                     handoff: String = LocalConfig.current.captainHandoffName) -> (text: String?, sent: Set<String>) {
        guard let limit, let cap = r.entries.first(where: { $0.captain }) else { return (nil, sent) }
        let t = cap.ctxTokens ?? 0
        var s = sent
        if t < limit { s.remove(cap.sessionId); return (nil, s) }      // 降下來就重新計
        guard !s.contains(cap.sessionId) else { return (nil, s) }
        s.insert(cap.sessionId)
        let text = "【換哨提醒】秘書 context 已用 \(t / 1000)k（門檻 \(limit / 1000)k）。請現在：①把目前狀態（進行中的派工單、等誰回覆、要\(owner)決定的事、下一步）更新到 \(handoff) 最上段；"
            + "②請\(owner)在這個視窗打 /clear，再說「換哨」，新 context 會讀交接接手。看板不會自動 /clear 秘書；這則只送一次。"
        return (text, s)
    }
}

// MARK: ④ 秘書收件匣（board/captain-inbox/<id>.json：開工卡、預告、擋下；新秘書 orbit captain 先印未處理的）

public struct CaptainInboxItem: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case start, notice, block }
    public var id: String
    public var kind: Kind
    public var at: Date
    public var sid: String
    public var name: String
    public var project: String?
    public var kinds: [String]            // 預告的類別（開工卡＝空）
    public var text: String               // 指令摘要／開工卡一句話
    public var fingerprint: String?       // 擋下的指令指紋
    public var delivered = false          // 送到秘書了
    public var released: Date?            // 擋下的：放行時間
    public var used: Date?                // 放行後真的跑了（T1210014519：PostToolUse 確認指令有執行才標，見 confirmRan）
    public var acked: Date?               // 秘書處理過（orbit captain ack）：不再算「未處理」
    public var tried: Date?               // T1210014519：放行後 gate 放過的時間（還不知道指令有沒有真的跑：可能被別道守衛擋掉）
    public var triedCommand: String?      // 放過的那條指令的指紋（CaptainLink.fingerprint）；PostToolUse 拿同一條指令來確認
    public var voided: Date? = nil        // 12-01 作廢（orbit void）：不放行、不執行，巡檢不再列
    public var voidBy: String? = nil      // 誰作廢的（名字）
    public var voidWhy: String? = nil     // 作廢原因
    public var expired: Date? = nil       // 12-01 擋單超過 blockWindow 沒放行：看板標過期的時間
    public init(id: String, kind: Kind, at: Date, sid: String, name: String, project: String?, kinds: [String] = [], text: String, fingerprint: String? = nil) {
        self.id = id; self.kind = kind; self.at = at; self.sid = sid; self.name = name; self.project = project; self.kinds = kinds; self.text = text; self.fingerprint = fingerprint
    }
    /// 一行（orbit captain 印）
    public var line: String {
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"
        let tag = kind == .start ? "開工" : kind == .notice ? "預告"
            : released != nil ? "已放行" : voided != nil ? "已作廢" : expired != nil ? "已過期" : "擋下・等放行"
        return "\(id) \(f.string(from: at)) [\(tag)] \(CaptainLink.label(name, project))：" + (kinds.isEmpty ? "" : kinds.joined(separator: "、") + "・") + text
            + (voided != nil ? "（\(voidBy ?? "?") 作廢" + (voidWhy.map { "：\($0)" } ?? "") + "）" : "")
    }
    /// 真的還在等放行：擋下、沒放行、沒作廢、沒過期（blockWindow 內）
    public func waitingRelease(now: Date) -> Bool {
        kind == .block && released == nil && voided == nil && expired == nil && now.timeIntervalSince(at) < CaptainInbox.blockWindow
    }
}

/// 放行紀錄（board/permits/releases.jsonl；事後稽核：誰、什麼時候、用哪種方式放行了哪一個）
public struct ReleaseRecord: Codable, Sendable, Equatable {
    public var at: Date
    public var id: String
    public var by: String                 // 放行者 sessionId
    public var byName: String
    public var target: String             // 被擋的 session
    public var summary: String
    public var source: String             // "release 指令"／"使用者輸入"
    public init(at: Date, id: String, by: String, byName: String, target: String, summary: String, source: String) {
        self.at = at; self.id = id; self.by = by; self.byName = byName; self.target = target; self.summary = summary; self.source = source
    }
}

public enum CaptainInbox {
    public static var dir: URL {
        if let p = TestEnv.path("ORBIT_CAPTAIN_INBOX") { return URL(fileURLWithPath: p, isDirectory: true) }
        return Captain.dir.appendingPathComponent("captain-inbox", isDirectory: true)
    }
    public static var releaseLog: URL {
        if let p = TestEnv.path("ORBIT_RELEASE_LOG") { return URL(fileURLWithPath: p) }
        return Captain.dir.appendingPathComponent("permits/releases.jsonl")
    }
    /// 放行有效時間
    public static let releaseTTL: TimeInterval = 30 * 60
    /// 擋單能被放行的期限（release 只找這段時間內的單）。重試沿用舊單也要同一個期限，
    /// 不然過期的單會一直被沿用、卻永遠放行不了（11-07 Surface：10-31 的 BCU9J 一週後還在被沿用，打「放行」都找不到）
    public static let blockWindow: TimeInterval = 86400

    public static func newID(_ kind: CaptainInboxItem.Kind) -> String {
        let a = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        return (kind == .block ? "B" : kind == .notice ? "N" : "S") + String((0..<4).map { _ in a.randomElement()! })
    }

    @discardableResult
    public static func save(_ i: CaptainInboxItem) -> Bool {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let d = try? BoardJSON.encoder.encode(i) else { return false }
        return (try? d.write(to: dir.appendingPathComponent(i.id + ".json"), options: .atomic)) != nil
    }

    public static func all() -> [CaptainInboxItem] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".json") }.compactMap {
            fm.contents(atPath: dir.appendingPathComponent($0).path).flatMap { try? BoardJSON.decoder.decode(CaptainInboxItem.self, from: $0) }
        }.sorted { $0.at < $1.at }
    }

    public static func item(_ id: String) -> CaptainInboxItem? {
        FileManager.default.contents(atPath: dir.appendingPathComponent(id.uppercased() + ".json").path).flatMap { try? BoardJSON.decoder.decode(CaptainInboxItem.self, from: $0) }
    }

    /// 7 天前的刪掉；擋單超過 blockWindow 沒放行、沒作廢的標過期（看板刷新、巡檢時順便）
    public static func prune(now: Date) {
        for i in all() where now.timeIntervalSince(i.at) > 7 * 86400 { try? FileManager.default.removeItem(at: dir.appendingPathComponent(i.id + ".json")) }
        expire(now: now)
    }

    /// 12-01：擋單超過 blockWindow 還沒放行／作廢 ⇒ 標過期（巡檢不再列，收件匣顯示「已過期」）；回傳這次標了幾張
    @discardableResult
    public static func expire(now: Date) -> [CaptainInboxItem] {
        var out: [CaptainInboxItem] = []
        for var i in all() where i.kind == .block && i.released == nil && i.voided == nil && i.expired == nil && now.timeIntervalSince(i.at) >= blockWindow {
            i.expired = now; save(i); out.append(i)
        }
        return out
    }

    /// 真的還在等放行的擋單（沒放行、沒作廢、沒過期）
    public static func openBlocks(now: Date) -> [CaptainInboxItem] { all().filter { $0.waitingRelease(now: now) } }

    /// 未處理：秘書還沒 ack、而且沒送到秘書的或還在等放行的（24 小時內）；作廢、過期的不算
    public static func pending(now: Date) -> [CaptainInboxItem] {
        all().filter { $0.acked == nil && $0.voided == nil && $0.expired == nil && now.timeIntervalSince($0.at) < blockWindow
            && (!$0.delivered || $0.waitingRelease(now: now)) }
    }

    /// 已過期／作廢、還在最近一天內的擋單（巡檢另外列一行，只是告知，不算要處理）
    public static func closedBlocks(now: Date) -> [CaptainInboxItem] {
        all().filter { i in
            guard i.kind == .block, i.released == nil, let t = i.voided ?? i.expired else { return false }
            return now.timeIntervalSince(t) < 86400
        }
    }

    public static var voidLog: URL {
        if let p = TestEnv.path("ORBIT_VOID_LOG") { return URL(fileURLWithPath: p) }
        return Captain.dir.appendingPathComponent("permits/voids.jsonl")
    }

    public enum VoidResult: Equatable, Sendable {
        case voided(CaptainInboxItem)
        case notFound
        case notBlock
        case alreadyReleased
        case alreadyVoided(CaptainInboxItem)
        case notAllowed
    }

    /// 12-01 作廢擋單（orbit void）：不是放行、不會執行指令；只有秘書或發這張單的那個 session 可以。
    /// 記一筆到 board/permits/voids.jsonl（欄位同 releases.jsonl，summary 帶原因）
    public static func void(id: String, by sid: String, byName: String, isCaptain: Bool, why: String?, now: Date) -> VoidResult {
        guard var i = item(id) else { return .notFound }
        guard i.kind == .block else { return .notBlock }
        guard isCaptain || i.sid == sid else { return .notAllowed }
        if i.released != nil { return .alreadyReleased }
        if i.voided != nil { return .alreadyVoided(i) }
        let w = why.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        i.voided = now; i.voidBy = byName; i.voidWhy = w; i.acked = i.acked ?? now
        save(i)
        let r = ReleaseRecord(at: now, id: i.id, by: sid, byName: byName, target: i.sid,
                              summary: i.text + (w.map { "｜作廢原因：\($0)" } ?? ""), source: "void 指令（作廢，不放行）")
        if var d = try? BoardJSON.encoder.encode(r) {
            d.append(0x0A)
            try? FileManager.default.createDirectory(at: voidLog.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let h = try? FileHandle(forWritingTo: voidLog) { _ = try? h.seekToEnd(); try? h.write(contentsOf: d); try? h.close() }
            else { try? d.write(to: voidLog, options: .atomic) }
        }
        return .voided(i)
    }

    public static func voids() -> [ReleaseRecord] {
        guard let d = FileManager.default.contents(atPath: voidLog.path) else { return [] }
        return d.split(separator: 0x0A).compactMap { try? BoardJSON.decoder.decode(ReleaseRecord.self, from: Data($0)) }
    }

    /// 秘書標已處理：單號或 all（全部未處理的）；回傳標了幾筆
    @discardableResult
    public static func ack(_ id: String, now: Date) -> Int {
        let xs = id.lowercased() == "all" ? pending(now: now) : all().filter { $0.id == id.uppercased() && $0.acked == nil }
        for var i in xs { i.acked = now; save(i) }
        return xs.count
    }

    /// 這個 session 的這個指令有沒有有效的放行（回 true＝可以跑）。
    /// T1210014519：這裡只記「放過了」（tried），不標已用——同一次呼叫可能被別道守衛擋掉、根本沒跑
    ///（12-10 BX8ZN：Orbit42 放過、Claude Code 的 worktree 隔離守衛把路徑裡的 Source/ 當成 source 指令擋掉，再跑就變新單 BY6WJ）。
    /// 真的跑了由 PostToolUse 的 confirmRan 標 used；沒確認到之前，30 分鐘內同一條指令可以再跑。
    /// command：這次的完整指令（PostToolUse 用來對；nil＝呼叫端沒有指令字串，例如測試）
    public static func consume(sid: String, fingerprint fp: String, now: Date, command: String? = nil) -> Bool {
        guard var i = all().last(where: { $0.kind == .block && $0.sid == sid && $0.fingerprint == fp && $0.used == nil
            && $0.released.map { now.timeIntervalSince($0) < releaseTTL } == true }) else { return false }
        i.tried = now
        if let command { i.triedCommand = CaptainLink.fingerprint(command) }
        save(i)
        return true
    }

    // MARK: T1210014519 過時的 push 擋單自動結案

    /// 跑 git（測試換成假的）；預設 /usr/bin/git -C dir
    nonisolated(unsafe) public static var git: PushGuard.Git = { dir, args in
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = ["-C", dir] + args
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (-1, "") }
        let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return (p.terminationStatus, String(decoding: d, as: UTF8.self))
    }

    /// push 掃到密鑰／客戶資料的擋單（指紋 push-scan|資料夾|HEAD）是不是已經過時：
    /// 那個 commit 不在了、本機分支已經不含它（改寫過，例如 12-09 BCSQE 的 163e6ba 改寫成 2e954e5）、或它已經在上游（推上去了）。
    /// 看不出來（不是 git 資料夾、git 跑不起來）一律不算過時，照舊等放行
    public static func stalePush(_ i: CaptainInboxItem, git: PushGuard.Git) -> Bool {
        guard i.kind == .block, i.released == nil, let fp = i.fingerprint, fp.hasPrefix("push-scan|") else { return false }
        let parts = fp.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, !parts[1].isEmpty, !parts[2].isEmpty else { return false }
        let dir = parts[1], head = parts[2]
        guard git(dir, ["rev-parse", "--git-dir"]).code == 0 else { return false }
        if git(dir, ["cat-file", "-e", head + "^{commit}"]).code != 0 { return true }                  // commit 不在了
        if git(dir, ["merge-base", "--is-ancestor", head, "HEAD"]).code == 1 { return true }           // 本機分支已改寫、不含它
        let up = git(dir, ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"])
        let u = up.out.trimmingCharacters(in: .whitespacesAndNewlines)
        if up.code == 0, !u.isEmpty, git(dir, ["merge-base", "--is-ancestor", head, u]).code == 0 { return true }   // 已經推上去
        return false
    }

    /// 過時的 push 擋單標成已處理（acked），不再列進未處理、放行！全部。回傳結案的單
    @discardableResult
    public static func closeStalePushes(now: Date, git: PushGuard.Git? = nil) -> [CaptainInboxItem] {
        let run = git ?? Self.git
        var done: [CaptainInboxItem] = []
        for var i in all() where i.kind == .block && i.released == nil && i.acked == nil && now.timeIntervalSince(i.at) < blockWindow && stalePush(i, git: run) {
            i.acked = now; save(i); done.append(i)
        }
        return done
    }

    /// PostToolUse（指令真的執行了才會有）：這個 session 放行過、放過了這條指令的單 ⇒ 標已用（之後要再跑得重新放行）。回傳標了幾張
    @discardableResult
    public static func confirmRan(sid: String, command: String, now: Date) -> Int {
        let fp = CaptainLink.fingerprint(command)
        let xs = all().filter { $0.kind == .block && $0.sid == sid && $0.used == nil && $0.triedCommand == fp
            && $0.tried.map { now.timeIntervalSince($0) < releaseTTL && now >= $0 } == true }
        for var i in xs { i.used = now; save(i) }
        return xs.count
    }

    /// 還在等放行的同一個指令（重試時不再開新單）；超過 blockWindow 的舊單不沿用，開新單
    public static func waiting(sid: String, fingerprint fp: String, now: Date) -> CaptainInboxItem? {
        all().last { $0.sid == sid && $0.fingerprint == fp && $0.waitingRelease(now: now) }
    }

    /// 放行：寫紀錄（releases.jsonl）。id＝nil ⇒ 這個 session 最近一張等放行的
    public static func release(id: String?, target sid: String?, by: String, byName: String, source: String, now: Date) -> CaptainInboxItem? {
        let waiting = openBlocks(now: now)
        guard var i = id.map({ x in waiting.first { $0.id == x.uppercased() } }) ?? waiting.last(where: { $0.sid == sid }) else { return nil }
        if let sid, i.sid != sid { return nil }
        i.released = now; save(i)
        let r = ReleaseRecord(at: now, id: i.id, by: by, byName: byName, target: i.sid, summary: i.text, source: source)
        if var d = try? BoardJSON.encoder.encode(r) {
            d.append(0x0A)
            try? FileManager.default.createDirectory(at: releaseLog.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let h = try? FileHandle(forWritingTo: releaseLog) { _ = try? h.seekToEnd(); try? h.write(contentsOf: d); try? h.close() }
            else { try? d.write(to: releaseLog, options: .atomic) }
        }
        ReleaseWithdraw.sweep([i.id], by: byName, now: now)   // T1130205236：別張卡上同一張單的「放行！」選項當下撤掉
        return i
    }

    public static func releases() -> [ReleaseRecord] {
        guard let d = FileManager.default.contents(atPath: releaseLog.path) else { return [] }
        return d.split(separator: 0x0A).compactMap { try? BoardJSON.decoder.decode(ReleaseRecord.self, from: Data($0)) }
    }
}

/// 事先放行。11-25 起只有「放行！」開頭、點名種類的才記（ReleaseWord）；以下是以前的規則，種類判斷沿用：
/// 使用者在Orbit42按選項／打字回答某個 AI 的問題時，答案裡明說的對外動作（例如「開 PR」「LINE 通知」）
/// 之後被「擋」規則攔下就直接算放行：同一個 session、30 分鐘內、每種動作一次，照樣寫 releases.jsonl（source＝Orbit42回答）並通知秘書。
/// 點名這個動作的小句有否定字（不要／先不／別⋯）就不算；沒點名的動作照擋。rm 不在內（刪檔一律要明確放行；mv 10-31 起只通知不擋）。
public struct Preapproval: Codable, Sendable, Equatable {
    public var at: Date
    public var sid: String
    public var answer: String
    public var question: String?
    public var used: [String] = []        // 已經用掉的規則名
    public init(at: Date, sid: String, answer: String, question: String?) {
        self.at = at; self.sid = sid; self.answer = answer; self.question = question
    }
}

extension CaptainInbox {
    public static var preapprovalLog: URL {
        if let p = TestEnv.path("ORBIT_PREAPPROVAL_LOG") { return URL(fileURLWithPath: p) }
        return Captain.dir.appendingPathComponent("permits/preapprovals.json")
    }

    /// 擋規則 → 答案裡要出現的「動作」（regex，比對小寫後的小句）。
    /// 11-02：原本只看關鍵字，「做完通知我」「PR 的事明天再說」「上線前先給我看」都被當成放行 ⇒ 改成要有動作詞＋對象才算
    /// 英文字要有字界（prompt、preview、deadline、online 裡的 pr／line 不算）；動詞和對象中間只容許量詞、指示詞（開一個新的 PR、回覆那個 issue）
    static let preapprovalActions: [(rule: String, patterns: [String])] = [
        ("GitHub 公開發言", [#"(開|發|送|提|建立?|(?<![a-z])(create|open)(?![a-z]))\s*(一|個|則|支|條|新|的|那|這|\s){0,6}(?<![a-z])(pr|pull request|issue|release)(?![a-z])"#,
                          #"(?<![a-z])(pr|issue)(?![a-z])\s*(開|發|送)"#,
                          #"發布(?!的|前|之前|時|後)"#,
                          #"(?<![a-z])(pr|issue|github)(?![a-z])\s*(上|裡)?\s*(留言|回覆)"#,
                          #"(留言|回覆)\s*(一|個|則|支|條|那|這|\s){0,6}(?<![a-z])(pr|issue)(?![a-z])"#]),
        ("LINE 對外傳訊", [#"(用|傳|發|丟|貼)\s*(?<![a-z])line(?![a-z])"#,
                         #"(?<![a-z])line(?![a-z])\s*(傳|發|通知|私訊|告訴|跟|給)"#,
                         // 通知／傳給「別人」才算；通知我、發給我看、通知一下都是對 AI 說的，不是要它對外傳
                         #"(通知|告訴|私訊|傳給|發給|傳訊息給|發訊息給)\s*(?!我|你|一下)[^\s]"#,
                         #"(傳到|發到)\s*\S*群"#]),
        ("部署", [#"(部署|上線|(?<![a-z])deploy(?![a-z]))(?!的|前|之前|時|後)"#]),      // 12-09：所有「部署：」開頭的規則
        ("App 上傳", [#"(上傳|送審|上架|(?<![a-z])testflight(?![a-z]))(?!的|前|之前|時|後)"#]),
    ]
    /// 否定（regex）：「別」後面接人／的／組／家／處是名詞（別人、別的），不算否定
    static let negations = ["不要", "先不", #"別(?!人|的|組|家|處)"#, "不用", "暫緩", "取消", "不准", "禁止", "等一下", "等等", "先等"]
    /// 有這些字的小句是在延後、問句或陳述，不是叫 AI 現在去做（切小句時保留句尾標點，所以「開 PR？」也算問句）
    static let deferrals = ["再說", "再決定", "再看", "再談", "再議", "明天", "後天", "下週", "下禮拜", "下次", "改天", "晚點", "晚一點", "回頭", "之後", "以後", "給我看", "還沒", "了沒", "考慮", "想想",
                            "嗎", "？", "?", "等", "之前", "已經", "如果", "要不要", "是否"]

    /// 問句的字（11-11 BZW2R：使用者在看板問「開pr能幹嘛」被當成同意開 PR）。整則答案只要帶一個就不算同意，不分小句
    static let questionMarkers = ["？", "?", "嗎", "嘛", "幹麻", "能幹嘛", "要幹嘛", "是什麼", "為什麼", "為何", "怎麼", "怎樣", "如何", "什麼意思", "什麼",
                                  "可以嗎", "好嗎", "呢", "哪", "多少", "要不要", "是否", "對不對", "有沒有", "會不會", "能不能", "行不行", "可不可以"]
    /// 這則答案是不是在問問題（問句永遠不算同意）
    public static func isQuestion(_ answer: String) -> Bool {
        let a = answer.lowercased()
        return questionMarkers.contains { a.contains($0) }
    }

    /// 這則答案有沒有點名放行這條擋規則：整則是問句就不算；再按逗號、分號、句號、問號切成小句（標點留在小句尾），
    /// 有小句帶這個動作、而且帶動作的小句都沒有否定／延後字才算（「先開 PR，不通知」＝PR 算、LINE 不算）
    public static func authorizes(_ answer: String, rule: String) -> Bool {
        guard let ps = preapprovalActions.first(where: { rule.hasPrefix($0.rule) })?.patterns else { return false }
        if isQuestion(answer) { return false }
        var clauses: [String] = [], cur = ""
        for ch in answer.lowercased() {
            cur.append(ch)
            if "，,、；;。！!？?\n".contains(ch) { clauses.append(cur); cur = "" }
        }
        if !cur.isEmpty { clauses.append(cur) }
        let named = clauses.filter { c in ps.contains { c.range(of: $0, options: .regularExpression) != nil } }
        return !named.isEmpty && named.allSatisfy { c in
            !negations.contains { c.range(of: $0, options: .regularExpression) != nil } && !deferrals.contains { c.contains($0) } && !c.contains("不")
        }
    }

    static func loadPreapprovals() -> [Preapproval] {
        guard let d = FileManager.default.contents(atPath: preapprovalLog.path) else { return [] }
        return (try? BoardJSON.decoder.decode([Preapproval].self, from: d)) ?? []
    }
    static func savePreapprovals(_ xs: [Preapproval]) {
        try? FileManager.default.createDirectory(at: preapprovalLog.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? BoardJSON.encoder.encode(xs) { try? d.write(to: preapprovalLog, options: .atomic) }
    }

    /// Orbit42送出回答時記下（只留 24 小時內）
    static func recordAnswer(sid: String, answer: String, question: String?, now: Date) {
        let xs = loadPreapprovals().filter { now.timeIntervalSince($0.at) < 86400 }
        savePreapprovals(xs + [Preapproval(at: now, sid: sid, answer: answer, question: question)])
    }

    /// 被擋的這些規則是不是都已經被這個 session 30 分鐘內的Orbit42回答點名放行；是就記用掉、回那則答案
    public static func usePreapproval(sid: String, rules: [String], now: Date) -> Preapproval? {
        guard !rules.isEmpty else { return nil }
        var xs = loadPreapprovals()
        guard let k = xs.indices.last(where: { i in
            let p = xs[i]
            return p.sid == sid && now.timeIntervalSince(p.at) < releaseTTL && now >= p.at
                && p.used.isEmpty && rules.allSatisfy { ReleaseWord.grants(p.answer, rule: $0) }      // 一句一次；舊版記的自然語言沒有暗號，用不了
        }) else { return nil }
        xs[k].used += rules
        savePreapprovals(xs)
        return xs[k]
    }

    /// 答案其實沒送到：把剛記的那筆事先放行拿掉
    public static func dropAnswer(sid: String, answer: String, at: Date) {
        var xs = loadPreapprovals()
        guard let i = xs.lastIndex(where: { $0.sid == sid && $0.answer == answer && abs($0.at.timeIntervalSince(at)) < 0.01 && $0.used.isEmpty }) else { return }
        xs.remove(at: i); savePreapprovals(xs)          // 只拿剛記的那一筆
    }

    /// 使用者在終端機送出一句話（UserPromptSubmit）。答案卡打進去的（TypedMark）不算放行
    public static func typedPrompt(sid: String, prompt p: String, who: String, now: Date) -> Decision {
        guard !Peer.quotesPeer(p) else { return .none }        // 夾著別的 session 的訊息：不算本人打的
        let fromCard = TypedMark.take(sid: sid, prompt: p, now: now)
        return decide(sid: sid, text: p, speaker: fromCard ? .none : .keyboard, by: sid, byName: "使用者（在 \(who) 的終端機）", source: "使用者輸入", now: now)
    }

    /// 事先放行的擋單：直接記成已放行＋已用，寫稽核紀錄
    @discardableResult
    public static func releaseByAnswer(_ item: CaptainInboxItem, answer: Preapproval, now: Date) -> CaptainInboxItem {
        var i = item
        save(i)
        _ = release(id: i.id, target: i.sid, by: "Orbit42", byName: "使用者（Orbit42回答：\(answer.answer)）", source: "Orbit42回答", now: now)
        i = self.item(i.id) ?? i
        i.used = now; save(i)
        return i
    }
}
