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

extension VCUCoreTests {
    func testLabelPrecedenceAndEmptyAttributes() {
        let keys = ["AXTitle", "AXDescription", "AXValue", "AXPlaceholderValue", "AXHelp",
                    "relatedTitle", "AXIdentifier", "AXDOMIdentifier"]
        var attrs = Dictionary(uniqueKeysWithValues: keys.map { ($0, $0 as Any) })
        for key in keys {
            XCTAssertEqual(AccessibleLabel.own(attrs), key)
            attrs[key] = " \t"
        }
        XCTAssertEqual(AccessibleLabel.own(attrs), "")
        attrs["AXValue"] = 42
        attrs["AXHelp"] = "tip"
        XCTAssertEqual(AccessibleLabel.own(attrs), "tip")
        attrs["AXValue"] = String(repeating: "猫", count: 201)
        XCTAssertEqual(AccessibleLabel.own(attrs), String(repeating: "猫", count: 200))
    }

    func testStaticDescendantLimits() {
        let labels = AccessibleLabel.descendantLabels([
            ("AXGroup", "", -1), ("AXButton", "", 0), ("AXGroup", "own", 1),
            ("AXGroup", "", 2), ("AXStaticText", "first", 2), ("AXStaticText", "second", 2),
            ("AXStaticText", "third", 2), ("AXStaticText", "fourth", 2), ("AXStaticText", "deep", 3),
        ])
        XCTAssertEqual(labels[0], "first second third")
        XCTAssertEqual(labels[1], "first second third")
        XCTAssertNil(labels[2])
        XCTAssertEqual(labels[3], "deep")
        XCTAssertNil(AccessibleLabel.descendantLabels([
            ("AXGroup", "", -1), ("AXGroup", "", 0), ("AXGroup", "", 1),
            ("AXGroup", "", 2), ("AXStaticText", "deep", 3),
        ])[0])
    }

    func testKeyAuditOmitsTypedKeyAndGuardValue() {
        let row = AuditRedaction.fields(client: "local", method: "pressKey",
            params: ["app": "test", "key": "a", "ifValue": ["handle": "h", "equals": "secret"]],
            result: "ok", timingMs: 1)
        XCTAssertEqual(row["targetApp"] as? String, "test")
        XCTAssertNil(row["key"])
        XCTAssertNil(row["ifValue"])
    }

    func testKeyNameTable() {
        let letters = "abcdefghijklmnopqrstuvwxyz".compactMap { KeyName.code(String($0)) }
        XCTAssertEqual(Set(letters).count, 26)
        XCTAssertEqual(KeyName.code("a"), 0)
        XCTAssertEqual(KeyName.code("v"), 9)
        for (name, code): (String, UInt16) in [
            ("return", 36), ("enter", 36), ("escape", 53), ("tab", 48), ("space", 49),
            ("delete", 51), ("forwardDelete", 117), ("up", 126), ("down", 125),
            ("left", 123), ("right", 124), ("home", 115), ("end", 119),
            ("pageUp", 116), ("pageDown", 121),
        ] {
            XCTAssertEqual(KeyName.code(name), code)
        }
        XCTAssertNil(KeyName.code("cmd+a"))
    }
}
