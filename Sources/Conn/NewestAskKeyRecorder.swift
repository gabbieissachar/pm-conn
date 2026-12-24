// The small dialog that records the system-wide key (Agents menu, "Key That Brings Conn to the Newest Ask", "Record Key..."): it reads one key press, says whether the key may be used and why not,
// and keeps it only when the person clicks Use This Key. A check never opens it: it is a window that takes the keyboard. The rules are `NewestAskKey.validate`, tested without a window.
import AppKit
import ConnCore

extension NewestAskKey {
    /// The key an event stands for: its own key code, the character the key types with no modifier held (so Shift or Option does not change the name), and its modifiers.
    init(event e: NSEvent) {
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: KeyModifiers = []
        if flags.contains(.command) { mods.insert(.command) }
        if flags.contains(.shift) { mods.insert(.shift) }
        if flags.contains(.option) { mods.insert(.option) }
        if flags.contains(.control) { mods.insert(.control) }
        let typed = e.characters(byApplyingModifiers: []) ?? e.charactersIgnoringModifiers ?? ""
        self.init(keyCode: Int(e.keyCode), name: KeyNames.name(keyCode: Int(e.keyCode), typed: typed), modifiers: mods)
    }
}

@MainActor
enum NewestAskKeyRecorder {
    static func run(model: AppModel) {
        let alert = NSAlert()
        alert.messageText = "Record the key that brings Conn to the newest ask"
        alert.informativeText = "Press the key you want, with Command held. It then works from any app. Escape cancels."
        let use = alert.addButton(withTitle: "Use This Key")
        alert.addButton(withTitle: "Cancel")
        use.isEnabled = false
        let shown = NSTextField(wrappingLabelWithString: "Waiting for a key\u{2026}")
        shown.font = .systemFont(ofSize: 13, weight: .semibold)
        shown.frame = NSRect(x: 0, y: 0, width: 300, height: 36)
        alert.accessoryView = shown
        var chosen: NewestAskKey?
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let key = NewestAskKey(event: e)
            // Escape, Return, Space and Tab with nothing held are the dialog's own (Cancel, the default button, the focused button, the next control): a key can be finished from the keyboard.
            if NewestAskKey.belongsToDialog(keyCode: key.keyCode, modifiers: key.modifiers) { return e }
            let verdict = model.verdict(for: key)
            if let why = verdict.refusal { chosen = nil; shown.stringValue = "\(key.display): \(why)"; use.isEnabled = false }
            else { chosen = key; shown.stringValue = key.display; use.isEnabled = true }
            return nil
        }
        defer { if let m = monitor { NSEvent.removeMonitor(m) } }
        guard alert.runModal() == .alertFirstButtonReturn, let key = chosen else { return }
        if let outcome = model.setNewestAskKey(key), outcome != .registered {
            let no = NSAlert()
            no.messageText = "That key could not be used"
            no.informativeText = outcome == .taken ? "Another app already has \(key.display). Record another key." : "The system refused \(key.display). Record another key."
            no.runModal()
        }
    }
}
