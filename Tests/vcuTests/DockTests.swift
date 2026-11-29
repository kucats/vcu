import VCUCore
import XCTest

final class DockTests: XCTestCase {
    let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let agent = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
    var displays: [CGDirectDisplayID: CGRect] { [7: main, 42: agent] }

    func testBarWinsOverBackstopsInEitherOrder() {
        let bottom = CGRect(x: -1500, y: 812, width: 1000, height: 68)
        XCTAssertEqual(DockLocation.display(for: [main, agent, bottom], on: displays), 42)
        XCTAssertEqual(DockLocation.display(for: [bottom, main.union(agent)], on: displays), 42)
        XCTAssertNil(DockLocation.display(for: [main, agent], on: displays))
    }

    func testSideAndFullWidthBars() {
        for x in [0, 1376] {
            let side = CGRect(x: x, y: 150, width: 64, height: 600)
            XCTAssertEqual(DockLocation.display(for: [side], on: displays), 7)
        }
        let bottom = CGRect(x: 0, y: 820, width: 1440, height: 80)
        XCTAssertEqual(DockLocation.display(for: [bottom], on: displays), 7)
    }

    func testInvisibleOrAmbiguousBarIsUnknown() {
        let outside = CGRect(x: 2000, y: 0, width: 900, height: 75)
        XCTAssertNil(DockLocation.display(for: [.zero, outside], on: displays))
        let first = CGRect(x: 200, y: 840, width: 880, height: 60)
        let second = CGRect(x: -1500, y: 820, width: 880, height: 60)
        XCTAssertNil(DockLocation.display(for: [first, second], on: displays))
    }

    func testIdleAndSessionGate() {
        XCTAssertFalse(DockHomePolicy.permitsInput(idle: 119.999, unlockedConsole: true))
        XCTAssertTrue(DockHomePolicy.permitsInput(idle: 120, unlockedConsole: true))
        XCTAssertFalse(DockHomePolicy.permitsInput(idle: 3600, unlockedConsole: false))
        XCTAssertFalse(DockHomePolicy.permitsInput(idle: 0, unlockedConsole: true))
    }

    func testCooldownStartsAtAttempt() {
        XCTAssertTrue(DockHomePolicy.canAttempt(now: 10, lastAttempt: nil))
        XCTAssertFalse(DockHomePolicy.canAttempt(now: 309.999, lastAttempt: 10))
        XCTAssertTrue(DockHomePolicy.canAttempt(now: 310, lastAttempt: 10))
    }
}
