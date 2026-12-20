import Foundation
@testable import VCUCore
import XCTest

final class AccessibleValueTests: XCTestCase {
    func testReadValueAcceptsBinarySwitchValues() {
        XCTAssertEqual(AccessibleValue.text(NSNumber(value: 1), role: "AXCheckBox"), "1")
        XCTAssertEqual(AccessibleValue.text(NSNumber(value: false), role: "AXCheckBox"), "0")
        XCTAssertEqual(AccessibleValue.text(NSNumber(value: true), role: "AXCheckBox"), "1")
        XCTAssertEqual(AccessibleValue.text(NSNumber(value: 0), role: "AXCheckBox"), "0")
    }

    func testMissingAndMixedStatesAreNeverInterpretedAsOffOrOn() {
        for number in [NSNumber(value: 2), NSNumber(value: -1), NSNumber(value: 0.5)] {
            XCTAssertNil(AccessibleValue.text(number, role: "AXCheckBox"))
        }
        XCTAssertNil(AccessibleValue.text(nil, role: "AXCheckBox"))
        XCTAssertNil(AccessibleValue.text(NSNumber(value: 1), role: "AXSlider"))
        XCTAssertNil(AccessibleValue.text(NSNumber(value: 1), role: nil))
    }

    func testExistingTextIsPreserved() {
        XCTAssertEqual(AccessibleValue.text("選択中", role: "AXStaticText"), "選択中")
        XCTAssertEqual(AccessibleValue.text("0", role: "AXCheckBox"), "0")
        XCTAssertEqual(AccessibleValue.text("", role: "AXTextField"), "")
    }
}
