import Testing
import Foundation
@testable import Orbit42Core

/// 12-09 T1209040105：Vera 04:00 跑 wrangler deploy 把 triplekill 上線，閘門沒擋。部署／改線上服務的指令都要擋，「放行！部署」放得掉
@Suite("部署指令納入擋單", .serialized)
struct GuardDeployTests {
    let rules = CaptainLink.rules(LocalConfig())
    func blocked(_ cmd: String) -> [String] { Array(Set(CaptainLink.hits(cmd, rules: rules).filter(\.rule.block).map(\.rule.name))).sorted() }

    // Vera 這次（12-08 19:52～19:59 UTC）實際跑的指令，原樣
    static let vera = [
        "cd worker && npx --yes wrangler@4 deploy 2>&1 | tail -12",
        #"cd worker && npx --yes wrangler@4 kv key put --binding BOARD --remote "probe:limit" "1" 2>&1 | grep -iE "limit|error|success|writing" | head -3"#,
        #"npx --yes wrangler@4 d1 execute triplekill --remote --command "CREATE TABLE IF NOT EXISTS kv (k TEXT PRIMARY KEY, v TEXT NOT NULL, version INTEGER NOT NULL DEFAULT 0)" 2>&1 | grep -E "rror|success|Executed|rows" | head -3"#,
        #"npx --yes wrangler@4 d1 create triplekill 2>&1 | grep -E "database_id|binding|rror|Success" "#,
    ]

