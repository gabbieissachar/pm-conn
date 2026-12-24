// The system-wide key that brings Conn to the front on the newest open ask (README "A key that works from any app"). Everything here is pure, so the rules are tested without a window or
// the system: the key as a value (with the words it is shown in and the string it is saved as), whether it may be used, and which ask it opens.
//
// The rules for a key, in order:
//   1. It is a key with modifiers, not a modifier alone (the recorder cannot build one; the rule is here so no caller has to know that).
//   2. It carries Command, as every app chord does (KeyRule). Nothing else is required: the person may pick Control Option Command J, or Command Shift F.
//   3. macOS does not already use it (the list comes from the system's own table of symbolic hot keys, with a short fixed list under it).
//   4. Conn does not already use it: a menu item's key, or the dictation chord. A system-wide key takes the combination from every app, Conn's own menus included, so it must never shadow them.
// Whether another app has registered the same combination is a thing only the registration can say (`GlobalHotKey` in the app).
import Foundation

/// A key and its modifiers by the key's own code, which is how the system lists its keys. Layout does not change it.
public struct KeyCombo: Equatable, Sendable {
    public var keyCode: Int
    public var modifiers: KeyModifiers
    public init(_ keyCode: Int, _ modifiers: KeyModifiers) { self.keyCode = keyCode; self.modifiers = modifiers }
}

public enum KeyNames {
    /// Keys that type no character, by key code: the name the chord rule uses (`KeyChord`) and the word they are shown as.
    private static let special: [Int: (name: String, shown: String)] = [
        36: ("return", "Return"), 48: ("tab", "Tab"), 49: ("space", "Space"), 51: ("delete", "Delete"), 53: ("escape", "Escape"), 76: ("enter", "Enter"),
        71: ("clear", "Clear"), 114: ("help", "Help"), 115: ("home", "Home"), 116: ("pageup", "Page Up"), 117: ("forwarddelete", "Forward Delete"), 119: ("end", "End"), 121: ("pagedown", "Page Down"),
        123: ("left", "Left Arrow"), 124: ("right", "Right Arrow"), 125: ("down", "Down Arrow"), 126: ("up", "Up Arrow"),
        122: ("f1", "F1"), 120: ("f2", "F2"), 99: ("f3", "F3"), 118: ("f4", "F4"), 96: ("f5", "F5"), 97: ("f6", "F6"), 98: ("f7", "F7"), 100: ("f8", "F8"),
        101: ("f9", "F9"), 109: ("f10", "F10"), 103: ("f11", "F11"), 111: ("f12", "F12"), 105: ("f13", "F13"), 107: ("f14", "F14"), 113: ("f15", "F15"),
        106: ("f16", "F16"), 64: ("f17", "F17"), 79: ("f18", "F18"), 80: ("f19", "F19"), 90: ("f20", "F20"),
    ]

    /// The modifier keys themselves: Command, Shift, Caps Lock, Option, Control and Fn. A press of one of these is never a key.
    public static func isModifierKey(_ keyCode: Int) -> Bool { [54, 55, 56, 57, 58, 59, 60, 61, 62, 63].contains(keyCode) }

    /// The name of a key for the chord rule: a word for a key that types nothing, else what it types without modifiers, lower-cased. Empty when it has neither.
    public static func name(keyCode: Int, typed: String) -> String {
        if let s = special[keyCode] { return s.name }
        return typed.lowercased()
    }

    /// The name a menu item's key equivalent stands for: `" "` is the space key, and the private-use characters AppKit gives the arrows and function keys are their words.
    public static func name(forMenuKey key: String) -> String {
        switch key {
        case " ": return "space"
        case "\r", "\u{3}": return "return"
        case "\t": return "tab"
        case "\u{1b}": return "escape"
        case "\u{7f}", "\u{8}": return "delete"
        case "\u{F728}": return "forwarddelete"
        case "\u{F700}": return "up"
        case "\u{F701}": return "down"
        case "\u{F702}": return "left"
        case "\u{F703}": return "right"
        case "\u{F729}": return "home"
        case "\u{F72B}": return "end"
        case "\u{F72C}": return "pageup"
        case "\u{F72D}": return "pagedown"
        default:
            if let u = key.unicodeScalars.first, key.unicodeScalars.count == 1, (0xF704...0xF718).contains(u.value) { return "f\(Int(u.value) - 0xF704 + 1)" }
            return key.lowercased()
        }
    }

    /// How a key is written in a sentence: a word for the keys that type nothing, the capital for the others.
    public static func shown(keyCode: Int, name: String) -> String {
        if let s = special[keyCode] { return s.shown }
        return name.uppercased()
    }
}

