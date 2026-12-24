// Dictation in the message bar (slice D3, README "Dictation in the reader's message box"): the bar's extension that owns a `BarDictationModel`, wires the bar's points to it and
// draws the mic beside the box, the EN/VI chip in the line of actions, and the cleanup cards and the note over the box, in the page's places. The rules are the model's; this file only
// connects them to the bar. A conversation has one box, so while a press is on, every bar on that conversation is locked (`MessageBarModel.dictating`).
// It draws nothing until a host is plugged in (`model.host`): the Mac app plugs the controller, the iPhone app its own host. Compiles for macOS and iOS.
import SwiftUI
import Combine
#if canImport(ConnDictation)
import ConnDictation
#endif

@MainActor public final class DictationBarExtension: BarExtension {
    public let model: BarDictationModel
    public private(set) weak var bar: MessageBarModel?
    private var box: MessageBarBox?
    private var watches: [AnyCancellable] = []
    /// What the box held when the extension last looked: the bar also says its box changed for a caret move, which is no edit.
    private var seen = ""
    /// The conversation the box was on when the extension last looked.
    private var conversation: String?
    /// When the registered names were last read, by the bar's clock.
    private var namesAt: Double?
    /// What the host's owner plugged in and wants kept for as long as this bar lives (the model holds its host weakly).
    public var keepAlive: AnyObject?
    /// The mic came on screen (true) or left it: the host takes the bar into its controller meanwhile, so a press ends when the bar goes.
    public var onShown: ((Bool) -> Void)?
    /// The mics of this bar that are on screen: a column that is rebuilt can draw the new one before the old one goes.
    private var mics: Set<UUID> = []

    /// A names read is good for this long.
    public static let namesSeconds: Double = 60

    public init(model: BarDictationModel? = nil) { self.model = model ?? BarDictationModel() }

    /// Something is drawn over the whole bar (Privacy, a conversation that is not this agent's). Set by the column. A press under it would record with its lit mic hidden,
    /// so it ends, keeping the words it wrote.
    public var covered = false { didSet { if covered && !oldValue { model.reset() } } }

    /// Whether the conversation this bar belongs to holds the keyboard (the reader sets it): the web page's box and conversation are one page, so dictation's keys work from either.
    public var conversationHasKeyboard: (() -> Bool)?

    public func attach(to bar: MessageBarModel) {
        guard self.bar !== bar else { return }
        self.bar = bar
        let box = MessageBarBox(bar)
        self.box = box
        model.box = box
        seen = bar.text
        conversation = bar.conversation
        // Escape ends a press that is getting ready or listening and throws its words away; the bar's own Escape (undo a held message, close a question, drop the pointer) comes after.
        bar.keyHooks.append { [weak self] key in key == .escape && self?.model.escape() == true }
        // `@Published` sends the new value before it is stored, so the value each closure carries is the one it uses.
        watches = [
            // The live words are dimmed in the text view.
            model.$dictated.sink { [weak bar] words in bar?.textView?.markLive(words?.live) },
            // A press locks every bar on the conversation, this one too, until it is over.
            model.$phase.removeDuplicates().sink { [weak bar] phase in
                bar?.setDictating(phase != .idle)
                // Dictating into a Watch column uses it, as a click in its box does: it is not the one to give to another agent.
                if phase == .preparing { bar?.noteUse() }
            },
        ]
    }

    public func view(in slot: BarSlot, for bar: MessageBarModel) -> AnyView? {
        guard model.host != nil else { return nil }
        switch slot {
        case .afterBox: return AnyView(MicButton(model: model, shown: { [weak self] mic, on in self?.shown(on, mic: mic) }))
        case .actions: return AnyView(LanguageChip(model: model))
        case .aboveBox: return AnyView(DictationAboveBox(model: model))
        case .aboveChip, .leading, .floating: return nil
        }
    }

    public func takesSend(in bar: MessageBarModel) -> Bool {
        if bar.dictatingElsewhere { return true }
        return model.sendRequested(isComposing: bar.textView?.isComposing ?? false)
    }

    public func blockReason(in bar: MessageBarModel) -> String? { bar.dictatingElsewhere ? "Dictation is busy with another message box." : nil }

    public func boxChanged(in bar: MessageBarModel) {
        guard !bar.text.utf16.elementsEqual(seen.utf16) else { return }
        seen = bar.text
        model.boxChanged(byUser: bar.inUserInput)
    }

    public func conversationChanged(to entry: LiveIndex.Entry?, in bar: MessageBarModel) {
        let previous = conversation
        conversation = bar.conversation
        seen = bar.text
        // A `/clear` gives the same conversation a new id: its box stays, and so does a press.
        if let previous, entry?.ids.contains(previous) == true { return }
        model.reset()
        refreshNames()
    }

    public func boxLostFocus(in bar: MessageBarModel, windowIsActive: Bool) { model.boxLostFocus(windowIsActive: windowIsActive) }

    /// A mic of this bar came on screen or left it. The host hears of the first one to come and the last one to go.
    public func shown(_ on: Bool, mic: UUID) {
        let was = !mics.isEmpty
        if on { mics.insert(mic) } else { mics.remove(mic) }
        if was == mics.isEmpty { onShown?(!was) }
        if on { namesAt = nil; refreshNames() }
    }

    /// The registered session names, read through the bar's own source (the @ list's) at most once a minute and handed to the recognizer's list.
    public func refreshNames() {
        guard model.host != nil, let bar, let source = bar.registered else { return }
        let now = bar.clock.now()
        if let at = namesAt, now - at < Self.namesSeconds { return }
        namesAt = now
        Task { [weak self] in
            // A list the reader is still making is asked again next time.
            guard let answer = try? await source.read(), answer.available, !answer.loading else { self?.namesAt = nil; return }
            self?.model.updateNames(answer.sessions.map(\.name))
        }
    }
}

extension MessageBarModel {
    /// The dictation extension of this bar, when it has one.
    public var dictation: DictationBarExtension? { extensions.lazy.compactMap { $0 as? DictationBarExtension }.first }
}
