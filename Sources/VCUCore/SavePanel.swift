import Foundation

/// Sniffs a file's real format from its leading bytes and checks it against a file name's extension.
public enum FileFormat {
    /// Format names and the extensions that name them. The first extension is the canonical one.
    public static let extensions: [String: [String]] = [
        "png": ["png"], "jpeg": ["jpg", "jpeg", "jpe", "jfif"], "gif": ["gif"], "webp": ["webp"],
        "heic": ["heic", "heif"], "avif": ["avif"], "tiff": ["tif", "tiff"], "bmp": ["bmp"], "pdf": ["pdf"],
    ]

    /// How many leading bytes `sniff` looks at (the ftyp box of HEIF/AVIF lists its compatible brands there).
    public static let sniffLength = 64

    /// The format of `data` (the first `sniffLength` bytes of a file suffice), or nil when it is none of the known ones.
    public static func sniff(_ data: Data) -> String? {
        let b = [UInt8](data.prefix(16))
        func starts(_ p: [UInt8], at o: Int = 0) -> Bool { b.count >= o + p.count && Array(b[o..<o + p.count]) == p }
        if starts([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "png" }
        if starts([0xFF, 0xD8, 0xFF]) { return "jpeg" }
        if starts(Array("GIF87a".utf8)) || starts(Array("GIF89a".utf8)) { return "gif" }
        if starts(Array("RIFF".utf8)) && starts(Array("WEBP".utf8), at: 8) { return "webp" }
        if starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A]) { return "tiff" }
        if starts(Array("BM".utf8)) { return "bmp" }
        if starts(Array("%PDF".utf8)) { return "pdf" }
        if starts(Array("ftyp".utf8), at: 4), b.count >= 12 {
            let brand = String(decoding: b[8..<12], as: UTF8.self)
            if ["avif", "avis"].contains(brand) { return "avif" }
            if ["heic", "heix", "heim", "heis", "hevc", "hevx"].contains(brand) { return "heic" }
            if ["mif1", "msf1"].contains(brand) {
                // The generic HEIF brands front both HEIC and AVIF: the compatible brands (after the 4-byte minor
                // version, up to the ftyp box's end) say which one.
                let full = [UInt8](data.prefix(sniffLength))
                let boxEnd = min(full.count, Int(full[0]) << 24 | Int(full[1]) << 16 | Int(full[2]) << 8 | Int(full[3]))
                let compatible = stride(from: 16, to: boxEnd - 3, by: 4).map { String(decoding: full[$0..<$0 + 4], as: UTF8.self) }
                if compatible.contains(where: { ["avif", "avis"].contains($0) }) { return "avif" }
                return "heic"
            }
        }
        return nil
    }

    /// The lower-cased extension of `name` without the dot, or "" when it has none.
    public static func pathExtension(_ name: String) -> String { (name as NSString).pathExtension.lowercased() }

    /// Whether `name`'s extension is one of `format`'s. Unknown formats and names without an extension count as a match:
    /// there is nothing to compare.
    public static func nameMatches(_ name: String, format: String?) -> Bool {
        guard let format, let exts = extensions[format] else { return true }
        let ext = pathExtension(name)
        return ext.isEmpty || exts.contains(ext)
    }

    /// Normalises a format given by a caller ("jpg" → "jpeg"); nil when unknown.
    public static func format(named s: String) -> String? {
        let s = s.lowercased()
        if extensions[s] != nil { return s }
        return extensions.first { $0.value.contains(s) }?.key
    }
}

/// The macOS Save panel's "You have used the extension “.png” … The standard extension is “.jpg”" sheet
/// (AXSheet identifier `AlternateExtensionAlert`). Buttons: `action-button-1` "Use .png" (the typed one),
/// `action-button-2` "Use .jpg" (the standard one), `action-button-3` "Cancel".
public enum ExtensionAlert {
    public static let identifier = "AlternateExtensionAlert"

    /// What to answer: keep the extension the caller typed, or take the panel's standard (native) one.
    public enum Policy: String, CaseIterable { case keep, native }

    public struct Button: Equatable {
        public let identifier: String
        public let label: String
        public init(identifier: String, label: String) { self.identifier = identifier; self.label = label }
    }

    public struct Choice: Equatable {
        /// The button to press.
        public let button: Button
        /// The extension (lower case, no dot) the file will carry.
        public let chosenExtension: String
        /// The panel's standard extension (no dot), when the sheet names it.
        public let standardExtension: String?
    }

    /// The extension a button label names ("Use .png", "“.png”を使用" → "png"), or nil.
    public static func labelExtension(_ label: String) -> String? {
        guard let r = label.range(of: #"\.[A-Za-z0-9]{1,10}"#, options: .regularExpression) else { return nil }
        return String(label[r].dropFirst()).lowercased()
    }

    /// Picks the button for `policy` given the typed `filename` and the sheet's buttons.
    /// Matching is by the extension each label names; the identifiers seen on macOS 26
    /// (`action-button-1` typed, `action-button-2` standard) are the fallback when labels name none.
    public static func choose(_ policy: Policy, filename: String, buttons: [Button]) -> Choice? {
        let typed = FileFormat.pathExtension(filename)
        let named = buttons.compactMap { b in labelExtension(b.label).map { (b, $0) } }
        let keep = named.first { $0.1 == typed } ?? buttons.first { $0.identifier == "action-button-1" }.map { ($0, typed) }
        let native = named.first { $0.1 != typed } ?? buttons.first { $0.identifier == "action-button-2" }.map { ($0, "") }
        let standard = native.flatMap { $0.1.isEmpty ? nil : $0.1 }
        switch policy {
        case .keep:
            guard let keep, !typed.isEmpty else { return nil }
            return Choice(button: keep.0, chosenExtension: typed, standardExtension: standard)
        case .native:
            guard let native, let standard else { return nil }
            return Choice(button: native.0, chosenExtension: standard, standardExtension: standard)
        }
    }

    /// The file name the panel writes after `choice`: the typed name, or its base with the standard extension.
    public static func finalName(_ filename: String, chosenExtension: String) -> String {
        if FileFormat.pathExtension(filename) == chosenExtension { return filename }
        let base = (filename as NSString).deletingPathExtension
        return chosenExtension.isEmpty ? base : base + "." + chosenExtension
    }
}

/// A confirmation sheet inside the Save panel (Replace, extension, or one not known): which button cancels it.
public enum SheetCancel {
    public static let labels: Set<String> = ["Cancel", "キャンセル"]

    /// The cancel button among `buttons` by label, or by the extension sheet's identifier (`action-button-3`).
    /// Nil when none is recognisably Cancel: never guess by position, the last button of a Replace sheet replaces.
    public static func choose(sheetIdentifier: String?, buttons: [ExtensionAlert.Button]) -> ExtensionAlert.Button? {
        if let b = buttons.first(where: { labels.contains($0.label) }) { return b }
        if sheetIdentifier == ExtensionAlert.identifier { return buttons.first { $0.identifier == "action-button-3" } }
        return nil
    }
}
