// The native reader's side of the label and control manifest (parity slice Q0, the planning notes): the words the native reader
// already has the same as the web page's, one entry for each page control, named by the id `tools/parity-manifest.js` gives it. `ParityManifestTests` compares every
// entry with the page's manifest (`ParityManifestData`) and fails for a page control that is in neither this list nor `parity-exceptions.md` (the controls the native
// reader lacks or words differently), so a native word cannot drift from the page without a test saying so.
//
// What an entry holds, and what is compared with the page. The page's words may have several forms ("Done | Queue"; a number or name the page puts in is `{\u{2026}}`);
// the order of the forms does not matter.
//   - `text`: the words the control shows. `title`: its tooltip. `key`: its key. Each must equal the page's. A field the native control does not have is left empty, and then
//     the page's must be empty too: a control whose tooltip differs, or that has none where the page has one, is an exception line, not an entry.
//   - `aria`: the accessibility label, compared only for a control with neither text nor tooltip (an icon). For any other control it repeats the tooltip.
//   - `order`: the place the native reader draws the control among the entries of the same page function, as a rank to compare, not the page's own number (the page's counts
//     controls this reader does not have). It is typed here and checked against the page's order; nothing reads it from the native layout, so a slice that reorders the native
//     controls changes it by hand. Left out when the control has no neighbours here or sits in another place by state.
//   - `in`: the file or files under `Sources/ConnReader` whose string literals hold these words. `ParityManifestTests` checks each word (an icon's accessibility label too)
//     is still a string literal there (it follows interpolation and `\u{...}` escapes and ignores comments), so rewording the native control without changing this entry fails. It is a drift detector, not a
//     proof: the files of one entry are pooled, a word the code puts into an interpolation (the noun of "Show full reply") is not compared, and a one-letter key is found if
//     the letter is a literal. Entries with no `in` are read from the native code itself below, so they cannot drift.
//
// To add a word: a slice that builds a control the page has, with the same words, tooltip and key, adds its entry here and deletes the control's `pending` line from
// `parity-exceptions.md` in the same branch. To reword a native control: change the literal; the entry stays true only if the page's words are the same.
// Foundation only, so the iPhone app compiles it with the rest of `Sources/ConnReader`.
import Foundation

/// One page control whose words the native reader has the same as the page's.
public struct ParityWord: Equatable, Sendable {
    /// The manifest id (`tools/parity-manifest.js`): the page function that builds the control and a slug of its words.
    public let id: String
    public let text: String
    public let title: String
    public let aria: String
    public let key: String
    public let order: Int?
    /// The files under `Sources/ConnReader` whose string literals hold the words; empty for a word read from native code.
    public let source: [String]

    public init(_ id: String, text: String = "", title: String = "", aria: String = "", key: String = "", order: Int? = nil, in source: [String] = []) {
        self.id = id; self.text = text; self.title = title; self.aria = aria; self.key = key; self.order = order; self.source = source
    }
}

public enum ParityWords {
    /// Every word. `ParityManifestTests` reads it; nothing in the app does. Several typed lists joined by `flatMap`, so the type check of each stays quick.
    public static let all: [ParityWord] = [inViews, barWords, columnWords, documentWords, askWords, fromCode].flatMap { $0 }

    /// The mark the page's manifest writes for a number or name the page puts into the words at run time.
    private static let hole = "{\u{2026}}"

