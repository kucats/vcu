import VCUCore
import XCTest

final class VCUCoreTests: XCTestCase {
    struct FakeAXTree: AXTreeProtocol { let candidates: [LocatorCandidate] }
    func testLineFramingHandlesChunksAndMultipleFrames() throws {
        var f = JSONLineFramer()
        XCTAssertEqual(try f.append(Data("{\"a\":".utf8)).count, 0)
        let x = try f.append(Data("1}\n{\"b\":2}\n".utf8))
        XCTAssertEqual(x.count, 2)
        XCTAssertEqual(String(data: x[0], encoding: .utf8), "{\"a\":1}")
    }
    func testFramingLimit() {
        var f = JSONLineFramer(maximum: 4)
        XCTAssertThrowsError(try f.append(Data("12345".utf8)))
    }
    func testAllowListIsExactBundleId() {
        let a = AllowList(["com.google.Chrome"])
        XCTAssertTrue(a.permits("com.google.Chrome"))
        XCTAssertFalse(a.permits("Chrome"))
    }
    func testAuditOnlyRetainsTextLength() {
        let row = AuditRedaction.fields(
            client: "uid:1", method: "typeText",
            params: ["app": "com.google.Chrome", "text": "secret-value"], result: "ok", timingMs: 1)
        XCTAssertEqual(row["textLength"] as? Int, 12)
        XCTAssertNil(row["text"])
        XCTAssertNil(row["value"])
    }
    func testRoleLabelMatchingAgainstFakeAXTree() {
        let tree = FakeAXTree(candidates: [
            LocatorCandidate(role: "AXButton", label: "New Conversation"),
            LocatorCandidate(role: "AXTextField", label: "Search"),
            LocatorCandidate(role: "AXButton", label: "New Tab"),
        ])
        XCTAssertEqual(LocatorMatching.indices(in: tree, role: "AXButton", label: "new"), [0, 2])
    }
}
