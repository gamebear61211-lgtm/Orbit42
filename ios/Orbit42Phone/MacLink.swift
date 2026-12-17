import Foundation
import Security

/// 連到哪一台 Mac：Orbit42 Orbit42 網頁版的網址（`orbit web enable` 印出來的那行，`http://100.x.y.z:埠/?t=token`）。
/// token 就是密碼 ⇒ 存鑰匙圈，不存 UserDefaults。示範模式不連線，用球體網頁內建的假資料。
struct MacLink: Equatable, Sendable {
    var host: String
    var port: Int
    var token: String

    static let demo = MacLink(host: "demo", port: 0, token: "")
    var isDemo: Bool { host == "demo" }
    var base: URL { URL(string: "http://\(host):\(port)")! }

    /// 貼上的網址（或 QR code 內容）→ MacLink。只收 Tailscale 位址（100.64.0.0/10），跟 Mac 那端的規則一樣
    static func parse(_ s: String) -> MacLink? {
        guard let c = URLComponents(string: s.trimmingCharacters(in: .whitespacesAndNewlines)), c.scheme == "http",
              let h = c.host, isTailscale(h), let p = c.port,
              let t = c.queryItems?.first(where: { $0.name == "t" })?.value, t.count >= 32 else { return nil }
        return MacLink(host: h, port: p, token: t)
    }

    static func isTailscale(_ ip: String) -> Bool {
        let o = ip.split(separator: ".").compactMap { UInt8($0) }
        return o.count == 4 && o[0] == 100 && (o[1] & 0xC0) == 64
    }

    // MARK: 鑰匙圈

    private static let service = "ai.okle42.orbit42.phone.link"

    static func load() -> MacLink? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data,
              let s = String(data: d, encoding: .utf8) else { return nil }
        return s == "demo" ? .demo : parse(s)
    }

    func save() {
        MacLink.forget()
        let s = isDemo ? "demo" : "http://\(host):\(port)/?t=\(token)"
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: MacLink.service,
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                kSecValueData as String: Data(s.utf8)]
        SecItemAdd(q as CFDictionary, nil)
    }

    static func forget() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
    }
}

/// 連線統計（衛星分頁顯示；紅條只在連續失敗時才出現）
@MainActor final class NetStats: ObservableObject {
    static let shared = NetStats()
    @Published private(set) var ok = 0
    @Published private(set) var fail = 0
    @Published private(set) var streak = 0
    @Published private(set) var lastError = ""
    func success() { ok += 1; streak = 0 }
    func failure(_ e: String) { fail += 1; streak += 1; lastError = e }
    /// 連續失敗 3 次（約 6 秒都沒成功）才算真的斷線；偶爾一次失敗就安靜重試
    var down: Bool { streak >= 3 }
}

/// 一次只送一個請求（11-23：球體、衛星清單、衛星畫面三條同時擠進內建 Tailscale 的轉接通道，常有一條失敗）
actor RequestGate {
    static let shared = RequestGate()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func enter() async { if !busy { busy = true; return }; await withCheckedContinuation { waiters.append($0) } }
    func leave() { if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() } }
}

/// Mac 上 Orbit42 的 API（讀畫面＋回答答案卡＋11-24 起衛星終端機輸入）。全部帶 X-Orbit-Token 標頭
struct OrbitAPI: Sendable {
    let link: MacLink

    enum Failure: Error, LocalizedError {
        case status(Int, String), offline(String)
        var errorDescription: String? {
            switch self {
            case .status(let c, let m): return c == 403 ? "連不上：\(m)（網址或密碼可能換過了）" : "\(m)（\(c)）"
            case .offline(let m): return "連不到 Mac：\(m)（Mac 開著嗎？上面的 Tailscale 有顯示已連上嗎？）"
            }
        }
    }

    private func request(_ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil) async throws -> Data {
        var c = URLComponents(url: link.base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query }
        var r = URLRequest(url: c.url!, timeoutInterval: 8)
        r.setValue(link.token, forHTTPHeaderField: "X-Orbit-Token")
        if let body {
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        await RequestGate.shared.enter()
        defer { Task { await RequestGate.shared.leave() } }
        let (d, resp): (Data, URLResponse)
        // App 內建 Tailscale 上線了就走它（不用開 Tailscale App）；還沒上線才用系統網路（手機有開 Tailscale App 時也通）。
        // 11-23：通道可能被 iOS 收回（背景、切 App）⇒ 連不上就重開通道再試一次
        do { (d, resp) = try await Tailnet.sessionForRequest(retry: false).data(for: r) }
        catch {
            do { (d, resp) = try await Tailnet.sessionForRequest(retry: true).data(for: r) }
            catch {
                await NetStats.shared.failure(error.localizedDescription)
                // 通道重開了還是連不上、連續 3 次 ⇒ 節點本身卡住（常見：出門換行動網路、背景太久）⇒ 整個重開
                if await NetStats.shared.down { await Tailnet.shared.heal(reason: "連續連不上 Mac") }
                throw Failure.offline(error.localizedDescription)
            }
        }
        await NetStats.shared.success()
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            let msg = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["error"] as? String ?? "出錯了"
            throw Failure.status(code, msg)
        }
        return d
    }