    /// Words that are string literals in the views and text makers, named by their files.
    private static let inViews: [ParityWord] = [
        // The folded header: the three jumps and the answer sheet link
        ParityWord("header.up-you", text: "\u{2191} You", title: "Previous message from you (k)", key: "k", order: 7, in: ["View/ReaderHeader.swift"]),
        ParityWord("header.you-down", text: "You \u{2193}", title: "Next message from you (j)", key: "j", order: 8, in: ["View/ReaderHeader.swift"]),
        ParityWord("header.ask-down", text: "Ask \u{2193}", title: "Next reply that needs you (n)", key: "n", order: 9, in: ["View/ReaderHeader.swift"]),
        ParityWord("header.answer-sheet-go", text: "Answer sheet \u{2192}", title: "Answer sheet", in: ["View/ReaderHeader.swift"]),
        // The message bar: Add, Now, Keep, and its keys
        ParityWord("dock.add", text: "Add | Now | Keep", title: "Add to the batch and write the next comment (Cmd+Enter or Ctrl+Enter) | Send this message now (Enter; Cmd+Enter or Ctrl+Enter) | Do not send the command (Esc)", key: "Cmd+Enter or Ctrl+Enter", in: ["View/MessageBar.swift", "View/BatchView.swift"]),
        ParityWord("dock.retry", text: "Retry", title: "Send the same message again with the same send id: if the first try landed, nothing is typed twice", in: ["View/MessageBar.swift"]),
        ParityWord("dock-text.escape", text: "Escape", key: "Escape", in: ["View/MessageBar.swift"]),
        ParityWord("dock-text.enter", text: "Enter", key: "Enter", in: ["View/MessageBar.swift"]),
        // A reply card: its tags, asks box, fold and stop note
        ParityWord("verdictChip.needs-you", text: "Needs you", order: 3, in: ["Text/TurnText.swift"]),
        ParityWord("verdictChip.answered-below", text: "Answered below", order: 4, in: ["Text/TurnText.swift"]),
        ParityWord("verdictChip.no-reply", text: "No reply", order: 5, in: ["Text/TurnText.swift"]),
        ParityWord("replyCard.and-more-below", text: "and \(hole) more below", in: ["Text/AskBox.swift"]),
        ParityWord("replyCard.show-full-reply-words", text: "Show full reply (\(hole) words)", in: ["Text/TurnText.swift"]),
        ParityWord("replyCard.stopped-before-it-finished", text: "Stopped before it finished.", in: ["Text/TurnText.swift"]),
        ParityWord("message.show-full-message-words", text: "Show full message (\(hole) words)", in: ["Text/TurnText.swift"]),
        // Steps: the folds under a reply
        ParityWord("draw.more-step", text: "\(hole) more step\(hole)", in: ["Text/TurnText.swift"]),
        ParityWord("flowBlock.hide-earlier-messages", text: "Hide earlier messages | \(hole) earlier message\(hole)", in: ["Text/TurnText.swift"]),
        ParityWord("flowBlock.tool-step", text: "\(hole) tool step\(hole)", in: ["Text/TurnText.swift"]),
        ParityWord("stepRow.failed", text: "failed", in: ["Text/TurnText.swift"]),
        // The step sheet
        ParityWord("sheetNode.prev", text: "\u{2039} Prev", order: 2, in: ["View/StepSheetView.swift"]),
        ParityWord("sheetNode.next", text: "Next \u{203A}", order: 3, in: ["View/StepSheetView.swift"]),
        ParityWord("sheetNode.close", text: "Close", order: 4, in: ["View/StepSheetView.swift"]),
        ParityWord("sheetNode.escape", text: "Escape", key: "Escape", in: ["View/StepSheetView.swift"]),
        ParityWord("sheetNode.arrowleft", text: "ArrowLeft", key: "ArrowLeft", in: ["View/StepSheetView.swift"]),
        ParityWord("sheetNode.arrowright", text: "ArrowRight", key: "ArrowRight", in: ["View/StepSheetView.swift"]),
        ParityWord("formatButton.format", text: "Format", title: "Lay the command out one statement per line", in: ["View/StepSheetView.swift"]),
        ParityWord("paintSheet.step-of", text: "Step \(hole) of \(hole)", in: ["Text/StepSheet.swift"]),
        ParityWord("paintSheet.failed", text: "\u{B7} failed", in: ["View/StepSheetView.swift"]),
        ParityWord("paintSheet.command", text: "Command | File | Input", in: ["Text/StepSheet.swift"]),
        ParityWord("paintSheet.change", text: "Change", in: ["View/StepSheetView.swift"]),
        ParityWord("paintSheet.show-full-diff-more-line", text: "Show full diff (\(hole) more line\(hole))", in: ["View/StepSheetView.swift"]),
        ParityWord("paintSheet.the-copy-keeps-the-first-1-500-characters-of-thi", text: "The copy keeps the first 1,500 characters of this change.", in: ["Text/StepSheet.swift"]),
        ParityWord("paintSheet.the-last-400-characters-of-the-output-kept-with", text: "The last 400 characters of the output, kept with the step.", in: ["Text/StepSheet.swift"]),
        ParityWord("paintSheet.show-all-lines", text: "Show all \(hole) lines", in: ["View/StepSheetView.swift"]),
        ParityWord("paintSheet.the-copy-keeps-the-last-of-characters", text: "The copy keeps the last \(hole) of \(hole) characters. | The copy keeps the first \(hole) of \(hole) characters.", in: ["Text/StepSheet.swift"]),
        ParityWord("paintSheet.no-output-was-kept-for-this-step", text: "No output was kept for this step.", in: ["Text/StepSheet.swift"]),
        ParityWord("paintSheet.loading-the-output", text: "Loading the output\u{2026}", in: ["Text/StepSheet.swift"]),
        ParityWord("paintSheet.output", text: "Output", in: ["View/StepSheetView.swift"]),
        // Marks: the toast, Pins and Queue panels
        ParityWord("toast.undo", text: "Undo", in: ["Marks/MarksModel.swift"]),
        ParityWord("setHidden.hid-the", text: "Hid the \(hole).", in: ["Marks/MarksModel.swift"]),
        ParityWord("paintPins.nothing-pinned-in-this-conversation-all-conversa", text: "Nothing pinned in this conversation. All conversations lists the others. | Nothing pinned yet. Pin on a message or a reply keeps it here.", in: ["View/PinsPanel.swift"]),
        ParityWord("paintPins.save", text: "Save", in: ["View/PinsPanel.swift"]),
        ParityWord("paintPins.cancel", text: "Cancel", in: ["View/PinsPanel.swift"]),
        ParityWord("doneQueued.done-left", text: "Done \u{B7} \(hole) left | Done \u{B7} queue empty", in: ["Marks/MarksModel.swift"]),
        ParityWord("clearQueue.cleared", text: "Cleared \(hole)", in: ["Marks/MarksModel.swift"]),
        ParityWord("paintQueuePanel.nothing-queued-in-this-conversation-queue-on-a-r", text: "Nothing queued in this conversation. Queue on a reply sets it aside here, to come back to; Done takes it off.", in: ["View/QueuePanel.swift"]),
        // The Documents view: the Files list
        ParityWord("paintFolding.show-folders", text: "Show folders | Fold all | Unfold all", in: ["View/FilesPane.swift"]),
        ParityWord("paintFiles.no-file-matches-try-fewer-words-or-all", text: "No file matches. Try fewer words, or All.", in: ["View/FilesPane.swift"]),
        ParityWord("docShell.find-a-file-or-folder", text: "Find a file or folder", in: ["View/FilesPane.swift"]),
        ParityWord("docShell.find-a-file-folder-or-task", text: "Find a file, folder or task | Find a file or folder", in: ["View/FilesPane.swift"]),        // Search across conversations (slice Q5 part B), the New reply pill (slice Q5 part A) and the wake-ups (slice Q6): added at the integration, since those slices were written
        // before this registry existed. The words are the page's; each is checked against the files that draw them.
        ParityWord("overlay.new-reply-down", text: "New reply \u{2193}", in: ["View/NewReplyPill.swift"]),
        ParityWord("header.search", title: "Search this conversation or all of them (/ or Cmd/Ctrl+F)", key: "/ or Cmd/Ctrl+F", in: ["Text/SearchLook.swift"]),
        ParityWord("header.search.2", text: "Search", in: ["Text/SearchLook.swift"]),
        ParityWord("header.up", text: "\u{2191}", title: "Previous match (Shift+Enter)", key: "Shift+Enter", in: ["Text/SearchLook.swift", "View/SearchPanel.swift"]),
        ParityWord("header.list", text: "List", title: "Show or hide the list of matches", in: ["Text/SearchLook.swift"]),
        ParityWord("header.anyone", text: "Anyone", title: "Anyone's words", in: ["Text/SearchLook.swift"]),
        ParityWord("header.you", text: "You", title: "Your own messages", in: ["Text/SearchLook.swift"]),
        ParityWord("header.replies", text: "Replies", title: "Replies and working notes", in: ["Text/SearchLook.swift"]),
        ParityWord("header.needs-you", text: "Needs you", title: "Replies that need you", in: ["Text/SearchLook.swift"]),
        ParityWord("header.firstmate", text: "Firstmate", title: "Firstmate's instructions", in: ["Text/SearchLook.swift"]),
        ParityWord("header.tools", text: "Tools", title: "Tool steps: what the agent ran, read, edited or asked", in: ["Text/SearchLook.swift"]),
        ParityWord("header.failed", text: "Failed", title: "Only the steps that failed", in: ["Text/SearchLook.swift"]),
        ParityWord("renderReader.wake-ups", text: "Wake-ups", title: "Show or fold wake-ups (w)", key: "w", in: ["Text/HeaderRules.swift", "Text/JumpRules.swift"]),
        ParityWord("collapseRun.wake-ups-nothing-new", text: "\(hole) wake-ups, nothing new", in: ["Text/RunRows.swift"]),
        ParityWord("queueNext.none-of-the-queue-is-on-the-page", text: "None of the queue is on the page | The queue is empty", in: ["Marks/MarksModel.swift"]),
        ParityWord("paintSearch.off-while-this-conversation-has-its-own-search-c", title: "Off while this conversation has its own search. Close that search first. | Every conversation on this page", in: ["Text/SearchLook.swift"]),
        ParityWord("paintHitList.folded-wake-up", text: "folded wake-up", in: ["Text/SearchLook.swift"]),
        ParityWord("paintHitList.the-first-of-are-listed-and-the-arrows-reach-the", text: "The first \(hole) of \(hole) are listed, and the arrows reach them all. Add a word, or pick Replies or You, to narrow it.", in: ["Text/SearchLook.swift"]),
        // The rest of what those two slices built (conn-nr-integrate-fix): the wake-ups' line, row and doorbell divider, the list's words and the panel's Escape.
        ParityWord("inputBlock.firstmate-rang-again", text: "Firstmate rang again \u{B7} \(hole)", title: "\(hole): the doorbell for the Firstmate instruction above, again", in: ["Text/TurnText+Q6.swift"]),
        ParityWord("exchangeNode.wake-up", text: "Wake-up \u{B7} \(hole) \u{B7} \(hole)", order: 1, in: ["Text/TurnText+Q6.swift"]),
        ParityWord("exchangeNode.wake-up.2", text: "Wake-up \u{B7} \(hole)", order: 2, in: ["Text/TurnText+Q6.swift"]),
        ParityWord("paintHitList.conversation", text: "Conversation", in: ["View/ReaderModel+Search.swift"]),
        ParityWord("search.escape", text: "Escape", key: "Escape", in: ["View/SearchPanel.swift"]),
        // The reply's Sheet button, its panel and "Comment on this" (slice Q9 tasks 1 and 2). The panel's first line is put together at run time, so it is read
        // from `SheetFix.line` below.
        ParityWord("sheetFixControl.sheet", text: "Sheet", title: "This reply's answer sheet: mark it wrong, or draw it again | This reply has no answer sheet: mark it as one that should have it, or draw it again", in: ["Text/SheetFix.swift"]),
        ParityWord("paintSheetFix.clear-mark", text: "Clear mark", title: "Take the mark off this reply", order: 1, in: ["Text/SheetFix.swift"]),
        ParityWord("paintSheetFix.mark-this-sheet-is-wrong", text: "Mark: this sheet is wrong | Mark: this should be a sheet", title: "Keep this reply for the sheet finder's tests (reader.py sheet-flags)", order: 2, in: ["Text/SheetFix.swift"]),
        ParityWord("paintSheetFix.re-render", text: "Re-render", title: "Build the pages again now, with the sheet finder as it is on disk", order: 3, in: ["Text/SheetFix.swift"]),
        ParityWord("paintSheetFix.a-marked-reply-is-kept-for-the-finder-s-tests-re", text: "A marked reply is kept for the finder's tests: reader.py sheet-flags lists them and prints a reply's shape with its words masked.", order: 5, in: ["Text/SheetFix.swift"]),
        ParityWord("overlay.comment-on-this", text: "Comment on this", title: "Comment on this (\(hole))", in: ["Text/CommentRules.swift"]),
    ]

