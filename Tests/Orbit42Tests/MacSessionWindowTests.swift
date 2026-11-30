import Testing
@testable import Orbit42

/// T1130161110：手機衛星頁列出 Mac 終端機裡的組員，用終端機標題找它的 Mac 視窗
@MainActor @Suite struct MacSessionWindowTests {
    let wins: [(id: Int, title: String)] = [(1, "◐ 維運 · eva-airport｜裝背景同步"), (2, "✳ Alex-手機球體頁"), (3, "Safari — Alex 的部落格"), (4, "✳ 修改 · Orbit42")]
    @Test func picksByWorkTitleThenName() {
        #expect(MacWindows.pick(wins, keys: ["維運 · eva-airport｜裝背景同步", "Fiona-", "Fiona"]) == 1)
        #expect(MacWindows.pick(wins, keys: ["沒這個標題", "Alex-", "Alex"]) == 2)          // 工作標題對不到 ⇒ 用「名字-」
    }
    @Test func onlyMatchesTitleStart() {
        #expect(MacWindows.pick(wins, keys: ["Bella-", "Bella"]) == nil)
        #expect(MacWindows.pick([(3, "Safari — Alex 的部落格")], keys: ["Alex-", "Alex"]) == nil)     // 名字在中間的別的 App 視窗不算
        #expect(MacWindows.pick(wins, keys: ["A"]) == nil)                                            // 太短的鍵不用
    }
}
