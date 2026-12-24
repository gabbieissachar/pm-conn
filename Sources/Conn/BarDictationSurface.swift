// The native reader's message bar as a dictation surface on the Mac (slice D3, README "Dictation in the reader's message box"). The controller speaks to a surface through
// `DictationSurface`; the bar's model speaks back through `DictationHost`. This one object is both ends of that: events from the controller go to the bar's model (`deliver`),
// and the model's messages go to the controller (`send`). Every native bar has one, the Reader column's and each Watch column's. It adds no rule of its own.
import AppKit
import ConnReader
import ConnDictation

@MainActor final class BarDictationSurface: DictationSurface, DictationHost {
    private weak var controller: DictationController?
    private weak var dictation: DictationBarExtension?
    /// The controller hears this surface: the bar's mic is on screen.
    private var registered = false

    private init(dictation: DictationBarExtension, controller: DictationController) {
        self.dictation = dictation; self.controller = controller
    }

    /// Plugs the controller into the bar's dictation: the bar then draws the mic, and the controller hears the bar while the mic is on screen. The surface is kept by the
    /// extension, which is the bar's. Nil when the bar has no dictation, or on a system with no speech API (before macOS 26), where no mic is drawn, as on a page.
    @discardableResult static func plug(into bar: MessageBarModel, controller: DictationController) -> BarDictationSurface? {
        guard controller.supported, let ext = bar.dictation else { return nil }
        let surface = BarDictationSurface(dictation: ext, controller: controller)
        ext.model.host = surface
        ext.keepAlive = surface
        ext.onShown = { [weak surface] on in if on { surface?.appear() } else { surface?.leave() } }
        return surface
    }

    /// The bar came on screen: the controller hears the surface, and the surface says hello as a page's script does, so the bar learns the language and the chord to show.
    func appear() {
        guard !registered, let controller else { return }
        registered = true
        controller.register(self)
        controller.handle(.hello, from: self)
    }

    /// The bar left the screen: a press in flight ends, keeping the words it wrote in the draft, and the controller lets the surface go.
    func leave() {
        guard registered else { return }
        registered = false
        dictation?.model.reset()
        controller?.unregister(self)
    }

    // MARK: DictationSurface

    /// The conversation in the box: its agent's name is ranked first for the recognizer.
    var shownSession: String? { dictation?.bar?.conversation }

    func deliver(_ event: DictationPageEvent) { dictation?.model.receive(event) }

    private var textView: NSView? { dictation?.bar?.textView as? NSView }

    /// In the key window and not hidden: a press may start from the bar, and a menu start may choose it.
    var isVisible: Bool {
        guard let v = textView, dictation?.covered != true else { return false }
        return v.window?.isKeyWindow == true && !v.isHiddenOrHasHiddenAncestor
    }

    /// The keyboard is in the bar's box or in its conversation (the web page's box and conversation are one page), whichever window is in front.
    var keyboardIsHere: Bool { dictation?.covered != true && (dictation?.bar?.textView?.hasFocus == true || dictation?.conversationHasKeyboard?() == true) }

    /// The same, in the key window.
    var hasKeyboardFocus: Bool { textView?.window?.isKeyWindow == true && keyboardIsHere }

    // MARK: DictationHost

    func send(_ message: DictationPageMessage) {
        // A press is about to begin: the names read for the next one are at most a minute old.
        if case .start = message { dictation?.refreshNames() }
        controller?.handle(message, from: self)
    }
}