    /// The message bar, its batch and its sent messages.
    private static let barWords: [ParityWord] = [
        // The batch and the @ list (slice D2); Edit and Plain message are a batch item's own
        ParityWord("dock.dock-batch-toggle", text: "\u{25BE} Batch \u{B7} \(hole) comment\(hole) to send together | \u{25B8} Batch \u{B7} \(hole) comment\(hole) to send together", in: ["View/BatchView.swift"]),
        ParityWord("dock.clear-all", text: "Clear all | Remove it? | Remove all \(hole)?", title: "Remove every comment from the batch", in: ["View/BatchView.swift"]),
        ParityWord("renderBatch.plain-message", text: "Plain message", order: 1, in: ["Send/BatchExtension.swift"]),
        ParityWord("renderBatch.edit", text: "Edit", title: "Put this comment back in the box", order: 2, in: ["View/BatchView.swift"]),
        ParityWord("renderDock.comment-exact-text-shows-what-send-types", text: "\(hole) comment\(hole) - Exact text shows what Send types", in: ["View/MessageBar.swift"]),
        ParityWord("dock.photos-to-send", aria: "Photos to send", in: ["View/PhotoStrip.swift"]),
        ParityWord("dock.registered-sessions", aria: "Registered sessions", in: ["View/MentionList.swift"]),
        ParityWord("dock.up-down-choose-enter-inserts-esc-closes", text: "\u{2191}\u{2193} choose \u{B7} Enter inserts \u{B7} Esc closes", in: ["View/MentionList.swift"]),
        // Send's exact text, a worker's warning and the pointer's passage (slices D1 and Q7)
        ParityWord("dock.sends-exactly", text: "Sends exactly:", in: ["View/MessageBar.swift"]),
        ParityWord("dock.sends-exactly.2", text: "Sends exactly: | Sends exactly (a command goes alone, without the pointer): | Comment \(hole) reads:", in: ["View/MessageBar.swift"]),
        // The line of actions: Exact text, the session chip, Copy; then the chip's card (row 83). The chip and the card have the page's one name
        ParityWord("dock.exact-text", text: "Exact text | Hide exact text", order: 1, in: ["View/MessageBar.swift"]),
        ParityWord("dock.session-details", aria: "Session details", order: 2, in: ["View/SessionChipView.swift"]),
        ParityWord("dock.copy", text: "Copy", title: "Copy the message", order: 3, in: ["View/MessageBar.swift"]),
        ParityWord("dock.session-details.2", aria: "Session details", order: 4, in: ["View/SessionChipView.swift"]),
        ParityWord("dock.account", text: "Account", order: 5, in: ["View/SessionChipView.swift"]),
        ParityWord("dock.model", text: "Model", order: 6, in: ["View/SessionChipView.swift"]),
        ParityWord("dock.effort", text: "Effort", order: 7, in: ["View/SessionChipView.swift"]),
        ParityWord("dock.context", text: "Context", order: 8, in: ["View/SessionChipView.swift"]),
        ParityWord("dock.roll-overs", text: "Roll-overs", order: 9, in: ["View/SessionChipView.swift"]),
        ParityWord("dock.restarts-with-a-handoff-note", text: "restarts with a handoff note", order: 10, in: ["View/SessionChipView.swift"]),
        ParityWord("dock.summaries", text: "Summaries", order: 11, in: ["View/SessionChipView.swift"]),
        ParityWord("dock.times-it-shortened-its-own-history", text: "times it shortened its own history", order: 12, in: ["View/SessionChipView.swift"]),
        ParityWord("dock.this-is-a-worker-firstmate-only-sees-direct-mess", text: "This is a worker. Firstmate only sees direct messages at its next review.", in: ["View/MessageBar.swift"]),
        ParityWord("dock.remove", text: "remove", in: ["View/MessageBar.swift"]),
        // A sent message not yet in the transcript (slice Q7)
        ParityWord("pendingNode.you", text: "You", in: ["Text/PendingText.swift"]),
        ParityWord("pendingNode.dismiss", text: "Dismiss", in: ["Text/PendingText.swift"]),
    ]