    /// 球體資料（跟 Mac 球體 karaUpdate 同一份）
    func sphere() async throws -> Data { try await request("api/sphere") }
    /// 衛星清單（JSON 陣列：id、name、brain、brainLabel、state…）
    func sats() async throws -> Data { try await request("api/sats") }
    /// 某顆衛星從第 from 個位元組起的終端機輸出 → (總長, 這段從哪開始, 內容)
    /// want＝手機自己的行列數（11-24：手機在看時 Mac 把那顆衛星改成手機大小，離開 5 秒就恢復）
    func screen(_ id: String, from: Int, want: (cols: Int, rows: Int)? = nil) async throws -> Screen {
        var q = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "from", value: String(from))]
        if let w = want { q += [URLQueryItem(name: "cols", value: String(w.cols)), URLQueryItem(name: "rows", value: String(w.rows))] }
        let d = try await request("api/sat", query: q)
        let o = try JSONSerialization.jsonObject(with: d) as? [String: Any] ?? [:]
        let size = (o["cols"] as? Int).flatMap { c in (o["rows"] as? Int).map { (cols: c, rows: $0) } }
        return Screen(total: o["total"] as? Int ?? 0, from: o["from"] as? Int ?? 0,
                      data: Data(base64Encoded: o["data"] as? String ?? "") ?? Data(), size: size)
    }
    struct Screen: Sendable { let total: Int, from: Int, data: Data; let size: (cols: Int, rows: Int)? }
    /// 11-24 這顆衛星在 Mac 上開著的面板（3D／網頁）和 3D 內容的一段
    func panes(_ id: String) async throws -> [[String: Any]] {
        let d = try await request("api/sat", query: [URLQueryItem(name: "id", value: "pane|\(id)|list")])
        return (try JSONSerialization.jsonObject(with: d) as? [String: Any])?["panes"] as? [[String: Any]] ?? []
    }
    func paneChunk(_ id: String, from: Int) async throws -> (ver: Int, data: Data) {
        let d = try await request("api/sat", query: [URLQueryItem(name: "id", value: "pane|\(id)|3d"), URLQueryItem(name: "from", value: String(from))])
        let o = try JSONSerialization.jsonObject(with: d) as? [String: Any] ?? [:]
        return (o["ver"] as? Int ?? -1, Data(base64Encoded: o["data"] as? String ?? "") ?? Data())
    }
    /// 11-24 這顆衛星在 Mac 上那頁 Chrome 的畫面（have＝手上那張的編號）；cols／rows 借來帶手機的大小（點）
    func webFrame(_ spec: String, have: Int, size: CGSize) async throws -> [String: Any] {
        let d = try await request("api/sat", query: [URLQueryItem(name: "id", value: spec), URLQueryItem(name: "from", value: String(have)),
                                                     URLQueryItem(name: "cols", value: String(Int(size.width))), URLQueryItem(name: "rows", value: String(Int(size.height)))])
        return try JSONSerialization.jsonObject(with: d) as? [String: Any] ?? [:]
    }
    /// 11-24 Mac 上開著的視窗
    func macWindows() async throws -> (wins: [MacWin], msg: String) {
        let o = try JSONSerialization.jsonObject(with: try await request("api/sat", query: [URLQueryItem(name: "id", value: "mac|list")])) as? [String: Any] ?? [:]
        return ((o["wins"] as? [[String: Any]] ?? []).compactMap { w in (w["id"] as? Int).map { MacWin(id: $0, app: w["app"] as? String ?? "", title: w["title"] as? String ?? "", on: w["on"] as? Bool ?? true) } },
                o["wins"] == nil ? "Mac 的 Orbit42 還不支援，要更新" : (o["msg"] as? String ?? "").isEmpty && o["control"] as? Bool == false ? "看得到，但 Mac 還沒給 Orbit42「輔助使用」權限，不能操作" : o["msg"] as? String ?? "")
    }
    func webInput(_ target: String, _ ops: [[String: Any]]) async throws {
        let d = try JSONSerialization.data(withJSONObject: ops)
        _ = try await request("api/input", body: ["id": target, "data": d.base64EncodedString()])
    }
    /// 11-24 衛星終端機輸入（鍵盤、滑鼠點擊／滾輪的跳脫序列）→ Mac 寫進那顆衛星的終端機
    func input(_ id: String, _ data: Data) async throws {
        _ = try await request("api/input", body: ["id": id, "data": data.base64EncodedString()])
    }
    /// 11-24 手機說話給 Mac 上的智能體（/api/say；Mac 的 Orbit42 沒開會回 503）
    func say(_ text: String) async throws {
        _ = try await request("api/say", body: ["text": text])
    }
    /// 11-25 名卡順序（ids 可以只有一部分；nil＝恢復預設）
    func order(_ ids: [String]?) async throws { _ = try await request("api/order", body: ids.map { ["ids": $0] } ?? ["reset": true]) }
    /// 回答答案卡（走 Mac 跟收件匣按鈕同一條路；Mac 那端會記稽核）
    /// chosen：勾選題（放行！全部的對外單）按「確認放行」時勾了第幾個；有 chosen 就不帶 option／free
    func answer(session: String, text: String, askId: String?, option: String? = nil, free: String? = nil, chosen: [Int]? = nil) async throws -> String {
        var body: [String: Any] = ["id": session, "text": text].merging(["askId": askId, "option": option, "free": free].compactMapValues { $0 }) { a, _ in a }
        if let chosen { body["chosen"] = chosen; body["option"] = nil; body["free"] = nil }
        let d = try await request("api/answer", body: body)
        return (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["message"] as? String ?? "已送出"
    }
}

