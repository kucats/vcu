import Foundation
import VCUCore
import XCTest

final class SavePanelTests: XCTestCase {
    func testSniffKnownFormats() {
        XCTAssertEqual(FileFormat.sniff(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0])), "png")
        XCTAssertEqual(FileFormat.sniff(Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0x10])), "jpeg")
        XCTAssertEqual(FileFormat.sniff(Data("GIF89a..".utf8)), "gif")
        XCTAssertEqual(FileFormat.sniff(Data("RIFF\u{0}\u{0}\u{0}\u{0}WEBPVP8 ".utf8)), "webp")
        XCTAssertEqual(FileFormat.sniff(Data([0, 0, 0, 0x18] + Array("ftypheic".utf8))), "heic")
        XCTAssertEqual(FileFormat.sniff(Data([0, 0, 0, 0x1C] + Array("ftypavif".utf8))), "avif")
        XCTAssertEqual(FileFormat.sniff(Data("%PDF-1.7".utf8)), "pdf")
        XCTAssertNil(FileFormat.sniff(Data("hello".utf8)))
        XCTAssertNil(FileFormat.sniff(Data()))
    }

    func testNameMatchesFormat() {
        XCTAssertFalse(FileFormat.nameMatches("S09_a.png", format: "jpeg"))
        XCTAssertTrue(FileFormat.nameMatches("S09_a.JPG", format: "jpeg"))
        XCTAssertTrue(FileFormat.nameMatches("a.jpeg", format: "jpeg"))
        XCTAssertTrue(FileFormat.nameMatches("noext", format: "png"))
        XCTAssertTrue(FileFormat.nameMatches("a.png", format: nil))
        XCTAssertEqual(FileFormat.format(named: "JPG"), "jpeg")
        XCTAssertEqual(FileFormat.format(named: "png"), "png")
        XCTAssertNil(FileFormat.format(named: "xyz"))
    }

    // The sheet as macOS 26 shows it for a .png name on a JPEG download.
    let sheet = [
        ExtensionAlert.Button(identifier: "action-button-1", label: "Use .png"),
        ExtensionAlert.Button(identifier: "action-button-2", label: "Use .jpg"),
        ExtensionAlert.Button(identifier: "action-button-3", label: "Cancel"),
    ]

    func testKeepChoosesTheTypedExtension() throws {
        let c = try XCTUnwrap(ExtensionAlert.choose(.keep, filename: "x.png", buttons: sheet))
        XCTAssertEqual(c.button.identifier, "action-button-1")
        XCTAssertEqual(c.chosenExtension, "png")
        XCTAssertEqual(c.standardExtension, "jpg")
        XCTAssertEqual(ExtensionAlert.finalName("x.png", chosenExtension: c.chosenExtension), "x.png")
    }

    func testNativeChoosesTheStandardExtension() throws {
        let c = try XCTUnwrap(ExtensionAlert.choose(.native, filename: "x.png", buttons: sheet))
        XCTAssertEqual(c.button.identifier, "action-button-2")
        XCTAssertEqual(ExtensionAlert.finalName("x.png", chosenExtension: c.chosenExtension), "x.jpg")
        XCTAssertEqual(ExtensionAlert.finalName("a.b.png", chosenExtension: "jpg"), "a.b.jpg")
    }

    func testMatchesByLabelNotOrderAndLocalisedLabels() throws {
        let swapped = [
            ExtensionAlert.Button(identifier: "action-button-1", label: "“.jpg”を使用"),
            ExtensionAlert.Button(identifier: "action-button-2", label: "“.PNG”を使用"),
            ExtensionAlert.Button(identifier: "action-button-3", label: "キャンセル"),
        ]
        XCTAssertEqual(ExtensionAlert.choose(.keep, filename: "x.png", buttons: swapped)?.button.identifier, "action-button-2")
        XCTAssertEqual(ExtensionAlert.choose(.native, filename: "x.png", buttons: swapped)?.button.identifier, "action-button-1")
    }

    func testFallsBackToIdentifiersOnlyForKeep() {
        let bare = [
            ExtensionAlert.Button(identifier: "action-button-1", label: "A"),
            ExtensionAlert.Button(identifier: "action-button-2", label: "B"),
        ]
        XCTAssertEqual(ExtensionAlert.choose(.keep, filename: "x.png", buttons: bare)?.button.identifier, "action-button-1")
        // The final name of a native choice is unknown without the label's extension: refuse rather than guess.
        XCTAssertNil(ExtensionAlert.choose(.native, filename: "x.png", buttons: bare))
    }
}
