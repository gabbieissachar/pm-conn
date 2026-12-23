// The iPhone's system find panel (UIFindInteraction) over the Mirror: a match inside a table is found, counted and shown in its
// table, as on the Mac. UITextView's own searching sees a table as one attachment character, so the reader gives the find
// interaction this searchable object instead. Ranges are mirror offsets wrapped in UITextRange.
#if os(iOS)
import UIKit

final class MirrorPosition: UITextPosition {
    let offset: Int
    init(_ offset: Int) { self.offset = offset }
}

/// What one search reads off the main thread: copies that nothing else changes, and the panel's aggregator, which UIKit lets a search
/// fill from any thread.
struct SearchJob: @unchecked Sendable {
    let storage: NSString
    let mirror: Mirror
    let aggregator: UITextSearchAggregator<AnyHashable?>
}

final class MirrorRange: UITextRange {
    let r: NSRange
    init(_ r: NSRange) { self.r = r }
    override var start: UITextPosition { MirrorPosition(r.location) }
    override var end: UITextPosition { MirrorPosition(r.location + r.length) }
    override var isEmpty: Bool { r.length == 0 }
}

@MainActor final class MirrorSearcher: NSObject, @preconcurrency UITextSearching, UIFindInteractionDelegate {
    weak var controller: ReaderController?
    /// How many matches the last search found, and a call after each step (for a check).
    var found = 0
    var onEvent: ((String) -> Void)?
    /// The panel's aggregator of the last search: what a change of the text tells the panel through (it then searches again).
    private var aggregator: UITextSearchAggregator<AnyHashable?>?
    /// A match that was in the words a closed fold hides, by where it was: where it is now that the fold is open. The panel goes on to
    /// scroll to the range it gave.
    private var revealed: [Int: NSRange] = [:]

    init(controller: ReaderController) { self.controller = controller }

    func findInteraction(_ interaction: UIFindInteraction, sessionFor view: UIView) -> UIFindSession? {
        UITextSearchingFindSession(searchableObject: self)
    }

    /// The find panel came on or went: the words closed folds hide are made, or dropped.
    func findInteraction(_ interaction: UIFindInteraction, didBegin session: UIFindSession) { controller?.onFind?(true) }
    func findInteraction(_ interaction: UIFindInteraction, didEnd session: UIFindSession) { revealed = [:]; aggregator = nil; controller?.onFind?(false) }

    /// The text the panel searched changed under it (a fold opened, the hidden texts came in or went): it searches again.
    func textChanged() {
        revealed = [:]
        DispatchQueue.main.async { [weak self] in self?.aggregator?.invalidate() }
    }

    var selectedTextRange: UITextRange? {
        guard let c = controller, let tv = c.textView else { return nil }
        return MirrorRange(c.mirror.mirrorRange(tv.selectedRange))
    }

    func compare(_ foundRange: UITextRange, toRange: UITextRange, document: AnyHashable??) -> ComparisonResult {
        let a = (foundRange as? MirrorRange)?.r.location ?? 0, b = (toRange as? MirrorRange)?.r.location ?? 0
        return a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
    }

    func performTextSearch(queryString: String, options: UITextSearchOptions, resultAggregator: UITextSearchAggregator<AnyHashable?>) {
        aggregator = resultAggregator
        guard let c = controller else { resultAggregator.finishedSearching(); return }
        // A copy of the text and of the table map: a live turn may be appended on the main thread while this searches.
        let job = SearchJob(storage: NSString(string: c.storage.string), mirror: c.mirror.snapshot(), aggregator: resultAggregator)
        DispatchQueue.global(qos: .userInitiated).async {
            let hits = job.mirror.search(queryString, in: job.storage)
            for h in hits { job.aggregator.foundRange(MirrorRange(h), searchString: queryString, document: nil) }
            job.aggregator.finishedSearching()
            DispatchQueue.main.async { self.found = hits.count; self.onEvent?("finished") }
        }
    }

    func decorate(foundTextRange: UITextRange, document: AnyHashable??, usingStyle style: UITextSearchFoundTextStyle) {
        guard let c = controller, let r = (foundTextRange as? MirrorRange)?.r else { return }
        switch style {
        case .highlighted:
            if case .fold = c.mirror.place(r.location) {
                // The current match is in hidden text: its fold is opened and the match is the same words in the text that is there now.
                if let shown = c.reveal(r) { revealed[r.location] = shown; c.highlight(shown, current: true) }
            } else { c.highlight(r, current: true) }
            onEvent?("highlighted")
        case .found: c.highlight(r, current: false)
        default: c.unhighlight(r)
        }
    }

    func clearAllDecoratedFoundText() { controller?.clearHighlights() }

    func scrollRangeToVisible(_ range: UITextRange, inDocument: AnyHashable??) {
        guard let r = (range as? MirrorRange)?.r else { return }
        controller?.show(revealed[r.location] ?? r)
        onEvent?("scrolled")
    }
}
#endif
