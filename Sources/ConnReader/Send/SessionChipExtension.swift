// The message bar's session chip (parity row 83) as the bar holds it: what it says, whether the row is a phone's width and whether its card is up. The
// words are `SessionChip`'s, the reader model hands them over (`ReaderModel+Runs.swift`) and `View/SessionChipView.swift` draws them. It sends nothing
// and changes nothing.
import SwiftUI
import Combine

@MainActor public final class SessionChipExtension: ObservableObject, BarExtension {
    /// What the chip says, or nil for no chip.
    @Published public private(set) var said: SessionChip.Said?
    /// The row is a phone's width: the chip shows the model and the context alone.
    @Published public private(set) var narrow = false
    /// The card is held up by a click, or the pointer rests on the chip or the card.
    @Published public private(set) var pinned = false
    @Published public private(set) var hovered = false
    /// The chip's row, in the window: how wide it is and where it ends, which the card goes by.
    @Published public private(set) var rowWidth: CGFloat = 0
    @Published public private(set) var rowEnd: CGFloat = 0
    #if os(macOS)
    /// The line that lies as wide as the row (`SessionChipRowProbe`): the column the chip is in.
    weak var rowView: NSView?
    #endif
    /// How long the pointer may be off the chip and the card before the card closes (the page's 150 ms).
    public var leaveDelay: Double = 0.15
    /// The page's 440 px of screen, less the bar's padding.
    public static let narrowRow: CGFloat = 416

    private var conversation: String?
    private var over: Set<String> = []
    private var leaving: Int?
    private weak var bar: MessageBarModel?
    private var redrawSub: AnyCancellable?

    public init() {}

    public func attach(to bar: MessageBarModel) {
        self.bar = bar
        redrawSub = objectWillChange.sink { [weak bar] _ in bar?.redraw() }
    }

    /// The card is up.
    public var isOpen: Bool { said != nil && (pinned || hovered) }

    /// What the chip says now, of which conversation. The card shuts when the chip moves to another conversation or goes.
    func show(_ said: SessionChip.Said?, of conversation: String?) {
        if self.conversation != conversation || said == nil { close() }
        self.conversation = conversation
        if self.said != said { self.said = said }
    }

    func measure(width: CGFloat, end: CGFloat) {
        if rowWidth != width { rowWidth = width }
        if rowEnd != end { rowEnd = end }
        let narrow = width > 0 && width <= Self.narrowRow
        if self.narrow != narrow { self.narrow = narrow }
    }

    /// A click or a tap: the card is held up, or shut.
    public func press() {
        if pinned { close() } else { pinned = true }
    }

    /// The pointer came onto the chip or the card (`part`), or left it. It may cross from one to the other.
    public func pointer(on part: String, inside: Bool) {
        if inside { over.insert(part) } else { over.remove(part) }
        if let h = leaving { bar?.clock.cancel(h); leaving = nil }
        if !over.isEmpty { if !hovered { hovered = true } } else if hovered {
            leaving = bar?.clock.after(leaveDelay) { [weak self] in
                self?.leaving = nil
                self?.hovered = false
            }
        }
    }

    public func close() {
        if let h = leaving { bar?.clock.cancel(h); leaving = nil }
        over = []
        if pinned { pinned = false }
        if hovered { hovered = false }
    }

    public func view(in slot: BarSlot, for bar: MessageBarModel) -> AnyView? {
        guard said != nil else { return nil }
        switch slot {
        case .aboveChip: return AnyView(SessionChipRowProbe(chip: self))
        case .actions: return AnyView(SessionChipView(chip: self))
        default: return nil
        }
    }
}