/// Mac 上的一個視窗
struct MacWin: Identifiable, Equatable, Sendable { let id: Int; let app, title: String; let on: Bool }

/// 一顆衛星（Mac Satellites.swift 的 json）
struct Sat: Identifiable, Hashable, Sendable {
    let id: String, name: String, brain: String, brainLabel: String, state: String
    var sessionId: String? = nil
    var captain = false                 // 現任秘書（紅框）
    var head: String? = nil, work: String? = nil      // 職責 · 主專案／工作標題（舊版 Mac 沒有）
    var moons: [String] = []            // Mac 上這顆衛星開著的面板：3d／web
    var moonTitles: [String: String] = [:]
    var macWin: Int? = nil, macMsg: String? = nil      // T1130161110：不是衛星（Mac 終端機裡的 claude）⇒ 它在 Mac 上的視窗號／看不到的原因
    var onMac: Bool { state == "mac" }
    var json: [String: Any] { ["id": id, "name": name, "brain": brain, "brainLabel": brainLabel, "state": state] }

    static func list(_ d: Data) -> [Sat] {
        ((try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] ?? []).compactMap { o in
            guard let id = o["id"] as? String else { return nil }
            return Sat(id: id, name: o["name"] as? String ?? id, brain: o["brain"] as? String ?? "claude",
                       brainLabel: o["brainLabel"] as? String ?? "Claude", state: o["state"] as? String ?? "open",
                       sessionId: o["sessionId"] as? String, captain: o["captain"] as? Bool ?? false,
                       head: o["head"] as? String, work: o["work"] as? String,
                       moons: (o["moons"] as? [[String: Any]] ?? []).compactMap { $0["kind"] as? String },
                       moonTitles: Dictionary((o["moons"] as? [[String: Any]] ?? []).compactMap { m in (m["kind"] as? String).map { ($0, m["title"] as? String ?? "") } }, uniquingKeysWith: { a, _ in a }),
                       macWin: o["macWin"] as? Int, macMsg: o["macMsg"] as? String)
        }
    }
    static func == (a: Sat, b: Sat) -> Bool { a.id == b.id && a.name == b.name && a.state == b.state && a.sessionId == b.sessionId && a.moons == b.moons && a.moonTitles == b.moonTitles && a.captain == b.captain && a.head == b.head && a.work == b.work && a.macWin == b.macWin && a.macMsg == b.macMsg }
    func hash(into h: inout Hasher) { h.combine(id) }
    static let demo = [Sat(id: "demo1", name: "Claude 1", brain: "claude", brainLabel: "Claude", state: "busy"),
                       Sat(id: "demo2", name: "Claude 2", brain: "claude", brainLabel: "Claude", state: "open")]
}
