import AppKit
import WebKit
import Orbit42App
import Orbit42Core

/// Orbit42 主視窗：整個 Orbit42 球體（播報、空白鍵講話、量表、自檢、cool42…）＋右邊滑出的衛星終端機
@MainActor
final class OrbitWindow: NSObject, NSWindowDelegate {
    static let shared = OrbitWindow()
    var window: NSWindow!
    let host = Host()
    let login = LoginPanel()
    var sphereView: NSView?
    private(set) var askFloat: AskFloat?
    private var askTimer: Timer?
    private var loginWatch: NSKeyValueObservation?
    private var webWatch: Timer?
    /// 11-23 Keng「Orbit42 改檔自動重新載入，免重開」：每秒看球體頁（Web/sphere.html，ORBIT_WEB_DIR 優先）的修改時間，
    /// 變了且連續 2 次一樣（檔案寫完）才 reload 球體 WebView；資料下一秒由宿主重推，版面在 localStorage。衛星終端機不動。
    private func watchSphereFile() {
        let env = ProcessInfo.processInfo.environment
        let dir = env["ORBIT_WEB_DIR"].map { URL(fileURLWithPath: $0) } ?? Bundle.main.resourceURL?.appendingPathComponent("Web")
        guard let file = dir?.appendingPathComponent("sphere.html").path else { return }
        let mtime = { (try? FileManager.default.attributesOfItem(atPath: file)[.modificationDate] as? Date) ?? nil }
        var loaded = mtime(), seen = loaded
        webWatch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                let now = mtime()
                defer { seen = now }
                guard let now, now != loaded, now == seen, let web = self?.sphereView as? WKWebView else { return }
                loaded = now
                print("orbit: sphere.html changed, reloading"); fflush(stdout)
                web.reload()
            }
        }
    }
    /// 11-23 Keng「4 選項答案卡跳出來應該在終端機上方，它要幫我們加速工作流程」：衛星小視窗是原生 view、蓋在球體網頁上，
    /// 網頁的 z-index 管不到 ⇒ 每 0.3 秒問球體答案卡（＋送出後的「復原」提示）在哪，蓋到它的衛星整個淡出、點擊穿過去；答完恢復
    private func watchAskCard() {
        // 11-24 Keng「點答案卡，終端機短暫消失」：送出後 3 秒的復原條不再叫終端機讓位（改放進戰情卡）；
        // 答案卡比戰情卡長時只算看得到的那一段（原本連捲在外面的也算，會誤判碰到終端機）
        let js = """
        (() => { const r = []; for (const id of ["askCard", "askDot"]) { const e = document.getElementById(id);
          if (!e || !e.classList.contains("on")) continue; const b = e.getBoundingClientRect();
          const t = e.closest("#cardTeam"), c = t ? t.getBoundingClientRect() : { left: 0, top: 0, right: innerWidth, bottom: innerHeight };
          const x = Math.max(b.left, c.left), y = Math.max(b.top, c.top), w = Math.min(b.right, c.right) - x, h = Math.min(b.bottom, c.bottom) - y;
          if (w > 0 && h > 0) r.push([x, y, w, h]); } return JSON.stringify(r); })()
        """
        askTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let web = self.sphereView as? WKWebView, !web.isHidden else { return }
                if SphereEmbed.askFloat {          // 浮層活著：球體不畫答案卡，不用讓位（剛剛讓位的放回來）
                    for x in self.satWins.values where x.yieldingToAsk { x.yieldingToAsk = false; x.alphaValue = 1 }
                    return
                }
                web.evaluateJavaScript(js) { [weak self] r, _ in
                    MainActor.assumeIsolated {
                        guard let self, let root = self.window.contentView, let s = r as? String, let d = s.data(using: .utf8),
                              let arr = try? JSONSerialization.jsonObject(with: d) as? [[Double]] else { return }
                        let H = root.bounds.height
                        let rects = arr.filter { $0.count == 4 }.map { NSRect(x: $0[0], y: H - $0[1] - $0[3], width: $0[2], height: $0[3]).insetBy(dx: -10, dy: -10) }
                        for case let w as TermWindowView in root.subviews where !w.isHidden && w.wantShown {
                            let y = rects.contains { $0.intersects(w.frame) }
                            guard y != w.yieldingToAsk else { continue }
                            w.yieldingToAsk = y
                            NSAnimationContext.runAnimationGroup { ctx in
                                ctx.duration = 0.25; ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                                w.animator().alphaValue = y ? 0 : 1          // 11-23 Keng「答案卡太透明會看到底下的字」⇒ 整個淡出（原 12%）
                            }
                        }
                    }
                }
            }
        }
    }
    /// 11-23 Keng：每顆衛星一個終端機小視窗，可以同時開好幾個、重疊、各自拖動；點哪個哪個到最上面
    var satWins: [String: TermWindowView] = [:]
    /// 最上面那個開著的衛星小視窗（測試 hooks 用）
    var frontSat: TermWindowView? {
        satWins.values.filter { !$0.isHidden }.max { ($0.layer?.zPosition ?? 0) < ($1.layer?.zPosition ?? 0) }
    }

    func show(test: Bool) {
        let env = ProcessInfo.processInfo.environment
        let size = NSSize(width: Double(env["ORBIT_TEST_W"] ?? "") ?? 1440, height: Double(env["ORBIT_TEST_H"] ?? "") ?? 900)
        window = (test ? HiddenTestWindow.self : NSWindow.self).init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Orbit42"
        window.titlebarAppearsTransparent = true
        window.collectionBehavior = [.fullScreenPrimary, .managed]
        window.isReleasedWhenClosed = false
        window.delegate = self
        let root = AskFloatRoot(frame: NSRect(origin: .zero, size: size))
        root.wantsLayer = true
        window.contentView = root
        let sphere = SphereEmbed.makeView()
        sphere.frame = root.bounds; sphere.autoresizingMask = [.width, .height]
        root.addSubview(sphere); sphereView = sphere
        sphere.wantsLayer = true; sphere.layer?.zPosition = 0
        // 登入畫面蓋在球體上面（終端機面板再蓋在登入畫面上面：登入指令要看得到）
        login.web.frame = root.bounds; login.web.autoresizingMask = [.width, .height]
        // 11-23 修：疊放順序固定＝球體（最底）→ 登入畫面 → 終端機小視窗（最上）。之前登入畫面放到最底層，
        // 球體載入後把它整個蓋住（按「帳號⋯」只看到球淡出、登入頁出不來）
        root.addSubview(login.web, positioned: .above, relativeTo: sphere)      // 終端機小視窗在下面最後才加，自然在最上層
        login.web.wantsLayer = true; login.web.layer?.zPosition = 1               // 小視窗從 10 起跳，點到的再往上（raise）
        if let f = AskFloat() {                // 11-25 Keng：答案卡浮在最上層；建得起來、說過 ready 球體才不畫
            f.terminals = { [weak self] in self?.satWins.values.filter { !$0.isHidden && $0.wantShown }.map(\.frame) ?? [] }
            f.composing = { [weak self] in self.map { s in s.host.composing.contains { s.satWins[$0]?.isHidden == false } } ?? false }
            root.addSubview(f.view); root.float = f.view; askFloat = f
            f.watchBundle(status: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Orbit42/ask-page.json"))      // 答案卡網頁免重開
            f.suppressed = !login.web.isHidden
            loginWatch = login.web.observe(\.isHidden) { [weak f] w, _ in MainActor.assumeIsolated { f?.suppressed = !w.isHidden } }
        }
        login.runInTerminal = { [weak self] name, brain, cmd in self?.host.runCommand(name: name, brain: brain, command: cmd) }
        login.onEnter = { [weak self] list in self?.enter(list) }
        startupEntry(test: test)            // 12-02 T1202161106：進過一次就不再出進入畫面（LoginOnce）
        host.onExited = { [weak self] _ in self?.login.check() }
        // 衛星終端機＝每顆衛星一個可以拖、可以調大小的小視窗（左上紅灰白三顆燈），可以同時開好幾個
        host.theme = themeNow
        host.onOpen = { [weak self] id in self?.showSat(id) }
        host.onHide = { [weak self] id in guard let self, let w = self.satWins[id] else { return }; self.animate(w, on: false) }
        host.onRemoved = { [weak self] id in self?.closeSat(id) }
        host.onToast = { [weak self] t in self?.toast(t) }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.markSecretary() } }
        host.onBusy = { [weak self] id, busy in guard let w = self?.satWins[id], !w.isHidden else { return }; w.setBreathing(busy) }
        host.startTimers()
        SphereEmbed.typeAnswer = { [weak self] sid, text, still, done in self?.host.typeAnswer(sid, text, still: still, done: done) ?? false }
        SphereEmbed.typeClear = { [weak self] sid, still, done in self?.host.typeClear(sid, still: still, done: done) ?? false }
        host.registerRemote()                 // 11-23 iPhone App：衛星清單與畫面（Orbit42 網頁伺服器唯讀端點）
        if ProcessInfo.processInfo.environment["ORBIT_TEST_RESTORE"] == "load" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in MainActor.assumeIsolated { self?.host.restore() } }
        }
        // 點到哪個小視窗（標題列或終端機內容都算），那個就疊到最上面
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] e in self?.raiseUnder(e); return e }
        SphereEmbed.openSession = { [weak self] ref in
            guard let self else { return false }
            return self.host.open(ref)
        }
        SphereEmbed.command = { [weak self] cmd in
            if cmd == "fullscreen" { self?.window.toggleFullScreen(nil) }
            if cmd == "quit" { self?.confirmQuit() }
            if cmd == "closeSat", let self, let w = self.frontSat, let id = self.id(of: w) { self.host.onHide(id) }
            if cmd.hasPrefix("moon:") { self?.moonCommand(cmd) }
            if cmd == "hideSats" { self?.hideAllSats() }      // 11-24 點球體空白處：衛星終端機全部收下去、露出智能體
            if cmd.hasPrefix("theme:") { self?.applyTheme(String(cmd.dropFirst(6))) }
            if cmd.hasPrefix("arrangeSats") {          // "arrangeSats:x,y,w,h"＝球體量好的空位（網頁座標，左上原點）
                let v = cmd.split(separator: ":").dropFirst().first?.split(separator: ",").compactMap { Double($0) } ?? []
                if cmd.hasPrefix("arrangeSatsNow"), let self { self.pinned = nil; for w in self.satWins.values { w.userMoved = false } }     // 按了「自動排版」：全部歸位、疊放回到排列順序
                self?.arrangeSats(in: v.count == 4 ? CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) : nil)
            }
        }
        watchAskCard(); watchSphereFile()
        SpherePaint.shared.start(window: window, web: sphere as? WKWebView, test: test)      // 12-06 ②：看不到就停畫、Intel 降幀
        runTestHooks(env, test: test)      // OrbitTestHooks.swift；沒有 ORBIT_TEST_* 環境變數就什麼都不做
        if test {
            window.ignoresMouseEvents = true; window.isExcludedFromWindowsMenu = true; window.collectionBehavior = [.transient, .ignoresCycle]
            // 12-02 Keng（T1202163806）「測試視窗預設一律開在螢幕外」：不再借用空的那個螢幕（左邊電視）。
            // 要在螢幕上看才帶 ORBIT_TEST_ONSCREEN=1（照舊只借正式 Orbit42 沒在用的螢幕，沒有就還是放螢幕外）。ORBIT_TEST_FAR 留著不用也沒關係（現在本來就是預設）
            let place = HiddenTestWindow.placement(env, size: window.frame.size, screens: NSScreen.screens.map(\.frame),
                                                   free: HiddenTestWindow.wantsOnscreen(env) ? HiddenTestWindow.freeScreen()?.visibleFrame : nil)
            window.alphaValue = place.visible ? 1 : 0
            window.setFrameOrigin(place.origin)
            window.orderBack(nil)
            let onAny = NSScreen.screens.contains { $0.frame.intersects(window.frame) }
            print("test-window frame=\(window.frame) onscreen=\(onAny) alpha=\(window.alphaValue)"); fflush(stdout)
        } else {
            if let f = WindowPlace.load(.standard, screens: NSScreen.screens.map(\.frame), visible: NSScreen.screens.map(\.visibleFrame)) { window.setFrame(f, display: false) } else { window.center() }
            placeReady = true
            window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            // 11-23 Keng：Orbit42 像系統一樣佔滿整個畫面（全螢幕桌面模式，預設開；切掉會記住）
            if UserDefaults.standard.object(forKey: "orbit.desktop") as? Bool ?? true {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.window.toggleFullScreen(nil) }
            }
        }
    }

    // 全螢幕時 Dock、選單列自動藏起來（滑到邊緣才出現），整個畫面就是 Orbit42
    func window(_ w: NSWindow, willUseFullScreenPresentationOptions o: NSApplication.PresentationOptions) -> NSApplication.PresentationOptions {
        [.fullScreen, .autoHideDock, .autoHideMenuBar, .autoHideToolbar]
    }
    func windowWillEnterFullScreen(_ n: Notification) { placeReady = false; placeSave?.cancel(); applyGlass(fullScreen: true) }
    func windowDidFailToEnterFullScreen(_ w: NSWindow) { placeReady = true; applyGlass() }
    func windowDidEnterFullScreen(_ n: Notification) { UserDefaults.standard.set(true, forKey: "orbit.desktop"); layoutTerm(); applyGlass() }
    func windowDidExitFullScreen(_ n: Notification) { UserDefaults.standard.set(false, forKey: "orbit.desktop"); layoutTerm(); placeReady = true; applyGlass() }

    /// 視窗位置（WindowPlace）：停下來 1 秒才記；全螢幕（含轉場）不記；這 1 秒內螢幕組合變了＝系統搬的，不記。測試視窗永遠不記
    private var placeReady = false
    private var placeSave: DispatchWorkItem?
    private func placeChanged() {
        guard placeReady else { return }
        placeSave?.cancel()
        let before = WindowPlace.key(NSScreen.screens.map(\.frame))
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.placeReady, !self.window.isMiniaturized, !self.window.styleMask.contains(.fullScreen) else { return }
            let screens = NSScreen.screens.map(\.frame)
            guard WindowPlace.key(screens) == before else { return }
            WindowPlace.save(self.window.frame, .standard, screens: screens)
        }
        placeSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }
    func windowDidMove(_ n: Notification) { placeChanged() }

    /// 11-23 Keng：球體切深淺（◐）時，衛星終端機（xterm 色票＋裡面的 Claude Code）和小視窗標題列一起換
    /// 12-18 玻璃模式全螢幕時自己畫的桌布（applyGlass）
    let glassBackdrop = NSView()
    var glassBackdropURL: URL?
    let glassDim = CALayer()
    /// 12-18 並排版面的側欄＋輸入框（SplitLayout.swift）
    var splitChrome: SplitChrome?
    var themeNow = "dark"

    // MARK: 3D 檔案小視窗（11-24 Keng：像終端機視窗，看各種 3D 檔）。跟衛星放同一本冊子：疊放、自動排版、點空白全收都一起
    private var modelSeq = 0
    var modelCount: Int { satWins.keys.filter { $0.hasPrefix("3d-") }.count }
    @discardableResult
    func openModel(_ url: URL) -> (TermWindowView, ModelView)? {
        guard let root = window.contentView else { return nil }
        if let (id, w) = satWins.first(where: { ($0.value.content as? ModelView)?.url?.standardizedFileURL == url.standardizedFileURL }), let v = w.content as? ModelView {
            showSat(id); v.open(url); return (w, v)               // 同一個檔：叫回來、重讀（檔案可能改過）
        }
        modelSeq += 1; let id = "3d-\(modelSeq)"
        let v = ModelView(frame: .zero), w = TermWindowView(content: v)
        w.appearance = NSAppearance(named: themeNow == "light" ? .aqua : .darkAqua)
        let n = CGFloat(satWins.values.filter { !$0.isHidden }.count)
        w.frame = TermWindowView.fit(w.restoredFrame(in: root.bounds).offsetBy(dx: n * 28, dy: -n * 28), in: root.bounds)
        w.isHidden = true
        v.onTitle = { [weak w] t in w?.titleLabel.stringValue = t + " · 3D" }
        v.onOpenPanel = { [weak self, weak v] in self?.pickModel(into: v) }
        w.onClose = { [weak self, weak w] in if let w { self?.closeModel(w) } }
        w.onMinimize = { [weak self, weak w] in if let self, let w { self.animate(w, on: false) { [weak self] in self?.autoArrange() } } }
        w.onResized = { [weak self, weak w] size in
            guard let self else { return }
            for o in self.satWins.values where o !== w && !o.isHidden { o.matchSize(size) }
        }
        root.addSubview(w); satWins[id] = w
        showSat(id); v.open(url)
        return (w, v)
    }
    func closeModel(_ w: TermWindowView) {
        guard let id = satWins.first(where: { $0.value === w })?.key else { return }
        (w.content as? ModelView)?.cancel(); closeSat(id)
    }
    /// 3D／圖片開在衛星裡：指定的衛星（scripts/orbit3d 帶 sat 或 job）；沒指定＝最上面那顆開著的；一顆都沒有才另開獨立視窗
    /// 11-29：帶了 job 卻對不到衛星（背景 session 還沒掛上來）⇒ 先把它接成衛星；接不了（session 不在了）⇒ 最上面那顆。
    /// 以前這裡直接開獨立視窗，而且一個檔一個（orbit3d 一次給 4 個檔就冒 4 個）
    func openView(_ url: URL, sat: String = "", job: String = "", replace: Bool = false) {
        let id = targetSat(sat: sat, job: job)
        guard let id else { openModel(url); return }
        // 同一個檔原本開在獨立視窗 ⇒ 吃進來
        for (k, x) in satWins where k.hasPrefix("3d-") && (x.content as? ModelView)?.url?.standardizedFileURL == url.standardizedFileURL { closeModel(x) }
        let v = modelPane(id)
        // T1130215434 orbit3d --replace：同一系列的舊版（例如 _v3n 換 _v3o）先從這塊面板拿掉
        if replace { let old = ViewFiles.replaced(by: url, in: v.history); if !old.isEmpty { v.remove(old) } }
        showMoon(id, "3d"); v.open(url)
    }
    private func modelPane(_ id: String) -> ModelView {
        if let have = moons[id]?["3d"] as? ModelView { return have }
        let v = ModelView(frame: .zero)
        v.onShut = { [weak self] in self?.dropMoon(id, "3d") }
        v.onTuck = { [weak self] in self?.tuckMoon(id) }
        v.onOpenPanel = { [weak self, weak v] in self?.pickModel(into: v) }
        v.onTitle = { [weak self] _ in self?.pushMoons() }
        moons[id, default: [:]]["3d"] = v
        return v
    }
    /// 11-28 Keng「重開會把用到一半的 3D 關掉」：重開後把 3D 面板開回來。files 依原本下拉選單順序，cur 是當時顯示的那個
    func restoreModels(_ files: [URL], cur: URL?, shown: Bool, sat id: String) {
        let have = files.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !have.isEmpty else { return }
        let v = modelPane(id)
        let show = cur.flatMap { c in have.first { $0.standardizedFileURL == c.standardizedFileURL } } ?? have.last!
        // 先展開面板再載入：面板還沒尺寸就載入，鏡頭會用 0 大小取景、拉得太近（11-28 實測）。原本收著的，載入後再收回去
        showMoon(id, "3d"); v.layoutSubtreeIfNeeded()
        for u in have where u != show { v.open(u) }   // 先依序放進下拉選單，最後開當時那個
        v.open(show)
        if !shown { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in MainActor.assumeIsolated { self?.tuckMoon(id) } } }
    }
    /// 網頁開在衛星裡（同一顆衛星一個網頁面板，再開就換網址）
    func openWeb(_ url: URL?, sat: String = "", job: String = "") {
        guard let id = targetSat(sat: sat, job: job) else { toast("沒有開著的衛星可以放網頁"); return }
        let v = webPane(id)
        showMoon(id, "web")
        if let url { v.open(url) } else { v.focusAddress() }
    }

    private func webPane(_ id: String) -> WebPane {
        if let have = moons[id]?["web"] as? WebPane { return have }
        let v = WebPane(frame: .zero)
        v.onShut = { [weak self] in self?.dropMoon(id, "web") }
        v.onTuck = { [weak self] in self?.tuckMoon(id) }
        v.onTitle = { [weak self] in self?.pushMoons() }
        moons[id, default: [:]]["web"] = v
        return v
    }
    /// 手機要開的網頁：只掛小衛星，不打開 Mac 的視窗
    func openWebQuiet(_ u: URL, sat id: String) { webPane(id).web.load(u); pushMoons() }

    // MARK: 小衛星（11-24 Keng「衛星終端機的行星旁邊會多一顆小衛星」）：衛星 id → 種類（3d／web）→ 面板。
    // 面板收起來小衛星還在，點它叫回來；按面板的 ✕ 才真的關掉
    private var moons: [String: [String: NSView]] = [:]
    private var moonShown: [String: String] = [:]
    func showMoon(_ id: String, _ kind: String) {
        guard let v = moons[id]?[kind] else { return }
        if satWins[id]?.isHidden != false || satWins[id]?.wantShown != true { showSat(id) }
        guard let w = satWins[id] else { return }
        if w.pane !== v { w.setPane(v); w.layoutSubtreeIfNeeded() }
        moonShown[id] = kind; raise(w); pushMoons()
    }
    func tuckMoon(_ id: String) { satWins[id]?.setPane(nil); moonShown[id] = nil; pushMoons() }
    func dropMoon(_ id: String, _ kind: String) {
        if moonShown[id] == kind { tuckMoon(id) }
        let v = moons[id]?.removeValue(forKey: kind)
        (v as? ModelView)?.cancel(); (v as? WebPane)?.stop()
        if moons[id]?.isEmpty == true { moons[id] = nil }
        pushMoons()
    }
    private func dropMoons(_ id: String) { for k in ["3d", "web"] where moons[id]?[k] != nil { dropMoon(id, k) } }
    /// 球上點小衛星：沒開著 ⇒ 打開衛星和那塊面板；已經開著 ⇒ 收起面板
    func tapMoon(_ id: String, _ kind: String) {
        if moonShown[id] == kind, let w = satWins[id], !w.isHidden, w.wantShown { tuckMoon(id) } else { showMoon(id, kind) }
    }
    /// 指定的衛星（sat 或 job）；都沒指定＝最上面那顆開著的
    func pickSat(sat: String, job: String) -> String? {
        if !sat.isEmpty, host.has(sat) { return sat }
        if let s = host.sat(job: job) { return s }
        guard sat.isEmpty, job.isEmpty else { return nil }
        return topSat()
    }
    /// orbit3d／網頁用：指定的那顆 → 帶 job 但還沒掛上來就接上 → 都不行就最上面那顆
    func targetSat(sat: String, job: String) -> String? {
        if let id = pickSat(sat: sat, job: job) { return id }
        if !job.isEmpty, let id = host.attachLive(job: job) { return id }
        return topSat()
    }
    /// 每顆衛星的 3D／圖片面板
    var modelPanes: [(String, ModelView)] { moons.compactMap { id, m in (m["3d"] as? ModelView).map { (id, $0) } }.sorted { $0.0 < $1.0 } }
    /// 關東西用：最上面那顆（不接背景 session）
    func targetSatNoAttach() -> String? { topSat() }
    private func topSat() -> String? {
        satWins.filter { !$0.key.hasPrefix("3d-") && !$0.value.isHidden && $0.value.wantShown }
            .max { ($0.value.layer?.zPosition ?? 0) < ($1.value.layer?.zPosition ?? 0) }?.key
    }
    func moonViews(_ id: String) -> [String: NSView] { moons[id] ?? [:] }
    func moonShownKind(_ id: String) -> String? { moonShown[id] }      // Host 存恢復紀錄用：現在展開的是哪種面板
    /// 手機球體用：這顆衛星有哪些小衛星
    func moonList(_ id: String) -> [[String: Any]] { (moons[id] ?? [:]).keys.sorted().map { ["kind": $0, "title": moonTitle(moons[id]![$0]!), "on": moonShown[id] == $0] } }
    private func moonTitle(_ v: NSView) -> String { (v as? ModelView)?.url?.lastPathComponent ?? (v as? WebPane)?.titleText ?? "" }
    private var moonSids: [String: String] = [:]
    var moonJSON: String {
        var o: [String: [[String: Any]]] = [:]
        for (id, m) in moons {
            guard let sid = host.sessionId(id) ?? moonSids[id] else { continue }
            moonSids[id] = sid
            _ = m; o[sid] = moonList(id)
        }
        return (try? JSONSerialization.data(withJSONObject: o)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
    /// 球體重新載入會忘記 ⇒ 每 3 秒也推一次（沒有小衛星、上次也沒有就不推）
    private var moonPushed = "{}"
    func pushMoons(periodic: Bool = false) {
        let j = moonJSON
        if periodic, j == "{}", moonPushed == "{}" { return }
        moonPushed = j
        (sphereView as? WKWebView)?.evaluateJavaScript("window.karaMoons && window.karaMoons(\(j))", completionHandler: nil)
    }
    func startMoons() {
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.pushMoons(periodic: true) } }
    }
    func moonCommand(_ cmd: String) {            // "moon:<sessionId>:<kind>"
        let p = cmd.split(separator: ":").map(String.init)
        guard p.count == 3, let id = moons.keys.first(where: { (host.sessionId($0) ?? moonSids[$0]) == p[1] }) else { return }
        tapMoon(id, p[2])
    }
    func pane(_ id: String) -> (TermWindowView, ModelView)? { satWins[id].flatMap { w in (w.pane as? ModelView).map { (w, $0) } } }
    func recallModels() { for (id, w) in satWins where id.hasPrefix("3d-") && (w.isHidden || !w.wantShown) { showSat(id) } }

    func applyTheme(_ name: String) {
        themeNow = name == "light" ? "light" : "dark"
        let dark = name != "light"
        let ap = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.appearance = ap
        for w in satWins.values { w.appearance = ap }
        host.theme = themeNow
        host.js("window.orbitTheme", dark ? "dark" : "light")
        askFloat?.theme = themeNow
        login.web.appearance = ap
        SecCheckWindow.shared.applyTheme(ap)      // 11-28 資安體檢小視窗跟衛星一起換深淺色
        applyGlass()
    }

    /// 12-18 使用者 玻璃模式（GlassMode.swift）：主視窗不透明黑底 ⇒ 透明，透出桌布；加一層淡暗色（淺色主題用淡白）讓字看得清楚
    func applyGlass(fullScreen: Bool? = nil) {
        guard let window, let root = window.contentView else { return }
        let on = GlassMode.on
        // 12-18 全螢幕時後面沒有桌布（只有黑）⇒ 自己在最底層畫桌布（填滿、等比裁切）
        let full = fullScreen ?? window.styleMask.contains(.fullScreen)
        let draw = on && full
        if draw, glassBackdrop.superview !== root {
            glassBackdrop.wantsLayer = true; glassBackdrop.layer?.contentsGravity = .resizeAspectFill; glassBackdrop.layer?.masksToBounds = true
            glassBackdrop.frame = root.bounds; glassBackdrop.autoresizingMask = [.width, .height]
            root.addSubview(glassBackdrop, positioned: .below, relativeTo: root.subviews.first)
        }
        if draw, let u = GlassMode.wallpaperURL, u != glassBackdropURL {
            glassBackdropURL = u; glassBackdrop.layer?.contents = NSImage(contentsOf: u)
        }
        glassBackdrop.isHidden = !draw
        if draw, let l = glassBackdrop.layer {      // 桌布圖蓋住了 root 的暗色層 ⇒ 在圖上面再疊一層桌布底色，字才看得清楚
            if glassDim.superlayer !== l { glassDim.frame = l.bounds; glassDim.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]; l.addSublayer(glassDim) }
            glassDim.backgroundColor = GlassMode.palette.tint.ns(GlassMode.dimAlpha(dark: GlassMode.palette.dark)).cgColor
        }
        GlassMode.inWindowBackdrop = draw
        window.isOpaque = !on
        window.backgroundColor = on ? .clear : .windowBackgroundColor
        root.wantsLayer = true
        // 12-18 暗色層用桌布算出來的底色（星夜＝深海軍藍），不再是純黑／純白
        let pal = GlassMode.palette
        root.layer?.backgroundColor = on ? pal.tint.ns(GlassMode.dimAlpha(dark: pal.dark)).cgColor : nil
        window.invalidateShadow()
        host.js("window.orbitGlass", GlassMode.jsInfo)       // 終端機字色／強調色跟著桌布
    }

    /// 進入：收起登入畫面，球體的「＋ 新衛星」只列登入過的大腦
    func enter(_ list: [Provider]) {
        if let d = loginPrefs { LoginOnce.markEntered(d, signedIn: list.filter(\.signedIn).map(\.id)) }      // T1202161106
        hideAllSats()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in MainActor.assumeIsolated { self?.host.restore() } }   // 過場完把上次的衛星開回來
        // 過場：登入卡片往前飛出（網頁自己動）＋整個登入層淡出，同時球體從遠處拉近打開
        (sphereView as? WKWebView)?.evaluateJavaScript("window.karaIntro && window.karaIntro()")
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.75; ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            login.web.animator().alphaValue = 0
        }, completionHandler: { [weak self] in MainActor.assumeIsolated { self?.login.web.isHidden = true } })
        let ids = list.filter(\.signedIn).map(\.id)
        if let d = try? JSONSerialization.data(withJSONObject: ids), let w = sphereView as? WKWebView {
            w.evaluateJavaScript("window.orbitBrains && window.orbitBrains(\(String(decoding: d, as: UTF8.self)))")
        }
    }
    /// 球體播報一句話（DiskWatch 用：外接硬碟斷線／變慢）
    func toast(_ text: String) {
        guard let d = try? JSONSerialization.data(withJSONObject: [text]), let w = sphereView as? WKWebView else { return }
        w.evaluateJavaScript("window.karaToast && window.karaToast(...\(String(decoding: d, as: UTF8.self)))")
    }
    func showLogin() {
        hideAllSats()
        (sphereView as? WKWebView)?.evaluateJavaScript("window.karaOutro && window.karaOutro()")      // 球拉遠消失
        login.web.alphaValue = 0; login.web.isHidden = false
        login.check()
        // 11-23 Keng「登入卡片太早滑進來」：等球拉遠快消失（0.9 秒的過場走到 0.8 秒）才讓登入頁淡入、卡片進場
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, !self.login.web.isHidden else { return }
            self.login.web.evaluateJavaScript("window.loginShow && window.loginShow()")
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.5; ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.login.web.animator().alphaValue = 1
            }
        }
    }

    /// 11-23 Keng「自動排版，我也要能讓我的衛星終端機像之前那樣斜對角排開」：開著的衛星小視窗統一大小，
    /// 照疊放順序沿斜對角均勻排開（最底下的在左上、最上面的在右下），每個標題列都看得到
    /// 11-23 Keng「我要限定範圍」：只在左欄卡片右緣＋小縫 ～ 右欄戰情卡左緣－小縫、「思考中」狀態字上面這塊排（web＝球體量好的空位）
    func arrangeSats(in web: CGRect? = nil) {
        if SplitLayout.on { return tileSplit() }      // 12-18 並排版面：照格子排
        guard let root = window.contentView else { return }
        let wins = root.subviews.compactMap { $0 as? TermWindowView }.filter { !$0.isHidden && $0.wantShown && !$0.userMoved && !$0.zoomed }      // 自己拖過／放大的不動
            .sorted { ($0.secretary ? 1 : 0, $0.seq) < ($1.secretary ? 1 : 0, $1.seq) }   // 照打開先後，秘書最後（右下最上層）：跟疊放順序同一套（SatStack）
        restack()
        guard !wins.isEmpty else { return }
        let H = root.bounds.height
        let area = web.map { NSRect(x: $0.minX, y: H - $0.maxY, width: $0.width, height: $0.height) }
            ?? NSRect(x: 16, y: 40, width: root.bounds.width - 32, height: H - 40 - 52)
        let base = TermWindowView.fit(wins[0].restoredFrame(in: root.bounds), in: root.bounds)
        let n = CGFloat(wins.count)
        // 11-23 審查 #9：範圍再窄，衛星也不小於 420×260（TermWindow 自己的下限），寧可超出範圍也要看得到字
        // 11-28 Keng「位置是對的但視窗大小可以再大一點，只要我方便切換視窗就行」：多顆時依個數放大（最多 寬 80%、高 88%），
        // 但每顆都要露出完整標題列＋一點（往下錯開 ≥ 標題列＋4、往右錯開 ≥ 44），滑鼠才瞄得到下一顆
        let (wMax, hMax) = SatStack.size(count: wins.count, area: area.size, bar: TermWindowView.barHeight)
        let w = max(min(420, root.bounds.width - 32), n > 1 ? wMax : min(base.width, area.width))
        let h = max(min(260, root.bounds.height - 80), n > 1 ? hMax : min(base.height, area.height))
        let dx = n > 1 ? max(0, area.width - w) / (n - 1) : 0, dy = n > 1 ? max(0, area.height - h) / (n - 1) : 0
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.32; ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            for (i, v) in wins.enumerated() {
                let f = n > 1 ? NSRect(x: area.minX + CGFloat(i) * dx, y: area.maxY - h - CGFloat(i) * dy, width: w, height: h)
                    : NSRect(x: area.midX - w / 2, y: area.maxY - h, width: w, height: h)
                v.animator().frame = NSRect(x: f.minX.rounded(), y: f.minY.rounded(), width: w.rounded(), height: h.rounded())   // 每個一樣大（不用 integral：會往外擴差 1 像素）
            }
        }
    }

    /// ⌘Q／選單結束：背景 session 的衛星重開會接回來，直接結束；其他的會被關掉，先問
    private func confirmQuit() {
        let n = host.runningForeground
        guard n > 0 else { return NSApp.terminate(nil) }
        let a = NSAlert()
        a.messageText = "結束Orbit42？"
        a.informativeText = "有 \(n) 顆衛星不在背景執行，結束後會關掉。其他衛星下次打開會接回來。"
        a.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        a.addButton(withTitle: "結束")
        a.beginSheetModal(for: window) { if $0 == .alertSecondButtonReturn { NSApp.terminate(nil) } }
    }
    /// 11-23 Keng「增加新視窗的時候要自動幫我全部排下去」：開／關／收起衛星後，自動排版開著就重排（範圍跟開關都問球體）
    func autoArrange() {
        (sphereView as? WKWebView)?.evaluateJavaScript("window.karaSatArea ? JSON.stringify(window.karaSatArea()) : 'null'") { [weak self] r, _ in
            MainActor.assumeIsolated {
                guard let self, let str = r as? String, let d = str.data(using: .utf8),
                      let v = try? JSONSerialization.jsonObject(with: d) as? [Double], v.count == 4 else { return }
                self.arrangeSats(in: CGRect(x: v[0], y: v[1], width: v[2], height: v[3]))
            }
        }
    }

    /// 現任秘書的衛星：紅框＋光暈＋小標，標題改成它當下在做的事（換人就跟著換）
    private func markSecretary() {
        guard !satWins.isEmpty else { return }
        var swapped = false; defer { if swapped { restack(); autoArrange() } }      // 換了秘書才動
        let cap = CaptainStore.captain()?.sessionId, test = ProcessInfo.processInfo.environment["ORBIT_TEST_SECRETARY"] != nil
        for (id, w) in satWins where !id.hasPrefix("3d-") {
            let sid = host.sessionId(id), on = test || (cap != nil && sid == cap)
            // 11-25：標題列固定「職責 · 主專案｜工作標題」；不是 Claude session（Codex、還沒開）照舊。小標已經寫「秘書」，不重複
            if w.pane == nil || on || SphereEmbed.label(sid) != nil {
                let l = SphereEmbed.label(sid), t = l.map { on ? $0.line.replacingOccurrences(of: "秘書 · ", with: "") : $0.line } ?? (on ? "待命" : host.title(id))
                if w.titleLabel.stringValue != t { w.titleLabel.stringValue = t }
            }
            if w.secretary != on { w.secretary = on; swapped = true }
        }
    }

    /// 11-27 搖桿：畫面上開著的衛星，由左到右、同一欄由上到下
    var shownSatIDs: [String] {
        satWins.filter { !$0.value.isHidden && $0.value.wantShown }
            .sorted { a, b in abs(a.value.frame.minX - b.value.frame.minX) > 40 ? a.value.frame.minX < b.value.frame.minX : a.value.frame.maxY > b.value.frame.maxY }
            .map(\.key)
    }
    /// 現在操作中的衛星：正在打字的那顆，不然最上面那顆
    var currentSatID: String? { typingSat ?? frontSat.flatMap { f in satWins.first { $0.value === f }?.key } }
    /// 搖桿 □＋✕：跟按叉叉一樣（會先跳確認）
    func requestClose(_ id: String) { confirmEnd(id) }
    /// 打開（或叫回）一顆衛星的小視窗；新開的從上一個位置往右下錯開一點，像 macOS 開新視窗
    func showSat(_ id: String) {
        guard let root = window.contentView else { return }
        let w: TermWindowView
        if let x = satWins[id] { w = x }
        else {
            w = TermWindowView(content: host.view(for: id))
            w.titleLabel.stringValue = host.title(id)
            w.appearance = NSAppearance(named: themeNow == "light" ? .aqua : .darkAqua)
            let n = CGFloat(satWins.values.filter { !$0.isHidden }.count)
            w.frame = TermWindowView.fit(w.restoredFrame(in: root.bounds).offsetBy(dx: n * 28, dy: -n * 28), in: root.bounds)
            w.isHidden = true
            w.onClose = { [weak self] in self?.confirmEnd(id) }               // 11-23 Keng：綠燈＝完全關閉（先確認 → 結束程式、清內容 → 關視窗）
            w.onMinimize = { [weak self, weak w] in if let self, let w { self.animate(w, on: false) { [weak self] in self?.autoArrange() } } }
            w.onDropPaths = { [weak self] paths in self?.host.type(id, paths.joined(separator: " ") + " ") }
            // 11-23 Keng「調整每一個衛星小視窗大小時，其他的衛星也要跟著一起變」
            w.onResized = { [weak self, weak w] size in
                guard let self else { return }
                for o in self.satWins.values where o !== w && !o.isHidden { o.matchSize(size) }
            }
            w.acceptFileDrops()
            root.addSubview(w)
            satWins[id] = w
        }
        if (w.isHidden || !w.wantShown) && !tucked.isEmpty { OrbitLog.write("blank.log", "收起後打開 \(host.name(id))（下一下點空白照樣叫回剛收起的）") }
        raise(w)
        markSecretary()
        if w.isHidden || !w.wantShown { animate(w, on: true); autoArrange() } else { w.flash() }
        window.makeFirstResponder(w.content)
        host.wakeIfHeadless(id)
    }
    /// 11-23 Keng「點左上角綠燈應該是完全關閉：按下去先跟我確認，確認後清掉整個內容再關掉」
    /// 確認 → host.end：掛斷終端機程式（Orbit42 開的 AI 會結束）、丟掉捲動紀錄與網頁視圖、從球上拿掉 → onRemoved 關小視窗。
    /// 拉進來看的背景 session 也一起停掉（claude stop）
    private func confirmEnd(_ id: String) {
        guard window.attachedSheet == nil else { return }
        if host.isClaude(id) { return confirmWrapUp(id) }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "關閉「\(host.name(id))」？"
        a.informativeText = host.isAttached(id)
            ? "會停掉這個背景 session（裡面正在跑的工作會中斷），並清掉這個視窗的全部內容。對話紀錄會保留，之後可以用 claude attach 接回來。"
            : "會結束這顆衛星裡正在跑的程式，並清掉這個視窗的全部內容，無法還原。"
        let ok = a.addButton(withTitle: "關閉"); ok.hasDestructiveAction = true
        a.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        confirmAlert = a
        a.beginSheetModal(for: window) { [weak self] r in
            MainActor.assumeIsolated {
                self?.confirmAlert = nil
                if r == .alertFirstButtonReturn { self?.host.end(id) }
            }
        }
    }
    /// 11-24 Keng「叉叉＝收工關閉：先確認要不要 commit 跟 push，不用就進入 clear，然後真正關閉這個 session；中間灰鈕才是收起」
    /// Claude 衛星按叉叉：①先 commit＋push 再關（它自己收工，做完自動 /clear、停掉、從清單拿掉） ②取消 ③不用，直接 /clear 並關閉
    private func confirmWrapUp(_ id: String) {
        let a = NSAlert()
        a.alertStyle = .warning
        if host.wrapping.contains(id) {
            a.messageText = "「\(host.name(id))」正在收工"
            a.informativeText = "它還在 commit／push。要等它做完（做完會自動 /clear 並關閉），還是現在就直接關？"
            a.addButton(withTitle: "繼續等")
            let now = a.addButton(withTitle: "現在直接關閉"); now.hasDestructiveAction = true
            confirmAlert = a
            a.beginSheetModal(for: window) { [weak self] r in
                MainActor.assumeIsolated { self?.confirmAlert = nil; if r == .alertSecondButtonReturn { self?.host.end(id) } }
            }
            return
        }
        a.messageText = "收工並關閉「\(host.name(id))」？"
        a.informativeText = (host.isAttached(id) ? "關閉＝真的結束這個背景 session，並從戰情列表拿掉（對話紀錄保留，claude --resume 找得到）。" : "關閉＝結束這個 Claude，並清掉這個視窗的內容。")
            + "\n\n要先讓它 commit＋push 嗎？做完會自動 /clear 再關閉。只想收起來不關，請按中間的灰色鈕。"
        a.addButton(withTitle: "先 commit＋push 再關閉")
        a.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        let direct = a.addButton(withTitle: "不用，直接 clear 並關閉"); direct.hasDestructiveAction = true
        confirmAlert = a
        a.beginSheetModal(for: window) { [weak self] r in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.confirmAlert = nil
                guard r == .alertFirstButtonReturn || r == .alertThirdButtonReturn else { return }
                self.host.wrapUp(id, commit: r == .alertFirstButtonReturn) { [weak self] msg in self?.wrapUpProblem(id, msg) }
            }
        }
    }
    private func wrapUpProblem(_ id: String, _ msg: String) {
        let a = NSAlert()
        a.messageText = "「\(host.name(id))」還沒關"
        a.informativeText = msg
        a.addButton(withTitle: "好，視窗留著")
        let now = a.addButton(withTitle: "還是直接 clear 並關閉"); now.hasDestructiveAction = true
        confirmAlert = a
        let show = { [weak self] in
            guard let self else { return }
            a.beginSheetModal(for: self.window) { [weak self] r in
                MainActor.assumeIsolated { self?.confirmAlert = nil; if r == .alertSecondButtonReturn { self?.host.wrapUp(id, commit: false) { _ in } } }
            }
        }
        if window.attachedSheet == nil { show() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { show() } } }
    }
    var confirmAlert: NSAlert?          // 測試 hook 用（按確認視窗的按鈕）
    private func closeSat(_ id: String) {
        guard let w = satWins.removeValue(forKey: id) else { return }
        lift.drop(id); if pinned == id { pinned = nil }; restack()
        dropMoons(id); moonSids[id] = nil
        animate(w, on: false) { [weak self] in w.removeFromSuperview(); self?.autoArrange() }
    }
    /// 11-24 Keng「點擊全收是第一下，點第二下應該要全部跳回來」：點球體空白處＝切換。
    /// 有開著的 ⇒ 記住是哪幾顆、全部收下去；都收著而且有記住的 ⇒ 那幾顆全部叫回來。中間自己打開任何一顆，就從「收」重新算
    /// 11-30 Keng（T1130004147）「點空白可以全部收起來，但是再點空白沒辦法全部叫出來」→ Keng 選「更簡單的規則：
    /// 有收起的就一律全叫回來，不管誰打開過」：點空白＝有記著剛收起的 ⇒ 那幾顆全部原樣叫回來（中間不管誰開了哪顆，開著的照留）；
    /// 沒記著的 ⇒ 開著的全部收起、記下來。重開 App 後清單是空的，不會叫出舊的。每一下寫 blank.log
    private var tucked: [String] = []
    private var tuckedFrames: [String: NSRect] = [:]          // 收起當下的位置大小：叫回來原樣放回（不被重新排版移動）
    /// 程式自己（不是使用者）要打開衛星時包在這裡面（現在規則不分，留著給紀錄用）
    func autoOpen(_ f: () -> Void) { f() }
    func hideAllSats() {
        let back = tucked.filter { satWins[$0] != nil }
        if !back.isEmpty {
            let open = satWins.filter { !$0.value.isHidden && $0.value.wantShown }.count
            tucked = []
            OrbitLog.write("blank.log", "點空白：叫回 \(back.count) 顆" + (open > 0 ? "（中間開著的 \(open) 顆照留）" : ""))
            for id in back { showSat(id) }
            for id in back { if let w = satWins[id], let f = tuckedFrames[id] { w.frame = f } }
            tuckedFrames = [:]
            return
        }
        let open = satWins.filter { !$0.value.isHidden && $0.value.wantShown }.map(\.key)
        tucked = open; tuckedFrames = Dictionary(uniqueKeysWithValues: open.compactMap { id in satWins[id].map { (id, $0.frame) } })
        OrbitLog.write("blank.log", "點空白：收起 \(open.count) 顆")
        for id in open { if let w = satWins[id] { animate(w, on: false) } }
    }

    // MARK: 疊放與滑過即聚焦（11-25 Keng 滑過浮起 → 11-28 改口）：滑進哪顆就立刻浮到最上、輸入點也換過去，不等、不用點
    var pinned: String?                 // 最後滑進／點過／在裡面打字的那顆：畫在最上面、輸入點在它身上
    var lift = HoverLift()
    var mouse: NSPoint?                 // 主視窗座標；nil＝不在視窗裡
    var lastScroll = 0.0, menuOpen = 0, liftTimer: Timer?
    var mouseSpeed = MouseSpeed()        // 11-28：快速掃過別顆不換
    private var liftTrack: LiftTracker?
    private var stackWins: [SatStack.Win] { satWins.map { SatStack.Win(id: $0.key, seq: $0.value.seq, secretary: $0.value.secretary) } }
    private func id(of w: NSView) -> String? { satWins.first { $0.value === w }?.key }
    var typingSat: String? {
        guard let v = window.firstResponder as? NSView else { return nil }
        return satWins.first { v.isDescendant(of: $0.value.content) }?.key
    }
    /// 鍵盤焦點現在在哪：哪顆衛星裡（含它的網頁、3D 面板）／答案卡／沒落在任何 view 上（視窗本身）／其他
    var focusNow: HoverLift.Focus {
        guard let v = window.firstResponder as? NSView else { return .nowhere }
        if let s = satWins.first(where: { v.isDescendant(of: $0.value) })?.key { return .sat(s) }
        if let a = askFloat?.view, v.isDescendant(of: a) { return .ask }
        return .elsewhere
    }
    func raise(_ w: NSView) {
        pinned = id(of: w); lift.settle(pinned, hover: hoverSat()); restack()
    }
    private var stackOrder: [String] { SatStack.order(stackWins, pinned: pinned, lifted: nil) }
    func hoverSat() -> String? {
        guard let p = mouse else { return nil }
        if askFloat?.covers(p) == true { return nil }       // 在答案卡上：不算碰到底下的終端機
        let shown = satWins.filter { !$0.value.isHidden && $0.value.wantShown }
        return SatStack.hit(p, order: stackOrder, frames: shown.mapValues(\.visibleFrame))      // T1201224543：浮起那顆多長出來的外框也算它的
    }
    var liftPaused: Bool {
        NSEvent.pressedMouseButtons != 0 || CACurrentMediaTime() - lastScroll < 0.3 || menuOpen > 0 || window.attachedSheet != nil || NSApp.modalWindow != nil
            || host.composing.contains { satWins[$0]?.isHidden == false } || askFloat?.dragging == true
    }
    /// 每次滑鼠移動跑一次：滑進別顆而且滑鼠慢下來／停下來 ⇒ 浮到最上＋拿輸入點；快速路過不換
    func liftStep() {
        let hover = hoverSat(), paused = liftPaused, fast = mouseSpeed.isFast(CACurrentMediaTime())
        let inside = mouse != nil && (window.isKeyWindow || liftTest)
        if let id = lift.step(hover: hover, inside: inside, paused: paused, fast: fast), let w = satWins[id] {
            pinned = id; restack()
            if typingSat != id { window.makeFirstResponder(w.content) }      // 已經在它裡面（例如它的網頁位址列）就不搶
        } else if let id = lift.reclaim(hover: hover, inside: inside, paused: paused, fast: fast, focus: focusNow), let w = satWins[id] {
            window.makeFirstResponder(w.content)                              // 焦點被拿走後滑回浮著的這顆：還給它（不然 ⌘C／⌘V、打字都送不到終端機）
        }
        liftTimer?.invalidate(); liftTimer = nil
        // 拖曳／組字／捲動中滑到別顆：結束後要補換 ⇒ 0.1 秒再看；沒事就完全不跑
        // 快速路過被擋下：滑鼠停住就不會再有移動事件 ⇒ 0.035 秒後自己再看一次
        if mouse != nil, hover != nil, hover != lift.lifted, paused || fast {
            liftTimer = Timer.scheduledTimer(withTimeInterval: paused ? 0.1 : MouseSpeed.still + 0.005, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.liftStep() } }
        }
    }
    var liftTest = false
    /// 照順序設 zPosition、重排 subview（不把視圖拿下來重放，終端機不會失焦）；變暗與打字標記一起更新
    func restack() {
        guard let root = window.contentView else { return }
        let order = stackOrder, typing: String? = nil, dim = Set<String>()      // 11-28：滑過就換輸入點，最上面那顆就是打字那顆 ⇒ 不用變暗、不用另外標打字
        let shown = Set(satWins.filter { !$0.value.isHidden && $0.value.wantShown && !$0.value.zoomed }.map(\.key))
        let up = SatStack.raised(pinned: pinned, shown: shown)          // 選到的那顆浮起＋放大 3%；其他照排列順序疊
        let move = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var changed = false
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (i, id) in order.enumerated() {
            guard let w = satWins[id] else { continue }
            w.wantsLayer = true; let z = CGFloat(10 + i)
            if w.layer?.zPosition != z { w.layer?.zPosition = z; changed = true }
            w.setLift(dim: dim.contains(id), typing: typing == id && lift.lifted != id, animate: move)
        }
        CATransaction.commit()
        // 11-28 Keng「過渡動畫看起來像瞬間完成」：浮起放大要在上面那段「關掉動畫」之外做，不然直接跳到終點
        for id in order { satWins[id]?.setRaised(id == up, animate: move) }
        guard changed else { return }
        root.sortSubviews({ a, b, _ in
            let za = a.layer?.zPosition ?? 0, zb = b.layer?.zPosition ?? 0
            return za < zb ? .orderedAscending : za > zb ? .orderedDescending : .orderedSame
        }, context: nil)
    }
    func startLift() {
        guard let root = window.contentView else { return }
        let t = LiftTracker(); liftTrack = t
        t.moved = { [weak self] e in
            guard let self, let root = self.window.contentView else { return }
            self.mouse = e.map { root.convert($0.locationInWindow, from: nil) }
            if let m = self.mouse { self.mouseSpeed.add(CACurrentMediaTime(), m) }
            self.liftStep()
        }
        root.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .enabledDuringMouseDrag], owner: t))
        NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown]) { [weak self] e in
            MainActor.assumeIsolated {
                guard let self, e.window === self.window else { return }
                if e.type == .scrollWheel { self.lastScroll = CACurrentMediaTime(); self.liftStep() }
                else if e.modifierFlags.contains(.command) { self.routeEditKey(e) }
                else if !e.modifierFlags.contains(.command), let s = self.typingSat, self.pinned != s || self.lift.lifted != s {      // 在裡面打字：那顆留在上面
                    self.pinned = s; self.lift.settle(s, hover: self.hoverSat()); self.restack()
                }
            }
            return e
        }
        let nc = NotificationCenter.default
        for (n, d) in [(NSMenu.didBeginTrackingNotification, 1), (NSMenu.didEndTrackingNotification, -1)] {
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { if let self { self.menuOpen = max(0, self.menuOpen + d) } } }
        }
        for n in [NSWindow.didResignKeyNotification, NSWindow.didMiniaturizeNotification] {
            nc.addObserver(forName: n, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.mouse = nil; self?.liftStep() } }
        }
    }
    /// ⌘C／⌘X／⌘V／⌘A 按下去那一刻（主選單分派之前）：目前的焦點接不住這個動作 ⇒ 把焦點交給滑鼠底下／浮著的那顆衛星（EditKeys.swift）
    func routeEditKey(_ e: NSEvent) {
        let f = e.modifierFlags
        guard let name = EditKeys.action(keyCode: e.keyCode, command: f.contains(.command), others: !f.intersection([.control, .option, .shift]).isEmpty) else { return }
        let sel = NSSelectorFromString(name)
        let (can, who) = canPerform(sel)
        let shown = Set(satWins.filter { !$0.value.isHidden && $0.value.wantShown && !$0.value.yieldingToAsk }.map(\.key))
        let to = EditKeys.route(focus: focusNow, canPerform: can, hover: hoverSat(), lifted: lift.lifted ?? pinned, shown: shown)
        if let to, let w = satWins[to] { window.makeFirstResponder(w.content) }
        EditKeys.log("⌘\(e.charactersIgnoringModifiers ?? "?") \(name) key=\(window.isKeyWindow) fr=\(window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil") 原本接手=\(who) 給按=\(can) 轉給=\(to ?? "-") 滑鼠下=\(hoverSat() ?? "-") 浮著=\(lift.lifted ?? "-")")
    }
    /// 從目前焦點沿 responder chain 找第一個接得住 sel 的，問它給不給按（跟主選單決定反灰的方式一樣）
    func canPerform(_ sel: Selector) -> (Bool, String) {
        var r: NSResponder? = window.firstResponder
        while let x = r, !x.responds(to: sel) { r = x.nextResponder }
        guard let t = r else { return (false, "無") }
        let item = NSMenuItem(title: "", action: sel, keyEquivalent: "")
        let ok = (t as? NSUserInterfaceValidations)?.validateUserInterfaceItem(item) ?? true
        return (ok, String(describing: type(of: t)))
    }
    func raiseUnder(_ e: NSEvent) {
        guard e.window === window, let root = window.contentView else { return }
        let p = root.convert(e.locationInWindow, from: nil)
        if askFloat?.covers(p) == true { return }        // 點在答案卡上：不把底下的衛星提上來
        guard let w = root.subviews.last(where: { ($0 as? TermWindowView).map { !$0.yieldingToAsk && $0.visibleFrame.contains(p) } == true && !$0.isHidden }) else { return }
        raise(w)
    }

    private func layoutTerm() {
        guard let root = window.contentView else { return }
        // Orbit42 視窗變小：開著的小視窗縮進來、留在視窗裡
        for w in satWins.values where !w.isHidden { w.frame = TermWindowView.fit(w.frame, in: root.bounds) }
        if SplitLayout.on { tileSplit() }      // 12-18 並排版面：視窗大小變了重新排格子
        askFloat?.layout()
    }
    /// 小視窗打開時從下方放大淡入（像 macOS 開視窗），收起時縮小淡出
    private func animate(_ w: TermWindowView, on: Bool, then: (() -> Void)? = nil) {
        w.wantShown = on; w.yieldingToAsk = false
        guard let layer0 = w.layer, let root = window.contentView else { w.isHidden = !on; then?(); return }
        nonisolated(unsafe) let layer = layer0      // 動畫完成的 closure 一樣在主執行緒
        if on {
            w.frame = TermWindowView.fit(w.frame, in: root.bounds)
            w.isHidden = false; w.alphaValue = 0
            layer.setAffineTransform(CGAffineTransform(scaleX: 0.94, y: 0.94))
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.26; ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
                w.animator().alphaValue = 1
                layer.setAffineTransform(.identity)
            }
            w.flash()                                 // 邊框亮一下紅光
            then?()
        } else {
            guard !w.isHidden else { then?(); return }
            w.setBreathing(false)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.2; ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                w.animator().alphaValue = 0
                layer.setAffineTransform(CGAffineTransform(scaleX: 0.94, y: 0.94))
            }, completionHandler: { MainActor.assumeIsolated {
                guard !w.wantShown else { return }          // 收到一半又被打開：不要藏
                w.isHidden = true; w.alphaValue = 1; w.setRaised(false, animate: false); layer.setAffineTransform(.identity)
                then?()
            } })
        }
    }
    func windowDidResize(_ n: Notification) { layoutTerm(); placeChanged() }
    func windowWillClose(_ n: Notification) { host.shutdown(); NSApp.terminate(nil) }
}
