import Carbon.HIToolbox
import Foundation

/// Decodes a non-secure readValue result. Numeric switch values are not labels
/// and must not affect handle identity or string guards on actions.
public enum AccessibleValue {
    public static func text(_ value: Any?, role: String?) -> String? {
        if let text = value as? String { return text }
        guard role == "AXCheckBox", let number = value as? NSNumber else { return nil }
        if number == 0 { return "0" }
        if number == 1 { return "1" }
        return nil
    }
}

public enum AccessibleLabel {
    /// The title of AXTitleUIElement, when available, is passed as "relatedTitle".
    public static func own(_ attributes: [String: Any]) -> String {
        for key in ["AXTitle", "AXDescription", "AXValue", "AXPlaceholderValue", "AXHelp",
                    "relatedTitle", "AXIdentifier", "AXDOMIdentifier"] {
            guard let text = attributes[key] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            return key == "AXValue" ? String(text.prefix(200)) : text
        }
        return ""
    }

    /// Nodes are breadth-first. A negative parent denotes the traversal root.
    public static func descendantLabels(_ nodes: [(role: String, label: String, parent: Int)]) -> [Int: String] {
        var parts: [Int: [String]] = [:]
        for node in nodes where node.role == "AXStaticText" && !node.label.isEmpty {
            var ancestor = node.parent
            for _ in 0..<3 {
                guard nodes.indices.contains(ancestor) else { break }
                let parent = nodes[ancestor]
                if parent.label.isEmpty, usesDescendants(parent.role), parts[ancestor, default: []].count < 3 {
                    parts[ancestor, default: []].append(node.label)
                }
                ancestor = parent.parent
            }
        }
        return parts.mapValues { $0.joined(separator: " ") }
    }

    private static func usesDescendants(_ role: String) -> Bool {
        ["AXButton", "AXLink", "AXGroup", "AXRow", "AXCell", "AXList", "AXListItem",
         "AXToolbar", "AXSection", "AXRadioButton", "AXCheckBox", "AXScrollArea",
         "AXWindow", "AXWebArea", "AXTable", "AXOutline", "AXTabGroup",
         "AXSplitGroup", "AXMenu", "AXMenuItem", "AXPopUpButton"].contains(role)
    }
}

public enum KeyName {
    private static let codes: [String: Int] = [
        "return": kVK_Return, "enter": kVK_Return, "escape": kVK_Escape, "tab": kVK_Tab,
        "space": kVK_Space, "delete": kVK_Delete, "forwardDelete": kVK_ForwardDelete,
        "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
        "home": kVK_Home, "end": kVK_End, "pageUp": kVK_PageUp, "pageDown": kVK_PageDown,
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E,
        "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J,
        "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O,
        "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
        "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y,
        "z": kVK_ANSI_Z,
    ]

    public static let names = codes.keys.sorted()
    private static let foldedCodes = Dictionary(uniqueKeysWithValues: codes.map { ($0.key.lowercased(), UInt16($0.value)) })

    public static func code(_ name: String) -> UInt16? {
        foldedCodes[name.lowercased()]
    }
}