    /// The header and what the column draws.
    private static let columnWords: [ParityWord] = [
        // The header's title row, tabs and Sync (slices Q1 and Q4), and the copy note
        ParityWord("paintStar.unstar-this-session-it-leaves-the-starred-group", title: "Unstar this session: it leaves the Starred group at the top of the picker | Star this session: keep it at the top of the picker", in: ["View/ReaderHeader.swift"]),
        ParityWord("header.conversation", title: "Conversation", aria: "Conversation", in: ["View/ReaderHeader.swift"]),
        ParityWord("header.documents", title: "Documents | \(hole) (on screen)", aria: "Documents", in: ["View/DocumentsView.swift", "Text/HeaderRules.swift"]),
        ParityWord("header.bar-toggle", aria: "Close the search | Hide the tabs and controls | Show the tabs and controls", in: ["View/ReaderHeader.swift", "Text/SearchLook.swift"]),
        ParityWord("header.sync", text: "Sync | Syncing\u{2026}", in: ["View/ReaderHeader.swift"]),
        ParityWord("header.conversation.2", text: "Conversation", in: ["Text/HeaderRules.swift"]),
        ParityWord("header.documents.2", text: "Documents", in: ["Text/HeaderRules.swift"]),
        ParityWord("overlay.copied", text: "Copied", in: ["View/ReaderHeader.swift", "View/CopyOnSelect.swift"]),
        // A message of yours (slice Q3)
        ParityWord("inputBlock.sent-while-it-was-busy", text: "\u{B7} sent while it was busy", in: ["Text/TurnText.swift"]),
        ParityWord("inputBlock.show-all-words", text: "Show all (\(hole) words)", in: ["Text/TurnText.swift"]),
        // A pin's description (slice Q5)
        ParityWord("paintPins.short-description", text: "Short description (optional)", in: ["View/PinsPanel.swift"]),
        ParityWord("paintPins.edit", text: "Edit", in: ["View/PinsPanel.swift"]),
        ParityWord("paintPins.unpin", text: "Unpin", in: ["View/PinsPanel.swift"]),
        // What the column says with nothing to draw (slice Q9 task 3)
        ParityWord("renderReader.no-conversation-on-the-reader", text: "No conversation on the reader", in: ["Text/NoticeWords.swift"]),
        ParityWord("renderReader.no-transcript-yet-for-this-session", text: "No transcript yet for this session. | No turns in this session.", in: ["Text/NoticeWords.swift"]),
        ParityWord("whenReady.loading", text: "Loading\u{2026}", in: ["Text/NoticeWords.swift"]),
        ParityWord("whenReady.could-not-load-this", text: "Could not load this: \(hole)", in: ["Text/NoticeWords.swift"]),
        ParityWord("page.could-not-load-the-transcripts", text: "Could not load the transcripts: \(hole)", in: ["Text/NoticeWords.swift"]),
    ]

