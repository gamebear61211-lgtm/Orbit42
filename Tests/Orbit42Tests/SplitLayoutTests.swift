import XCTest
@testable import Orbit42

/// 12-18 並排版面（SplitLayout.grid）：影片那種左側欄右邊的終端機並排
final class SplitLayoutTests: XCTestCase {
    let area = CGRect(x: 256, y: 64, width: 1200, height: 800)

    func testOneToThreeSideBySide() {
        for n in 1...3 {
            let f = SplitLayout.grid(count: n, in: area, gap: 12)
            XCTAssertEqual(f.count, n)
            XCTAssertTrue(f.allSatisfy { abs($0.height - 800) <= 1 }, "\(n) 顆：一排、全高")
            XCTAssertTrue(zip(f, f.dropFirst()).allSatisfy { $0.maxX <= $1.minX }, "\(n) 顆：左到右不重疊")
        }
    }

    func testFourIsTwoByTwo() {
        let f = SplitLayout.grid(count: 4, in: area, gap: 12)
        XCTAssertEqual(Set(f.map { $0.minX }).count, 2)
        XCTAssertEqual(Set(f.map { $0.minY }).count, 2)
        XCTAssertGreaterThan(f[0].minY, f[2].minY, "第一排在上面")
    }

    func testStaysInsideAreaAndNoOverlap() {
        for n in 1...9 {
            let f = SplitLayout.grid(count: n, in: area, gap: 12)
            XCTAssertTrue(f.allSatisfy { area.insetBy(dx: -1, dy: -1).contains($0) }, "\(n) 顆都在範圍內")
            for i in f.indices { for j in f.indices where i < j { XCTAssertFalse(f[i].insetBy(dx: 1, dy: 1).intersects(f[j]), "\(n) 顆：\(i)、\(j) 重疊") } }
        }
        XCTAssertTrue(SplitLayout.grid(count: 0, in: area, gap: 12).isEmpty)
    }
}