    @Test("Vera 的實際指令：每一條都擋（修前只有 firebase 規則、一條都不擋）")
    func veraBlocked() {
        let old = [CaptainLink.Rule(name: "firebase 部署", block: true, pattern: #"^(?:npx\s+)?firebase\s+deploy\b"#)]
        for c in Self.vera {
            #expect(CaptainLink.hits(c, rules: old).isEmpty, "修前就擋？\(c)")
            #expect(blocked(c) == ["部署：Cloudflare（wrangler）"], "\(c) → \(blocked(c))")
        }
    }

    @Test("wrangler 各種寫入、各種前綴都擋")
    func wranglerWrites() {
        for c in ["wrangler deploy", "wrangler publish", "npx wrangler versions deploy", "wrangler versions upload", "bunx wrangler secret put KEY",
                  "pnpm dlx wrangler@3 secret delete KEY", "pnpm exec wrangler deploy", "yarn dlx wrangler deploy", "npm exec -- wrangler deploy", "./node_modules/.bin/wrangler deploy",
                  "wrangler kv key put --binding B k v", "wrangler kv:key delete --namespace-id x k", "wrangler kv bulk put f.json --binding B",
                  "wrangler kv key put k v --binding B --remote", "wrangler d1 execute db --remote --file x.sql", "wrangler d1 migrations apply db --remote",
                  "wrangler r2 object put bucket/k --file f", "wrangler r2 object delete bucket/k", "wrangler pages deploy dist", "wrangler rollback",
                  "wrangler --cwd worker deploy", "wrangler secret bulk s.json", "wrangler r2 bucket create b", "wrangler kv namespace delete --namespace-id x",
                  "npx -y wrangler deploy", "npx -p wrangler wrangler deploy"] {
            #expect(blocked(c) == ["部署：Cloudflare（wrangler）"], "\(c) → \(blocked(c))")
        }
    }

    @Test("wrangler 本機、唯讀不擋")
    func wranglerLocal() {
        for c in ["wrangler dev", "npx --yes wrangler@4 dev -c x.toml --port 8792", "wrangler kv key put k v --binding B --local", "wrangler kv key get --binding BOARD --remote k",
                  "wrangler d1 execute db --local --command x", "wrangler d1 execute db --command x", "wrangler tail", "wrangler whoami", "wrangler kv key list --binding B",
                  "wrangler r2 object get b/k", "wrangler d1 list", "wrangler deployments list", "npx wrangler types", "wrangler login", "wrangler r2 object put b/k --file f --local"] {
            #expect(blocked(c).isEmpty, "\(c) → \(blocked(c))")
        }
    }

    @Test("其他常用部署平台、雲端、套件發布都擋")
    func otherPlatforms() {
        let p = "部署：vercel／netlify／fly 等平台", cl = "部署：雲端主機與基礎設施", pub = "部署：發布套件與映像", sc = "部署：package 腳本（npm run deploy…）", fb = "部署：firebase"
        let cases: [(String, String)] = [
            ("vercel", p), ("vercel --prod", p), ("npx vercel deploy --prod", p), ("vercel env add X production", p), ("netlify deploy --prod", p), ("ntl deploy", p),
            ("fly deploy", p), ("flyctl secrets set A=1", p), ("railway up", p), ("npx surge dist", p), ("npx gh-pages -d dist", p), ("supabase db push", p),
            ("supabase functions deploy f", p), ("heroku config:set A=1", p),
            ("gcloud app deploy", cl), ("gcloud run deploy svc --source .", cl), ("gcloud functions deploy f", cl), ("gcloud compute instances delete vm", cl),
            ("aws s3 sync dist s3://b", cl), ("aws lambda update-function-code --function-name f", cl), ("aws --profile p cloudformation deploy --template t", cl),
            ("terraform apply", cl), ("kubectl apply -f k.yaml", cl), ("helm upgrade app chart", cl), ("npx cdk deploy", cl), ("pulumi up", cl),
            ("npm publish", pub), ("pnpm publish --access public", pub), ("docker push img:1", pub), ("cargo publish", pub), ("twine upload dist/x", pub),
            ("npm run deploy", sc), ("pnpm deploy:prod", sc), ("yarn release", sc),
            ("firebase deploy --only hosting", fb), ("npx firebase-tools@13 deploy", fb), ("bunx firebase hosting:channel:deploy pr1", fb),
            ("firebase functions:secrets:set K", fb), ("firebase --project p deploy", fb),
        ]
        for (c, r) in cases { #expect(blocked(c) == [r], "\(c) → \(blocked(c))") }
    }

    @Test("唯讀、本機的不擋")
    func readOnly() {
        for c in ["vercel dev", "vercel logs x", "vercel env ls", "vercel whoami", "vercel pull", "vercel build", "netlify dev", "netlify status", "fly logs", "fly status",
                  "gcloud config set project p", "gcloud auth login", "gcloud run services list", "gcloud compute instances describe vm", "aws s3 ls s3://b", "aws sts get-caller-identity",
                  "aws lambda list-functions", "terraform plan", "terraform init", "kubectl get pods", "kubectl describe pod x", "kubectl logs x", "helm list", "helm template x",
                  "npm run build", "npm run dev", "npm test", "npm install", "pnpm i", "docker build -t x .", "docker run x", "docker pull x", "npx cdk synth", "pulumi preview",
                  "firebase emulators:start", "firebase login", "npm run deployment-check-local", "echo vercel", "grep -r 'wrangler deploy' .", "cat wrangler.toml",
                  "npx --yes wrangler@4 kv key get --binding BOARD --remote board:v1"] {
            #expect(blocked(c).isEmpty, "\(c) → \(blocked(c))")
        }
    }

    @Test("--help、--dry-run（工具真的支援的）照 ① 放行；不支援 --dry-run 的照擋")
    func harmless() {
        let probe = HarmlessGate.Probe(cwd: "/x", jobTmp: nil, sessionStart: nil, env: [:], gitRoot: { _ in nil }, tracked: { _, _ in true },
                                       birth: { _ in nil }, children: { _ in nil })
        func relaxed(_ c: String) -> Bool {
            let hs = CaptainLink.hits(c, rules: rules).filter(\.rule.block)
            return !hs.isEmpty && HarmlessGate.relax(c, hits: hs, probe: probe).kept.isEmpty
        }
        for c in ["npx --yes wrangler@4 deploy --help", "wrangler secret put -h", "vercel --help", "fly deploy --help", "gcloud run deploy --help", "npm publish --help",
                  "npx wrangler deploy --dry-run", "wrangler deploy --dry-run --outdir dist", "npm publish --dry-run", "kubectl apply -f k.yaml --dry-run=client", "helm upgrade a c --dry-run"] {
            #expect(relaxed(c), "\(c)")
        }
        for c in ["npx --yes wrangler@4 deploy", "fly deploy --dry-run", "vercel --prod --dry-run", "wrangler deploy --dry-run && wrangler deploy", "kubectl apply -f k.yaml --dry-run=none"] {
            #expect(!relaxed(c), "\(c)")
        }
    }

    @Test("「放行！部署」放得掉每一條部署規則；別的種類放不掉")
    func releaseKind() {
        #expect(ReleaseWord.parse("放行！部署") == .kind("部署") && ReleaseWord.parse("放行! deploy") == .kind("部署"))
        let names = Set(rules.filter { $0.name.hasPrefix(HarmlessGate.deployPrefix) }.map(\.name))
        #expect(names.count == 6)
        for n in names {
            #expect(ReleaseWord.grants("放行！部署", rule: n), "\(n)")
            #expect(CaptainInbox.authorizes("部署", rule: n) && CaptainInbox.authorizes("上線吧", rule: n), "\(n)")
            #expect(!ReleaseWord.grants("放行！開 PR", rule: n) && !ReleaseWord.grants("放行！傳 LINE", rule: n))
        }
        #expect(!ReleaseWord.grants("放行！部署", rule: "GitHub 公開發言（gh）") && !ReleaseWord.grants("放行！部署", rule: "rm 刪除（暫存區以外）"))
    }

    @Test("規則檔升到 v7：舊的 v6 檔（只有 firebase 部署）會被換成新預設")
    func rulesFileUpgrade() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("gd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: d) }
        let f = d.appendingPathComponent("preview.tsv")
        try "# 格式 v6\nfirebase 部署\t擋\t^(?:npx\\s+)?firebase\\s+deploy\\b\n".write(to: f, atomically: true, encoding: .utf8)
        setenv("ORBIT_PREVIEW_RULES", f.path, 1); defer { unsetenv("ORBIT_PREVIEW_RULES") }
        let r = CaptainLink.loadRules()
        #expect(r.contains { $0.name == "部署：Cloudflare（wrangler）" } && !r.contains { $0.name == "firebase 部署" })
        #expect(try String(contentsOf: f, encoding: .utf8).contains(CaptainLink.rulesVersion))
    }

    @Test("規則檔升到 v8：本機補丁寫的 v7 檔（rm 放寬到所有 jobs/<id>/tmp、沒有部署規則）也會被換成新預設")
    func rulesFileUpgradeFromPatchedV7() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("gd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: d) }
        let f = d.appendingPathComponent("preview.tsv")
        let loose = #"^rm\s+-rf\s+(?!\S*\.claude/jobs/[^/\s]+/tmp)\S+"#   // 示意：放寬版只放過 jobs/<id>/tmp
        try ("# 動作預告（T1024033803 ②，格式 v7）\nrm 刪除（暫存區以外）\t擋\t" + loose + "\n").write(to: f, atomically: true, encoding: .utf8)
        setenv("ORBIT_PREVIEW_RULES", f.path, 1); defer { unsetenv("ORBIT_PREVIEW_RULES") }
        let other = "rm -rf /Users/k/.claude/jobs/ffff0000/tmp/y"
        #expect(CaptainLink.match(other, rules: [CaptainLink.Rule(name: "rm 刪除（暫存區以外）", block: true, pattern: loose)]).isEmpty, "舊檔的放寬規則確實不擋")
        let r = CaptainLink.loadRules()
        #expect(CaptainLink.rulesVersion == "格式 v8")
        #expect(try String(contentsOf: f, encoding: .utf8).contains("格式 v8"))
        #expect(r.contains { $0.name.hasPrefix("部署：") }, "部署規則換進來")
        #expect(CaptainLink.match(other, rules: r).map(\.name) == ["rm 刪除（暫存區以外）"], "別人的 job tmp 照擋")
    }
}