    /// The Documents view.
    private static let documentWords: [ParityWord] = [
        // The Files list and Folder (slice Q10)
        ParityWord("fillDocumentsInto.no-file-in-a-task-folder", text: "No file in a task folder | No file named", in: ["View/DocumentsView.swift"]),
        ParityWord("docShell.escape", text: "Escape", key: "Escape", in: ["View/DocumentsView.swift"]),
        ParityWord("groupNode.files-in-no-task-folder", text: "files in no task folder", in: ["Text/DocBrowse.swift"]),
        ParityWord("groupNode.other-files", text: "Other files", in: ["Text/DocBrowse.swift"]),
        ParityWord("groupNode.one-file-from-each-of-its-own-folders", text: "one file from each of its own folders", in: ["Text/DocBrowse.swift"]),
        ParityWord("groupNode.single-files", text: "Single files", in: ["Text/DocBrowse.swift"]),
        ParityWord("pinsGroup.pinned-folders-that-match", text: "Pinned folders that match | Pinned folders", in: ["View/FolderPane.swift"]),
        ParityWord("findBody.searching", text: "Searching\u{2026}", in: ["View/FolderPane.swift"]),
        ParityWord("paintBrowse.no-folder", text: "No folder", in: ["View/FolderPane.swift"]),
        ParityWord("paintBrowse.this-file-has-no-folder-on-this-computer-to-brow", text: "This file has no folder on this computer to browse.", in: ["View/FolderPane.swift"]),
        ParityWord("paintBrowse.reading-the-folder", text: "Reading the folder\u{2026}", in: ["View/FolderPane.swift"]),
        ParityWord("paintBrowse.no-folder-and-no-markdown-html-or-picture-file-h", text: "No folder, and no Markdown, HTML or picture file, here.", in: ["View/FolderPane.swift"]),
        ParityWord("machineSwitch.machine-whose-folders-are-shown", title: "Whose folders to browse", in: ["View/FolderPane.swift"]),
        // An open file (slice Q10)
        ParityWord("renderDocViewIn.back-to-the-turn", text: "\u{2190} Back to the turn", title: "The turn whose reply named this file", in: ["View/DocumentPane.swift"]),
        ParityWord("renderDocViewIn.files", text: "\u{2039} Files (\(hole))", title: "The files this session names", in: ["View/DocumentPane.swift"]),
        ParityWord("renderDocViewIn.open-in-editor", text: "Open in editor", in: ["View/DocumentPane.swift"]),
        ParityWord("renderDocViewIn.open-in-your-editor", title: "Open \(hole) in your editor", in: ["View/DocumentPane.swift"]),
        ParityWord("renderDocViewIn.the-file-could-not-be-opened", text: "The file could not be opened: \(hole) | Opening\u{2026}", in: ["View/DocumentPane.swift", "View/ReaderModel+Documents.swift"]),
        ParityWord("renderDocViewIn.the-file-could-not-be-opened.2", text: "The file could not be opened: \(hole) | Opening\u{2026}", in: ["View/DocumentPane.swift", "View/ReaderModel+Documents.swift"]),
        ParityWord("renderDocViewIn.this-file-has-no-headings", text: "This file has no headings.", in: ["View/DocumentPane.swift"]),
        ParityWord("renderDocViewIn.contents.2", text: "Contents (\(hole))", in: ["View/DocumentPane.swift"]),
        ParityWord("imageDocView.full-size", text: "Full size | Fit width", title: "Show the picture at its own size, scrolling both ways | The picture is already at its own size | Fit the picture to the width of the screen", in: ["View/DocumentPane.swift"]),
        ParityWord("open.the-picture-could-not-be-shown-the-file-may-be-d", text: "The picture could not be shown: the file may be damaged, or no longer there.", in: ["View/DocumentPane.swift"]),
        ParityWord("fileNode.code", text: "Code | Plain text", in: ["View/DocumentPane.swift"]),
        ParityWord("fileNode.this-file-is-empty", text: "This file is empty.", in: ["View/DocumentPane.swift"]),
    ]

