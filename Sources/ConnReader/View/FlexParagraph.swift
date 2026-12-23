// The text element a header line is laid out from (slice Q3b, `Text/HeaderFlex.swift`). The content storage's delegate hands TextKit a `FlexParagraph` in place of the
// stored paragraph for every header line (a paragraph whose first character carries a `FlexRole`). Its `attributedString` is the stored line laid out for the container's
// width in force: a copy of the same length in which the gaps at a line break and before the right-aligned capsules are other characters, and the paragraph style has
// the tab stops. TextKit asks for the string again when the container's width changes, so a resize, the sidebar opening or a Watch column's width follows with no edit of
// the storage; the storage, the Mirror, Copy, Find and the selection keep reading the stored characters.
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class FlexParagraph: NSTextParagraph {
    private let stored: NSAttributedString
    private weak var container: NSTextContainer?
    private var shownFor: CGFloat = -1
    private var shown: NSAttributedString?

    init(_ stored: NSAttributedString, container: NSTextContainer) {
        self.stored = stored
        self.container = container
        super.init(attributedString: stored)
    }

    /// The stored line laid out for the container's width now, made again only when the width has changed.
    override var attributedString: NSAttributedString {
        guard let c = container else { return stored }
        let width = c.size.width
        if let shown, shownFor == width { return shown }
        let line = stored
        let copy = HeaderFlex.display(line, regionWidth: width - 2 * c.lineFragmentPadding, narrow: HeaderFlex.narrow(containerWidth: width)) { HeaderFlex.width(of: line, $0) } ?? line
        shown = copy
        shownFor = width
        return copy
    }
}

/// Gives a header line its `FlexParagraph`; every other paragraph is TextKit's own.
final class ReaderContentDelegate: NSObject, NSTextContentStorageDelegate {
    /// The text container the controller made or took from its text view, for a content storage that names no primary layout manager (UIKit's own stack does not).
    weak var container: NSTextContainer?
    /// How many header lines this delegate has made a `FlexParagraph` for (a check reads it: on the phone the first run found the capsules unaligned).
    nonisolated(unsafe) static var made = 0

    func textContentStorage(_ textContentStorage: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        let layout = textContentStorage.primaryTextLayoutManager ?? textContentStorage.textLayoutManagers.first
        guard let container = layout?.textContainer ?? self.container, let storage = textContentStorage.textStorage,
              range.length > 0, NSMaxRange(range) <= storage.length,
              storage.attribute(Styles.flexKey, at: range.location, effectiveRange: nil) != nil else { return nil }
        Self.made += 1
        return FlexParagraph(storage.attributedSubstring(from: range), container: container)
    }
}
