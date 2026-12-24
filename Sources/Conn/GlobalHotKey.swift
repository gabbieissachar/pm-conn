// A key that works from any app (README "A key that works from any app"): Carbon's `RegisterEventHotKey` registers one key for the whole login session. It needs no Input Monitoring or
// Accessibility permission, opens no window and reads no other key press: the system tells Conn only that this one combination went down. The registration is held only while the setting
// is on; `unregister()` gives the combination back to every app.
//
// What it does not do: it never lists, reads or logs another key, and it never registers anything but the one key it is asked for. A scripted launch never registers the person's saved key
// (`AppModel.applyNewestAskKey`); a check registers a combination that no keyboard has and gives it back before it ends.
import AppKit
import Carbon.HIToolbox
import ConnCore
import ConnDictation

@MainActor
final class GlobalHotKey {
    enum Outcome: Equatable {
        case registered
        /// Another app (or this one) already holds the combination.
        case taken
        /// The system refused for another reason (its code).
        case failed(Int)
    }

    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var action: (() -> Void)?
    private static let signature: OSType = 0x434F4E4E  // 'CONN'

    var isRegistered: Bool { hotKey != nil }
    private(set) var key: NewestAskKey?
    /// How many times the system has said the key went down (a check reads it; the action is what the person sees).
    private(set) var presses = 0

    /// Register `key`; the key that was registered before is given back first. `action` runs on the main thread each time the key goes down.
    func register(_ key: NewestAskKey, action: @escaping () -> Void) -> Outcome {
        unregister()
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            // The handler is a plain C function: it reaches this object through the pointer it was given, and the system calls it on the main thread.
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
                guard let userData = userData else { return OSStatus(eventNotHandledErr) }
                let me = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
                MainActor.assumeIsolated { me.fired() }
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else { handler = nil; return .failed(Int(status)) }
        }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(key.keyCode), Self.carbonModifiers(key.modifiers), EventHotKeyID(signature: Self.signature, id: 1), GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref = ref else { return Int(status) == Int(eventHotKeyExistsErr) ? .taken : .failed(Int(status)) }
        hotKey = ref
        self.key = key
        self.action = action
        return .registered
    }

    /// Give the combination back. The handler stays installed (it costs nothing and is reused by the next registration).
    func unregister() {
        if let ref = hotKey { UnregisterEventHotKey(ref) }
        hotKey = nil; key = nil; action = nil
    }

    private func fired() {
        presses += 1
        action?()
    }

    /// What the system does when the key goes down, for a check: no key is pressed and nothing is synthesised, the registered action just runs. False when no key is registered.
    @discardableResult
    func pressForCheck() -> Bool {
        guard isRegistered else { return false }
        fired()
        return true
    }

    static func carbonModifiers(_ m: KeyModifiers) -> UInt32 {
        var bits = 0
        if m.contains(.command) { bits |= cmdKey }
        if m.contains(.shift) { bits |= shiftKey }
        if m.contains(.option) { bits |= optionKey }
        if m.contains(.control) { bits |= controlKey }
        return UInt32(bits)
    }

    static func modifiers(carbon bits: Int) -> KeyModifiers {
        var m: KeyModifiers = []
        if bits & cmdKey != 0 { m.insert(.command) }
        if bits & shiftKey != 0 { m.insert(.shift) }
        if bits & optionKey != 0 { m.insert(.option) }
        if bits & controlKey != 0 { m.insert(.control) }
        return m
    }
}

/// The keys macOS holds for itself (Spotlight, the app switcher, screenshots, Mission Control and the rest): the system's own table of symbolic hot keys, the enabled ones, with a short fixed
/// list under it for the day the table cannot be read.
@MainActor
enum SystemShortcuts {
    static func reserved() -> [KeyCombo] {
        var found: [KeyCombo] = []
        var raw: Unmanaged<CFArray>?
        if CopySymbolicHotKeys(&raw) == noErr, let list = raw?.takeRetainedValue() as? [[String: Any]] {
            for entry in list {
                guard (entry[kHISymbolicHotKeyEnabled as String] as? Bool) ?? true,
                      let code = entry[kHISymbolicHotKeyCode as String] as? Int, (0...127).contains(code),
                      let bits = entry[kHISymbolicHotKeyModifiers as String] as? Int else { continue }
                let mods = GlobalHotKey.modifiers(carbon: bits)
                if !mods.isEmpty { found.append(KeyCombo(code, mods)) }
            }
        }
        return found + fallback
    }

    /// Command Space (Spotlight), the app switcher, the window cycler, the screenshot keys, Force Quit, and Control Command Space (the emoji picker).
    static let fallback: [KeyCombo] = [
        KeyCombo(49, [.command]), KeyCombo(49, [.command, .option]), KeyCombo(49, [.command, .control]),
        KeyCombo(48, [.command]), KeyCombo(48, [.command, .shift]), KeyCombo(50, [.command]), KeyCombo(50, [.command, .shift]),
        KeyCombo(20, [.command, .shift]), KeyCombo(21, [.command, .shift]), KeyCombo(23, [.command, .shift]),
        KeyCombo(53, [.command, .option]), KeyCombo(12, [.command, .control]),
    ]
}

/// The key equivalents Conn's own menus hold, and the chords its key monitors take: a system-wide key must never shadow them.
@MainActor
enum ConnOwnKeys {
    static func all(menu: NSMenu? = nil) -> [KeyChord] {
        var out: [KeyChord] = []
        func walk(_ m: NSMenu?) {
            for item in m?.items ?? [] {
                if !item.keyEquivalent.isEmpty {
                    var mods: KeyModifiers = []
                    let mask = item.keyEquivalentModifierMask
                    if mask.contains(.command) { mods.insert(.command) }
                    if mask.contains(.shift) { mods.insert(.shift) }
                    if mask.contains(.option) { mods.insert(.option) }
                    if mask.contains(.control) { mods.insert(.control) }
                    // An upper-case key equivalent means Shift is held.
                    if item.keyEquivalent != item.keyEquivalent.lowercased() { mods.insert(.shift) }
                    out.append(KeyChord(KeyNames.name(forMenuKey: item.keyEquivalent), mods))
                }
                walk(item.submenu)
            }
        }
        walk(menu ?? NSApp.mainMenu)
        out.append(KeyRule.focusToggle)
        var dictation: KeyModifiers = []
        if PushToTalk.chordModifiers.contains(.command) { dictation.insert(.command) }
        if PushToTalk.chordModifiers.contains(.shift) { dictation.insert(.shift) }
        out.append(KeyChord(PushToTalk.chordKey, dictation))
        return out
    }
}