public struct NewestAskKey: Equatable, Sendable {
    public var keyCode: Int
    /// The key's name for the chord rule (`KeyNames.name`): "j", "space", "f5".
    public var name: String
    public var modifiers: KeyModifiers

    public init(keyCode: Int, name: String, modifiers: KeyModifiers) { self.keyCode = keyCode; self.name = name; self.modifiers = modifiers }

    public var combo: KeyCombo { KeyCombo(keyCode, modifiers) }
    public var chord: KeyChord { KeyChord(name, modifiers) }

    /// The key as a sentence says it, the modifiers in the system's own order: "Control Option Shift Command J".
    public var display: String {
        var words: [String] = []
        if modifiers.contains(.control) { words.append("Control") }
        if modifiers.contains(.option) { words.append("Option") }
        if modifiers.contains(.shift) { words.append("Shift") }
        if modifiers.contains(.command) { words.append("Command") }
        words.append(KeyNames.shown(keyCode: keyCode, name: name))
        return words.joined(separator: " ")
    }

    // MARK: saved as a string (one value in Conn's settings)

    /// `<key code>|<name>|<modifier bits>`, for the setting. The name is kept so the key is read back without asking the keyboard layout.
    public var defaultsString: String { "\(keyCode)|\(name)|\(modifiers.rawValue)" }

    /// The key a saved string stands for. nil for anything that is not one: a wrong number of parts, a number that is not a number, a code outside the keyboard's, no modifiers at all.
    public init?(defaultsString s: String) {
        let parts = s.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let code = Int(parts[0]), (0...127).contains(code), let bits = Int(parts[2]), (1...15).contains(bits), parts[1].count <= 16 else { return nil }
        self.init(keyCode: code, name: parts[1], modifiers: KeyModifiers(rawValue: bits))
    }

    // MARK: the rules

    public enum Verdict: Equatable, Sendable {
        case ok
        /// The key is a modifier alone.
        case modifierOnly
        /// It does not carry Command.
        case needsCommand
        /// macOS uses it.
        case system
        /// Conn uses it (a menu item, or dictation's chord).
        case conn

        public var isOK: Bool { self == .ok }

        /// What the recorder says when the key is refused, in the words a person uses.
        public var refusal: String? {
            switch self {
            case .ok: return nil
            case .modifierOnly: return "That is only a modifier key. Press a key with Command held."
            case .needsCommand: return "Hold Command with the key, so it does not take a plain key from every app."
            case .system: return "macOS already uses that key. Try another."
            case .conn: return "Conn already uses that key. Try another."
            }
        }
    }

    /// Keys that belong to the recorder's dialog when nothing is held with them: Escape (Cancel), Return and the keypad's Enter (the default button), Space (the focused button) and Tab (the next control).
    /// None of them can be the system-wide key (a key needs Command), so the recorder lets them through and the dialog can be finished from the keyboard.
    public static func belongsToDialog(keyCode: Int, modifiers: KeyModifiers) -> Bool {
        modifiers.isEmpty && [53, 36, 76, 49, 48].contains(keyCode)
    }

    /// Whether this key may be the system-wide key. `system` is the keys macOS holds; `conn` the chords Conn's own menus and dictation use.
    public func validate(system: [KeyCombo], conn: [KeyChord]) -> Verdict {
        if KeyNames.isModifierKey(keyCode) { return .modifierOnly }
        if !KeyRule.isAppChord(modifiers) { return .needsCommand }
        if system.contains(combo) { return .system }
        if conn.contains(chord) { return .conn }
        return .ok
    }
}

/// Which ask the key opens.
public enum NewestAsk {
    /// The newest unread ask of a live pane (`visible` is what the sidebar counts: unread, and not folded behind "show older"). Equal times: the pane that sorts first, so the answer never changes between two looks.
    public static func pick(_ visible: [AgentRef: OpenAsk], livePanes: Set<AgentRef>) -> OpenAsk? {
        visible.values.filter { livePanes.contains($0.ref) }
            .max { l, r in
                let lt = l.at ?? .distantPast, rt = r.at ?? .distantPast
                if lt != rt { return lt < rt }
                return l.paneID > r.paneID
            }
    }
}

extension OpenAsk {
    /// Whether the reader tagged this ask as one that has an answer sheet ("Answer sheet · 4 questions"): the sheet is where the captain acts on it.
    public var hasAnswerSheet: Bool { tags.contains { $0.lowercased().hasPrefix("answer sheet") } }
}