    /// Permission cards.
    private static let askWords: [ParityWord] = [
        // A permission card (slice Q11); its folder line and Undo are read from `PermissionRules.card` below
        ParityWord("askCard.needs-you", text: "Needs you | Permission ask", in: ["Permissions/PermissionRules.swift"]),
        ParityWord("askCard.answer-it-on-the-laptop-s-own-page-or-in-the-pan", text: "Answer it on the laptop's own page, or in the pane. This page only shows it.", in: ["Permissions/PermissionRules.swift"]),
        ParityWord("askCard.allowing-in-s-nothing-has-been-answered-yet", text: "Allowing in \(hole) s \u{B7} nothing has been answered yet | Denying in \(hole) s \u{B7} nothing has been answered yet", in: ["Permissions/PermissionRules.swift"]),
        ParityWord("askCard.sending-the-answer", text: "Sending the answer\u{2026}", in: ["Permissions/PermissionRules.swift"]),
        ParityWord("askCard.allow-once", text: "Allow once", title: "Let Claude do exactly this, this one time (no standing permission)", order: 9, in: ["Permissions/PermissionRules.swift"]),
        ParityWord("askCard.deny", text: "Deny", title: "Refuse it and stop Claude's turn, as Esc does in the pane", order: 10, in: ["Permissions/PermissionRules.swift"]),
        ParityWord("askCard.part-of-what-it-asks-cannot-be-shown-here-so-it", text: "Part of what it asks cannot be shown here, so it cannot be allowed from here: answer in the pane on \(hole), or Deny. | This answer covers this one use only. Nothing is remembered.", in: ["Permissions/PermissionRules.swift"]),
        ParityWord("askCard.claude-also-offers-don-t-ask-again-that-choice-i", text: "Claude also offers \"don't ask again\" (\(hole)). That choice is not offered here: answer in the pane for it.", in: ["Permissions/PermissionRules.swift"]),
        ParityWord("paintAskHold.in-s-nothing-has-been-answered-yet", text: "\(hole) in \(hole) s \u{B7} nothing has been answered yet | Undo \(hole)", in: ["Permissions/PermissionRules.swift"]),
        // Esc takes an answer back while its card waits (`MessageBarModel`)
        ParityWord("page.escape", text: "Escape", key: "Escape", order: 5, in: ["Send/MessageBarModel.swift"]),
    ]

    /// Words read from the native code itself: the value is what the reader draws, so it cannot drift from this entry.
    private static let fromCode: [ParityWord] = {
        var out: [ParityWord] = []
        // The sheet button of a reply: both labels (`TurnButton.sheetEntries`, the reply's "Answer sheet" and the settled "Answered ... open the answer sheet").
        out.append(ParityWord("replyCard.answered-open-the-answer-sheet", text: TurnButton.sheetEntries.map { $0.label([]) }.joined(separator: " | ")))
        // The Sheet panel's first line, in each of its forms: not marked, or marked as either kind, with and without a sheet.
        var lines: [String] = []
        for kind in [nil, "wrong", "missing"] {
            for questions in [hole, nil] {
                lines.append(SheetFix.line(questions: questions, flag: kind.map { (kind: $0, when: hole) }))
            }
        }
        out.append(ParityWord("paintSheetFix.marked-as-a-wrong-sheet-it-has-an-answer-sheet-w", text: lines.joined(separator: " | "), order: 4))
        // Copy on select: the pill's label and the tooltip of each state (`HeaderRules.pills`). A reader that stops drawing the pill drops the entry.
        func pill(_ on: Bool) -> HeaderPill? {
            var state = HeaderPillState()
            state.copyOnSelect = on
            return HeaderRules.pills(state).first { $0.kind == .copyOnSelect }
        }
        if let on = pill(true), let off = pill(false) {
            out.append(ParityWord("copySelectionToggle.copy-on-select", text: on.label, title: [on.help, off.help].joined(separator: " | ")))
        }
        // What a step of a kind the page does not name is called (`StepsView.label`).
        for id in ["stepRow.tool", "paintSheet.tool"] { out.append(ParityWord(id, text: StepsView.label(""))) }
        // The search panel (slice Q5 part B): its scope chips, the chips' group, the next and close buttons and the box's two keys, from the words the panel draws. A key is the one
        // its button's tooltip names.
        func hint(_ help: String) -> String {
            guard help.hasSuffix(")"), let open = help.lastIndex(of: "(") else { return "" }
            return String(help[help.index(after: open)..<help.index(before: help.endIndex)])
        }
        for s in SearchLook.scopes { out.append(ParityWord(s.scope == .here ? "header.this-conversation" : "header.all-conversations", text: s.short + s.long, title: s.help)) }
        out.append(ParityWord("header.where-and-whose", aria: SearchLook.groupLabel))
        out.append(ParityWord("paintHitList.needs-you", text: SearchLook.needsYou))  // the chips of a row of the list
        out.append(ParityWord("paintHitList.pinned", text: SearchLook.pinned))
        out.append(ParityWord("header.down", text: SearchLook.nextGlyph, title: SearchLook.nextHelp, key: hint(SearchLook.nextHelp)))
        out.append(ParityWord("header.close", text: SearchLook.closeGlyph, title: SearchLook.closeHelp, key: hint(SearchLook.closeHelp)))
        for (id, help, order) in [("sq-input.enter", SearchLook.nextHelp, 1), ("sq-input.shift+enter", SearchLook.previousHelp, 2)] {
            out.append(ParityWord(id, text: hint(help), key: hint(help), order: order))
        }
        #if os(macOS)
        // The search's Cmd keys, each with what the reader's own rule does with it (`SearchKey.rule`): a key the rule gives another job drops its entry.
        let commands: [(letter: String, shift: Bool, isOpen: Bool, does: SearchKey, order: Int)] = [("f", false, false, .open(.here), 1), ("f", true, false, .open(.all), 2), ("g", false, true, .step(1), 3), ("g", true, true, .step(-1), 4)]
        for c in commands where SearchKey.rule(key: c.letter, shift: c.shift, isOpen: c.isOpen, scope: .here, boxFocused: false) == c.does {
            let words = "Cmd+\(c.shift ? "Shift+" : "")\(c.letter)"
            out.append(ParityWord("page.\(words.lowercased())", text: words, key: words, order: c.order))
        }
        #endif
        // The bare keys of the text view, in the page's order, each with what the page does with it: j goes to your next message, k to your previous, n to the next reply
        // that needs you (`JumpRules.jump(forKey:)`). A key that does something else, or nothing, drops its entry.
        let keys: [(id: String, key: String, order: Int, does: ReaderJump)] = [("page.j", "j", 6, .nextMine), ("page.k", "k", 7, .previousMine), ("page.n", "n", 8, .nextAsk)]
        for k in keys where JumpRules.jump(forKey: k.key) == k.does {
            out.append(ParityWord(k.id, text: k.key, key: k.key, order: k.order))
        }
        // The bare keys q, w and / of the same handler (slices Q5 and Q6): q goes to the next queued reply, w shows or folds the wake-ups, / opens the search.
        let more: [(id: String, key: String, order: Int, does: ReaderKey)] = [("page.q", "q", 9, .nextQueued), ("page.w", "w", 10, .wakes), ("page.slash", "/", 11, .search)]
        for k in more where JumpRules.action(forKey: k.key) == k.does {
            out.append(ParityWord(k.id, text: k.key, key: k.key, order: k.order))
        }
        // The @ list's keys, each with what the list does with it (`Mention.keyAction`): a key the list gives another job drops its entry.
        let mentionKeys: [(name: String, press: Mention.Press, does: Mention.KeyAction)] = [
            ("Escape", Mention.Press("Escape"), .close), ("ArrowDown", Mention.Press("ArrowDown"), .next), ("ArrowUp", Mention.Press("ArrowUp"), .prev), ("Enter", Mention.Press("Enter"), .pick),
            ("Tab", Mention.Press("Tab"), .pick), ("Ctrl+n", Mention.Press("n", ctrl: true), .next), ("Ctrl+p", Mention.Press("p", ctrl: true), .prev),
        ]
        for (index, k) in mentionKeys.enumerated() where Mention.keyAction(open: true, rows: 1, k.press) == k.does {
            out.append(ParityWord("keyAction.\(k.name.lowercased())", text: k.name, key: k.name, order: index + 1))
        }
        // Who a message is from, for one you typed and for a command you ran (`TurnTextMaker.whoName`).
        let mine = [Turn(uid: "u", source: "captain"), Turn(uid: "u", who: hole, source: "captain", kind: "command")]
        out.append(ParityWord("inputBlock.you-ran", text: mine.map { TurnTextMaker.whoName($0) }.joined(separator: " | ")))
        // Words with a number in them: a 7 stands for it, and reads as the page's hole.
        func forms(_ words: [String]) -> String { words.map { $0.replacingOccurrences(of: "7", with: hole) }.joined(separator: " | ") }
        // The open header's pills (`HeaderRules.pills`), with nothing counted, with seven of each, and with the hidden parts on show. A key is the one the pill's tooltip names.
        var bare = HeaderPillState()
        bare.marks = true
        bare.canClose = true
        var counted = bare
        counted.pins = 7
        counted.queued = 7
        counted.hidden = 7
        var shown = bare
        shown.hiddenShown = true
        func pills(_ kind: HeaderPill.Kind, _ states: [HeaderPillState]) -> [HeaderPill] { states.compactMap { s in HeaderRules.pills(s).first { $0.kind == kind } } }
        let headerPills: [(id: String, kind: HeaderPill.Kind, order: Int?)] = [
            ("renderReader.your-previous", .previous, 1), ("renderReader.your-next-down", .next, 2), ("renderReader.next-ask-down", .nextAsk, 3), ("renderReader.close", .close, nil),
            ("renderReader.pins", .pins, 4), ("renderReader.queue", .queue, 5), ("renderReader.hidden", .hidden, nil),
        ]
        for p in headerPills {
            let drawn = pills(p.kind, [bare, counted, shown])
            guard let first = drawn.first else { continue }
            out.append(ParityWord(p.id, text: forms(drawn.map(\.label)), title: forms(drawn.map(\.help)), key: hint(first.help), order: p.order))
        }
        // The words the page writes on its Pins and Queue buttons as the counts change.
        out.append(ParityWord("paintPins.pins", text: forms(pills(.pins, [bare, counted]).map(\.label))))
        out.append(ParityWord("paintQueue.queue", text: forms(pills(.queue, [bare, counted]).map(\.label))))
        // The line under a task's folder in the Files list (`DocBrowse.groupsByTask`): with and without a backlog title, with and without files left out.
        let taskFile = DocFiles.Entry(doc: DocumentRef(id: "a", dir: "/h/data/t"))
        let tasks = [Leader.Task(title: "a"), Leader.Task(title: "a", more: 7), Leader.Task(), Leader.Task(more: 7)]
        out.append(ParityWord("groupNode.no-state-more-not-listed", text: forms(tasks.compactMap { DocBrowse.groupsByTask([taskFile], leader: Leader(dir: "/h", tasks: ["t": $0]), machine: nil).first?.line })))
        // The Files list's count line (`DocBrowse.countLine`, and `matchCount` while the list is narrowed).
        let cases: [(dirs: [String], byTask: Bool)] = [
            (["/h/data/t"], false), (["/h/data/t", "/h/data/u"], false), (["/h/data/t"], true), (["/h/data/t", "/h/data/u"], true), (["/h/data/t", "/o"], true), (["/h/data/t", "/h/data/u", "/o"], true),
        ]
        var countLines: [String] = cases.map { c in
            let files = c.dirs.map { DocFiles.Entry(doc: DocumentRef(id: $0, dir: $0)) }
            return DocBrowse.countLine(files: 7, groups: DocBrowse.groupsByTask(files, leader: Leader(dir: "/h"), machine: nil), byTask: c.byTask)
        }
        countLines.append(DocBrowse.matchCount(7, of: 7))
        out.append(ParityWord("paintFiles.of-files", text: forms(countLines.map { $0.replacingOccurrences(of: "[0-9]+", with: "7", options: .regularExpression) })))
        // A permission card's folder line, and its Undo button while an answer waits (`PermissionRules.card`).
        let list = Data(#"{"asks":[{"id":"a","session":"s","state":"open","cwd":"/p"}],"write":true}"#.utf8)
        if let ask = (try? PermissionList.parse(list))?.asks.first {
            var waiting = PermissionContext()
            waiting.held = (id: "a", decision: "allow", left: 7)
            if let folder = PermissionRules.card(ask, PermissionContext()).folder {
                out.append(ParityWord("askCard.in", text: folder.replacingOccurrences(of: "/p", with: hole)))
            }
            if let undo = PermissionRules.card(ask, waiting).buttons.first(where: { $0.kind == "undo" }) {
                out.append(ParityWord("askCard.undo", text: forms([undo.label]), title: undo.help, key: hint(undo.help)))
            }
        }
        // Cmd+Enter with a selected passage is "Comment on this" (slice Q9). A rule that stops taking Return (key code 36) with Cmd drops the entry.
        if CommentRules.isCommentKey(code: 36, command: true, control: false, shift: false, option: false, isRepeat: false) {
            out.append(ParityWord("pressed.cmd+enter", text: "Cmd+Enter", key: "Cmd+Enter"))
        }
        return out
    }()
}
