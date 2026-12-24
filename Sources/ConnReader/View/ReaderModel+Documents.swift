// The model's side of the Documents view (parity slice Q10): the files listed, the file on screen and its contents, Files > Folder with its search and
// pinned folders, and what the view's buttons do. The rules are `Text/DocBrowse.swift`, the requests `Data/DocumentSource.swift`; the stored
// properties are in the `Slice properties` block of `ReaderModel.swift`. A reader whose source serves no files has no view: its tab is off and a file
// chip does nothing. Foundation, SwiftUI and Combine: macOS and iOS.
import SwiftUI
import Combine

/// How the person browses the files: the page keeps the same three choices in the browser's storage. One object serves every reader of the app; the app
/// keeps it (`onChanged`).
@MainActor public final class DocumentsChoice: ObservableObject {
    public struct Value: Equatable, Codable, Sendable {
        /// Files > Folder rather than the conversation's groups.
        public var folderView = false
        /// A leader's files by folder; unset, they are grouped by task.
        public var byFolder = false
        public var pinsFolded = false
        public init() {}
    }
    @Published public private(set) var value: Value
    public var onChanged: ((Value) -> Void)?
    public init(_ value: Value = Value()) { self.value = value }
    /// Each model that draws by these choices; one that answers false is gone and is dropped.
    private var watchers: [@MainActor () -> Bool] = []
    func watch(_ changed: @escaping @MainActor () -> Bool) { watchers.append(changed) }
    public func change(_ edit: (inout Value) -> Void) {
        var next = value
        edit(&next)
        guard next != value else { return }
        value = next
        onChanged?(next)
        watchers = watchers.filter { $0() }
    }
}

/// The view's state for the conversation on screen.
public struct DocumentsState: Equatable {
    public var isOpen = false
    /// The chosen file's id; nil until the view is opened.
    public var selected: String?
    /// The list is the page on screen, where only one page fits.
    public var showsList = false
    public var query = ""
    public var type: FileType?
    /// The groups held open; nil until one is folded or unfolded, when the newest and the open file's are.
    public var openGroups: Set<String>?
    /// The turn whose chip opened the file; nil for a file chosen in the list or the folder.
    public var from: String?
    /// The file whose folded contents list is open.
    public var contentsOf: String?
}

/// Files > Folder.
public struct FolderState: Equatable {
    public var path = ""
    /// The linked machine whose folders are shown; nil for this one's.
    public var machine: String?
    public var listing: FolderListing?
    public var error = ""
    public var loading = false
    /// The folder the person came from: the way back when a folder cannot be read.
    public var back = ""
    /// The file the folder last followed.
    var followed: String?
    public var query = ""
    public var found: FolderSearch?
    public var searching = false
    public var searchError = ""
    public var pins = FolderPins()
    public var pinsLoaded = false
    public var pinsLoading = false
    public var pinsBusy = false
    public var pinsError = ""
}

/// What the file's box holds.
public enum DocumentContent: Equatable {
    case empty
    case opening
    /// Its text is in the document's text view.
    case markdown
    case source(FileContents)
    case note(String)
    case picture(FileAddress, Data)
    /// An HTML page: it opens outside the view (ROADMAP: rendering it inside waits for the owner).
    case page
    case failed(String)
}

/// What the view works from and is not drawn.
@MainActor final class DocumentWork {
    var named: [DocFiles.Entry] = []
    var documents: [String: DocumentRef] = [:]
    var leader: Leader?
    /// What the list on screen was made from, and the number of the newest ask for one: an older list that arrives late is dropped.
    var listInputs: DocumentListInputs?
    var listRequest = 0
    /// The find over the list on screen: its files and their words, and the last answer.
    var finder: DocumentFinder?
    var found: (list: DocumentList, query: String, type: FileType?, files: [DocFiles.Entry])?
    /// Files opened from a folder, by conversation, each list in the order they were opened. Kept while the model lives, as the page keeps them until it is loaded again.
    var opened: [String: [DocumentRef]] = [:]
    /// The file read, and its time then.
    var loaded: (id: String, mtime: Double)?
    var request = 0
    var task: Task<Void, Never>?
    var folderRequest = 0
    var openRequest = 0
    var findRequest = 0
    var findTask: Task<Void, Never>?
    /// The choices as this model last drew them.
    var choice = DocumentsChoice.Value()
    /// The conversation's text had the keyboard when the view opened over it.
    var hadKeyboard = false
    /// The message bar's `claims` then: still the same at close, the person has not taken the box.
    var boxClaimsAtOpen = 0
    var pinsRequest = 0
    /// How long the folder's search box waits after a letter.
    var findPause: UInt64 = 250_000_000
}

extension ReaderModel {
    /// Called from `setUpSlices()`: the file's text starts at its top, its contents list follows the scroll, and copy on select works in it.
    func setUpDocuments() {
        documentController.readsFromTop = true
        copyOnSelect.watch(documentController)
        documentController.onChange = { [weak self] in MainActor.assumeIsolated { self?.documentScrolled() } }
        watchDocumentsChoice()
        register(turnAction: ReaderAction.documentAction) { [weak self] action in
            guard let self, let id = action.arg else { return }
            self.showDocument(id, from: action.uid)
        }
    }

    /// The choices are one object for every reader (the Reader column and the Watch columns), so each takes up a change another one made.
    func watchDocumentsChoice() {
        documentWork.choice = documentsChoice.value
        let choice = documentsChoice
        choice.watch { [weak self, weak choice] in
            guard let self, let choice, self.documentsChoice === choice else { return false }
            self.takeDocumentsChoice()
            return true
        }
    }

    private func takeDocumentsChoice() {
        let new = documentsChoice.value, old = documentWork.choice
        documentWork.choice = new
        if new.byFolder != old.byFolder {
            documentsView.openGroups = nil
            rebuildDocumentList()
        }
        if new.folderView != old.folderView {
            // The folder is read afresh each time it is shown, and it follows the file on screen again.
            documentWork.folderRequest += 1
            folderView.followed = nil; folderView.path = ""; folderView.listing = nil; folderView.error = ""; folderView.loading = false
            clearFolderSearch()
            folderView.pinsLoaded = false; folderView.pinsError = ""
            if new.folderView, documentsOpen { followDocument() }
        }
    }

    /// A click or a key in either text (the conversation's, the file's) is use, for a host that keeps count.
    public func watchTextUse(_ used: (() -> Void)?) {
        controller.onUse = used
        documentController.onUse = used
    }

    /// Takes the keyboard out of both texts, so a column whose content is hidden takes no key.
    public func resignTextFocus() {
        controller.resignFocus()
        documentController.resignFocus()
    }

    var documentSource: ReaderDocumentSource? { source as? ReaderDocumentSource }
    /// The files opened from a folder in the conversation on screen, filed with its machine: a far conversation and one of this Mac never share them.
    private var openedHere: [DocumentRef] {
        get { entry.flatMap { documentWork.opened[$0.cacheKey] } ?? [] }
        set { if let key = entry?.cacheKey { documentWork.opened[key] = newValue } }
    }
    public var hasDocumentsView: Bool { documentSource != nil }
    public var documentsOpen: Bool { documentsView.isOpen }
    /// The number on the header's tab.
    public var documentsCount: Int { listedDocuments.count }
    /// How many headings the file on screen has.
    public var documentContentsCount: Int { documentHeadings.count }

    // MARK: What the conversation says about its files

    /// Taken as soon as a conversation is read, changed turns or not: a task's files change without any turn changing. The list is made off the main
    /// thread and the one on screen stays until it is ready, since a leader's home holds tens of thousands of files.
    func noteDocuments(_ conversation: LiveConversation) async {
        documentWork.documents = conversation.documents
        documentWork.leader = conversation.leader
        documentWork.named = DocFiles.entries(from: conversation.turns)
        await rebuildDocumentListInBackground()
    }

    /// The newest turns are painted before the whole conversation is read, and their chips are links: their files are listed at once.
    func noteDocuments(newest turns: [Turn]) {
        documentWork.named = DocFiles.entries(from: turns)
        rebuildDocumentList()
    }

    func noteMachines(_ fresh: [MachineStatus]) {
        let firstLinked = !machines.contains { !$0.isSelf } && fresh.contains { !$0.isSelf }
        if machines != fresh { machines = fresh }
        bar?.machines = fresh
        // The first linked machine the list names: its stars are read now, not at the marks' next beat.
        if firstLinked { marks.refreshSoon() }
    }

    private var listInputs: DocumentListInputs {
        let work = documentWork
        return DocumentListInputs(named: work.named, documents: work.documents, leader: work.leader, opened: openedHere, machine: entry?.machine, byTask: groupsByTask)
    }

    /// Makes the list here and now: for what a person just did, and for the few files of the newest turns.
    func rebuildDocumentList() {
        let inputs = listInputs
        documentWork.listRequest += 1
        if inputs == documentWork.listInputs { refreshDocumentContent() } else { take(DocumentList(inputs), from: inputs) }
    }

    /// For what the reader read by itself: compared and made off the main thread, and dropped when another was asked for meanwhile. While a find is on,
    /// what it works from is made with the list, so the pane does not make that on the main thread.
    private func rebuildDocumentListInBackground() async {
        let inputs = listInputs, before = documentWork.listInputs
        let finding = DocBrowse.narrowing(query: documentsView.query, type: documentsView.type), words = !DocFiles.words(documentsView.query).isEmpty
        documentWork.listRequest += 1
        let request = documentWork.listRequest
        let made = await Task.detached(priority: .userInitiated) { () -> (list: DocumentList, finder: DocumentFinder?)? in
            guard inputs != before else { return nil }
            let list = DocumentList(inputs)
            return (list, finding ? DocumentFinder(list, words: words) : nil)
        }.value
        guard documentWork.listRequest == request else { return }
        guard let made else { refreshDocumentContent(); return }
        if let finder = made.finder { documentWork.finder = finder }
        take(made.list, from: inputs)
    }

    private func take(_ list: DocumentList, from inputs: DocumentListInputs) {
        let shown = currentDocument?.id
        documentWork.listInputs = inputs
        documentList = list
        // A type no listed file has any more is no filter.
        if let type = documentsView.type, !list.types.contains(type) { documentsView.type = nil }
        if documentsOpen, documentsChoice.value.folderView, currentDocument?.id != shown { followDocument() }
        refreshDocumentContent()
    }

    /// Another conversation (or none) is on screen.
    func resetDocuments() {
        let work = documentWork
        work.task?.cancel(); work.findTask?.cancel()
        work.request += 1; work.folderRequest += 1; work.openRequest += 1; work.findRequest += 1; work.pinsRequest += 1
        work.named = []; work.documents = [:]; work.leader = nil; work.loaded = nil
        work.listRequest += 1
        work.listInputs = nil; work.finder = nil; work.found = nil
        if !listedDocuments.isEmpty { documentList = DocumentList() }
        if documentsView != DocumentsState() { documentsView = DocumentsState() }
        if folderView != FolderState() { folderView = FolderState() }
        showContent(.empty)
        documentController.install([])
    }

    private func showContent(_ content: DocumentContent) {
        if documentContent != content { documentContent = content }
        if content != .markdown {
            if !documentHeadings.isEmpty { documentHeadings = [] }
            if documentHeading != nil { documentHeading = nil }
        }
    }

    // MARK: The list

    public var isLeaderConversation: Bool { DocBrowse.isLeader(documentWork.leader) }
    public var groupsByTask: Bool { DocBrowse.byTask(leader: documentWork.leader, stored: documentsChoice.value.byFolder ? "folder" : nil) }
    var documentLeader: Leader? { documentList.leader }

    public var listedDocuments: [DocFiles.Entry] { documentList.entries }

    public var documentGroups: [DocBrowse.Group] { documentList.groups }

    /// The files a query and a type leave, newest first. Worked out once for each query and type over one list.
    public var foundDocuments: [DocFiles.Entry] {
        let work = documentWork, list = documentList, query = documentsView.query, type = documentsView.type
        if let found = work.found, found.list === list, found.query == query, found.type == type { return found.files }
        if work.finder?.list !== list { work.finder = DocumentFinder(list) }
        let files = work.finder?.matches(query: query, type: type) ?? []
        work.found = (list, query, type, files)
        return files
    }

    /// The line under a match: its task and the folder in it, or its folder.
    public func foundPlace(_ file: DocFiles.Entry) -> String {
        if documentList.byTask, let leader = documentList.leader { return DocBrowse.taskWhere(file.doc, leader: leader, machine: documentList.machine) }
        return DocFiles.tail(file.doc.dir, max: 30)
    }

    public var currentDocument: DocFiles.Entry? { documentList.entry(documentsView.selected) ?? documentList.entries.last }

    /// The groups open now. `wide`: the list has room beside the file, so the newest starts open.
    public func openGroups(wide: Bool) -> Set<String> {
        if let chosen = documentsView.openGroups { return chosen }
        // The made list says which group the file on screen is in: nothing walks the files for it.
        var open = DocBrowse.opened(documentGroups, current: nil, wide: wide)
        if let home = documentList.group(of: currentDocument?.id) { open.insert(home) }
        return open
    }

    public func toggleGroup(_ key: String, wide: Bool) {
        var open = openGroups(wide: wide)
        if open.remove(key) == nil { open.insert(key) }
        documentsView.openGroups = open
    }

    public func foldAllGroups(wide: Bool) {
        let all = Set(documentGroups.map(\.key))
        documentsView.openGroups = openGroups(wide: wide).isSuperset(of: all) ? [] : all
    }

    public func setDocumentGrouping(byFolder: Bool) {
        documentsChoice.change { $0.byFolder = byFolder }
    }

    public func setFolderView(_ on: Bool) {
        documentsChoice.change { $0.folderView = on }
    }

    var contentsOpen: Bool { documentsView.contentsOf == currentDocument?.id }

    public func setContentsOpen(_ open: Bool) {
        documentsView.contentsOf = open ? currentDocument?.id : nil
    }

    // MARK: Into the view and out

    private func clearTheColumn() {
        closeStep(); marks.closePanel(); sheetFix.closePanel()
        answerSheet.close()
        // The conversation's text stays behind the view, unseen: it keeps neither the keyboard nor a find bar.
        if !documentsOpen {
            documentWork.hadKeyboard = controller.holdsKeyboard
            documentWork.boxClaimsAtOpen = bar?.claims ?? 0
        }
        controller.hideFind()
        controller.resignFocus()
    }

    /// The Documents tab: the view on the file chosen last (else the newest); where only one page fits, the list first when there is more than one.
    public func openDocuments() {
        guard hasDocumentsView, phase == .ready, whole else { return }
        let reopened = !documentsOpen
        clearTheColumn()
        documentsView.selected = currentDocument?.id
        documentsView.showsList = listedDocuments.count > 1
        documentsView.isOpen = true
        showFolderOfTheFile(reopened: reopened)
        refreshDocumentContent(reread: true)
    }

    private func showFolderOfTheFile(reopened: Bool) {
        guard documentsChoice.value.folderView else { return }
        followDocument()
        // A pin may have been made elsewhere (another reader, the phone) while the view was closed.
        if reopened, !folderView.pinsBusy, !folderView.pinsLoading { loadPins() }
    }

    /// A file chosen (a chip, a row, the picker). `from`: the turn whose chip was clicked, which "Back to the turn" returns to.
    public func showDocument(_ id: String, from turn: String? = nil) {
        guard hasDocumentsView, documentList.entry(id) != nil else { return }
        let reopened = !documentsOpen
        clearTheColumn()
        // A file the folder is still opening is no longer wanted.
        documentWork.openRequest += 1
        documentsView.from = turn
        documentsView.selected = id
        if let home = documentList.group(of: id) { documentsView.openGroups?.insert(home) }
        documentsView.showsList = false
        documentsView.isOpen = true
        showFolderOfTheFile(reopened: reopened)
        refreshDocumentContent(reread: true)
        // The view does not render HTML yet: a page the person chooses opens outside, as its chip did before.
        if let file = currentDocument?.doc, DocBrowse.kind(of: file) == "html" { openAlone() }
    }

    public func closeDocuments() {
        guard documentsView.isOpen else { return }
        documentWork.openRequest += 1
        documentsView.isOpen = false
        guard documentWork.hadKeyboard else { return }
        // The page never moves the keyboard to its composer on closing: a box that holds it without the person having taken it gives it up.
        var stray: AnyObject?
        if let bar, bar.claims == documentWork.boxClaimsAtOpen { stray = bar.textView }
        controller.takeKeyboard(over: documentController, from: stray)
    }

    public func showDocumentList() {
        documentWork.openRequest += 1
        documentsView.showsList = true
    }

    /// The turn "Back to the turn" goes to: the one whose chip opened the file, else the last whose message or reply named it.
    var turnBehind: String? { (documentsView.selected == currentDocument?.id ? documentsView.from : nil) ?? currentDocument?.turn }

    public func backToTurn() {
        guard let uid = turnBehind else { return }
        closeDocuments()
        go(to: uid)
    }

    // MARK: The file on screen

    /// Reads the file on screen when it is not the one read: another file, or a newer change of it. `reread` reads it again, as choosing it does.
    func refreshDocumentContent(reread: Bool = false) {
        guard documentsView.isOpen, let source = documentSource else { return }
        let work = documentWork
        guard let file = currentDocument?.doc else {
            work.loaded = nil
            showContent(.empty)
            return
        }
        let same = work.loaded?.id == file.id
        if same, !reread, file.mtime <= (work.loaded?.mtime ?? 0) { return }
        work.loaded = (file.id, file.mtime)
        work.request += 1
        let request = work.request
        work.task?.cancel()
        if !same {
            showContent(.opening)
            documentController.install([])
        }
        work.task = Task { [weak self] in await self?.read(file, from: source, request: request, drawn: same) }
    }

    /// The header's Reload, and a picture's.
    public func reloadDocument() { refreshDocumentContent(reread: true) }

    /// `drawn`: this file is on screen already, so an answer that could not be had leaves it there.
    private func read(_ file: DocumentRef, from source: ReaderDocumentSource, request: Int, drawn: Bool) async {
        let current = { [weak self] in self?.documentWork.request == request }
        do {
            switch DocBrowse.kind(of: file) {
            case "html":
                if current() { showContent(.page) }
            case "image":
                let picture = try await chosenAgain(file, from: source) { try await source.picture(id: file.id) }
                if current() { showContent(.picture(picture.address, picture.bytes)) }
            case "code", "text", "note":
                let contents = try await chosenAgain(file, from: source) { try await source.sourceText(id: file.id) }
                guard current() else { return }
                noteKind(of: file, contents)
                showContent(contents.kind == "note" ? .note(DocBrowse.noteText(why: contents.why, size: contents.size, limit: contents.limit)) : .source(contents))
            default:
                let contents = try await chosenAgain(file, from: source) { try await source.markdown(id: file.id) }
                if current() { show(markdown: contents.text, of: file.id, drawn: drawn) }
            }
        } catch {
            guard current() else { return }
            if drawn, documentContent != .opening, !isFailure(documentContent) { return }
            let refusal = error as? DocumentRefusal
            if DocBrowse.kind(of: file) == "image" {
                showContent(.failed(DocBrowse.goneNote(code: refusal?.code ?? "", message: refusal?.message ?? "", mention: file.mention, path: file.path)))
            } else {
                let words = refusal.map(\.message).flatMap { $0.isEmpty ? nil : $0 }
                showContent(.failed(words.map { "The file could not be opened: \($0)" } ?? "The file could not be opened."))
            }
        }
    }

    private func isFailure(_ content: DocumentContent) -> Bool { if case .failed = content { return true } else { return false } }

    /// A file opened from a folder is known to the reader by that choice, which its restart forgets: when an open answers "not on the page", the choice
    /// is made again and the open repeated.
    private func chosenAgain<Answer>(_ file: DocumentRef, from source: ReaderDocumentSource, _ ask: () async throws -> Answer) async throws -> Answer {
        do { return try await ask() } catch let refusal as DocumentRefusal {
            guard refusal.code == "not_listed", !file.path.isEmpty, openedHere.contains(where: { $0.id == file.id }) else { throw refusal }
            _ = try await source.openFile(path: file.path, machine: DocBrowse.machine(ofID: file.id))
            return try await ask()
        }
    }

    /// A file that was text and is binary now (or the reverse) is a note in the list too, so its mark, its type and the view agree.
    private func noteKind(of file: DocumentRef, _ contents: FileContents) {
        guard !contents.kind.isEmpty, contents.kind != file.kind, let i = openedHere.firstIndex(where: { $0.id == file.id }) else { return }
        openedHere[i] = DocumentRef(id: file.id, name: file.name, path: file.path, dir: file.dir, mention: file.mention, kind: contents.kind,
                                    size: contents.size, mtime: file.mtime, why: contents.why)
        rebuildDocumentList()
    }

    private func show(markdown: String, of id: String, drawn: Bool) {
        let rendered = DocRender.markdown(markdown, uid: "doc:" + id)
        if drawn, documentContent == .markdown, documentController.hashes == [rendered.text.hash] { return }
        let y = drawn && documentContent == .markdown ? documentController.scrollY : 0
        documentController.install([rendered.text])
        if let other = documentsView.contentsOf, other != id { documentsView.contentsOf = nil }
        let start = documentController.turnStart(rendered.text.uid) ?? 0
        documentHeadings = rendered.headings.map { DocRender.Heading(level: $0.level, words: $0.words, offset: start + $0.offset) }
        showContent(.markdown)
        if y > 0 { documentController.setScrollY(y) }
        documentScrolled()
    }

    /// The contents list marks the section the window is in.
    func documentScrolled() {
        guard documentContent == .markdown, !documentHeadings.isEmpty, let top = documentController.offset(atY: documentController.scrollY + 24) else { return }
        let at = documentHeadings.lastIndex { $0.offset <= top } ?? 0
        if documentHeading != at { documentHeading = at }
    }

    public func jump(toHeading i: Int) {
        guard documentHeadings.indices.contains(i) else { return }
        documentController.jump(to: documentHeadings[i].offset, dy: -8)
        documentHeading = i
        documentsView.contentsOf = nil
    }

    // MARK: The file's buttons

    /// A path clicked in the conversation's text. For this Mac's conversations it opens in the Editor, as the page does inside Conn. A linked
    /// machine's conversation names that machine's files: its listed file opens in the view, and any other path opens nothing, for the same words
    /// here name another file (no link is drawn for it, `PathLinks`). With no conversation set and ready, the text still held can be another
    /// machine's, so nothing opens.
    func openPath(inText path: String) {
        guard phase == .ready, let entry else { return }
        guard let machine = entry.machine else { onOpenFile?(path); return }
        if let file = listedDocuments.first(where: { $0.doc.path == path && DocBrowse.machine(ofID: $0.id) == machine }) { showDocument(file.id) }
    }

    /// Whether the file is on this machine's disk.
    public func isLocal(_ file: DocumentRef) -> Bool { DocBrowse.machine(ofID: file.id) == nil }

    /// A file's line in the view, led by its machine's name when it is not this Mac's: the header shows no machine there, and the same path can
    /// name a file on both.
    public func documentLine(_ file: DocumentRef, _ line: String) -> String {
        DocBrowse.machine(ofID: file.id).map { FarRules.label(of: $0, in: machines) + " \u{00B7} " + line } ?? line
    }

    /// Whether "Open in editor" is offered: a text file of this Mac, with an Editor to open it.
    public func canOpenInEditor(_ file: DocumentRef) -> Bool {
        onOpenFile != nil && isLocal(file) && !file.path.isEmpty && !["html", "image"].contains(DocBrowse.kind(of: file))
    }

    public func canOpenAlone(_ file: DocumentRef) -> Bool {
        onOpenExternal != nil && isLocal(file) && !file.path.isEmpty && ["html", "image"].contains(DocBrowse.kind(of: file))
    }

    public func openInEditor() {
        guard let file = currentDocument?.doc, canOpenInEditor(file) else { return }
        onOpenFile?(file.path)
    }

    /// An HTML page or a picture, by the system's door (which the app checks).
    public func openAlone() {
        guard let file = currentDocument?.doc, canOpenAlone(file) else { return }
        onOpenExternal?(file.path, DocBrowse.kind(of: file) == "html" ? .html : .image)
    }

    public func copyDocumentPath() {
        guard let path = currentDocument?.doc.path, !path.isEmpty else { return }
        documentController.copyText(toPasteboard: path)
    }

    /// "Message about this file" is offered where the bar can take the pointer: not yet for another machine's conversation.
    public var canMessageAboutDocument: Bool { bar != nil && farMachine == nil }

    /// The page's "Message about this file": the message bar gets a pointer to the file, with the passage selected in it and its section.
    public func messageAboutDocument() {
        guard canMessageAboutDocument, let bar, let file = currentDocument?.doc else { return }
        var passage = "", section = ""
        if documentContent == .markdown {
            let selection = documentController.selectedRange
            if selection.length > 0 {
                passage = documentController.copyText(selection).trimmingCharacters(in: .whitespacesAndNewlines)
                if !passage.isEmpty { section = documentHeadings.last { $0.offset <= selection.location }?.words ?? "" }
            }
        }
        let name = DocFiles.displayName(file)
        let onMachine = DocBrowse.onMachine(file: DocBrowse.machine(ofID: file.id), session: entry?.machine, machines: machines)
        let pointer = { (part: String) in DocBrowse.filePointer(dir: file.dir, name: name, onMachine: onMachine, section: section, passage: part) }
        bar.point(DraftTarget(title: "Comment on \(name) to \(bar.name)", pointer: pointer(passage), passage: BarPointer.clip(passage, 100), bare: pointer("")))
    }

    // MARK: Files > Folder

    /// The folder follows the file on screen: one opened from anywhere but the folder's own list shows its folder.
    public func followDocument() {
        guard documentSource != nil else { return }
        let file = currentDocument?.doc
        if folderView.followed != file?.id {
            folderView.followed = file?.id
            let there = DocBrowse.folder(of: file?.path ?? "")
            let onMachine = file.flatMap { DocBrowse.machine(ofID: $0.id) }
            if onMachine != folderView.machine {
                folderView.machine = onMachine
                folderView.path = ""; folderView.listing = nil; folderView.error = ""; folderView.back = ""
                // A pin write answers with one machine's pins only, so the list is read again for the other machine.
                folderView.pinsLoaded = false; folderView.pinsError = ""
            }
            if !there.isEmpty, there != folderView.path {
                folderView.path = there; folderView.listing = nil
                clearFolderSearch()
                loadFolder()
            }
        }
        if folderView.path.isEmpty { folderView.path = DocBrowse.folder(of: file?.path ?? "") }
        if !folderView.path.isEmpty, folderView.listing == nil, !folderView.loading, folderView.error.isEmpty { loadFolder() }
        if !folderView.pinsLoaded, !folderView.pinsLoading, folderView.pinsError.isEmpty { loadPins() }
    }

    private func loadFolder() {
        guard let source = documentSource, !folderView.path.isEmpty else { return }
        documentWork.folderRequest += 1
        let request = documentWork.folderRequest, path = folderView.path, machine = folderView.machine
        folderView.loading = true; folderView.error = ""
        Task { [weak self] in
            let answer: Result<FolderListing, Error>
            do { answer = .success(try await source.list(path: path, machine: machine)) } catch { answer = .failure(error) }
            guard let self, self.documentWork.folderRequest == request else { return }
            self.folderView.loading = false
            switch answer {
            case .success(let listing): self.folderView.listing = listing; self.folderView.path = listing.path
            case .failure(let error): self.folderView.listing = nil; self.folderView.error = Self.words(error, else: "The folder could not be read.")
            }
        }
    }

    static func words(_ error: Error, else fallback: String) -> String {
        if let refusal = error as? DocumentRefusal, !refusal.message.isEmpty { return refusal.message }
        if let write = error as? ReaderWriteError {
            if case .rejected(_, _, let message) = write, !message.isEmpty { return message }
            return write.plain
        }
        return fallback
    }

    public func browse(to path: String) {
        folderView.back = folderView.listing?.path ?? folderView.back
        folderView.path = path; folderView.listing = nil
        loadFolder()
        // Words still typed (the search was widened to the folder above) are looked for in the new folder.
        if DocBrowse.findInput(folderView.query).run { searchFolder(after: 0) }
    }

    /// Where "Back to" leads from a folder that could not be read: the folder the person came from, else the open file's own; nil when that is this one.
    public var folderWayBack: String? {
        let file = currentDocument?.doc
        let sameMachine = file.flatMap { DocBrowse.machine(ofID: $0.id) } == folderView.machine
        let home = sameMachine ? DocBrowse.folder(of: file?.path ?? "") : ""
        return [folderView.back, home].first { !$0.isEmpty && $0 != folderView.path }
    }

    /// The header's button: reads the folder and the pins again.
    public func readFolderAgain() {
        folderView.listing = nil
        loadFolder()
        loadPins()
    }

    /// The machine whose folders the panel shows; changing it starts at that machine's home.
    public func showFolders(of machine: String?) {
        guard folderView.machine != machine else { return }
        folderView.machine = machine
        folderView.path = "~"; folderView.listing = nil; folderView.error = ""; folderView.back = ""
        clearFolderSearch()
        folderView.pinsLoaded = false
        loadFolder()
        loadPins()
    }

    /// A file of the folder: the reader checks it and gives it an id, and it opens like any file of the conversation, the folder staying where it is.
    public func openFolderFile(_ path: String) {
        guard let source = documentSource else { return }
        let machine = folderView.machine
        documentWork.openRequest += 1
        let request = documentWork.openRequest
        Task { [weak self] in
            let answer: Result<DocumentRef, Error>
            do { answer = .success(try await source.openFile(path: path, machine: machine)) } catch { answer = .failure(error) }
            guard let self, self.documentWork.openRequest == request else { return }
            switch answer {
            case .success(let file):
                self.openedHere.removeAll { $0.id == file.id }
                self.openedHere.append(file)
                self.folderView.followed = file.id
                self.folderView.error = ""
                self.rebuildDocumentList()
                self.showDocument(file.id)
            case .failure(let error):
                self.folderView.error = Self.words(error, else: "The file could not be opened.")
            }
        }
    }

    // MARK: The folder's search

    public func typeInFolderSearch(_ typed: String) {
        guard folderView.query != typed else { return }
        folderView.query = typed
        searchFolder(after: documentWork.findPause)
    }

    public func clearFolderSearch() {
        documentWork.findRequest += 1
        documentWork.findTask?.cancel()
        folderView.query = ""; folderView.searching = false; folderView.found = nil; folderView.searchError = ""
    }

    private func searchFolder(after pause: UInt64) {
        documentWork.findRequest += 1
        documentWork.findTask?.cancel()
        let typed = DocBrowse.findInput(folderView.query)
        folderView.searchError = ""; folderView.searching = typed.run
        if typed.text.isEmpty { folderView.found = nil }
        guard typed.run, let source = documentSource else { return }
        let request = documentWork.findRequest
        documentWork.findTask = Task { [weak self] in
            if pause > 0 { try? await Task.sleep(nanoseconds: pause) }
            guard !Task.isCancelled, let self, self.documentWork.findRequest == request else { return }
            let path = self.folderView.listing?.path ?? self.folderView.path, machine = self.folderView.machine
            guard !path.isEmpty else { self.folderView.searching = false; return }
            let answer: Result<FolderSearch, Error>
            do { answer = .success(try await source.find(path: path, query: typed.text, machine: machine)) } catch { answer = .failure(error) }
            guard self.documentWork.findRequest == request else { return }
            self.folderView.searching = false
            switch answer {
            case .success(let found): self.folderView.found = found
            case .failure(let error): self.folderView.found = nil; self.folderView.searchError = Self.words(error, else: "The search did not finish.")
            }
        }
    }

    /// The search's answer for the folder on screen.
    public var folderMatches: FolderSearch? {
        guard let found = folderView.found, found.path == (folderView.listing?.path ?? folderView.path) else { return nil }
        return found
    }

    /// A match: a folder is gone into; a file opens with its own folder on screen.
    public func openMatch(_ match: FolderMatch) {
        clearFolderSearch()
        if match.kind == "dir" { browse(to: match.path); return }
        folderView.back = folderView.listing?.path ?? folderView.back
        folderView.path = DocBrowse.parent(of: match.path); folderView.listing = nil
        // The match's folder is read at once; the file opens when the reader has checked it.
        loadFolder()
        openFolderFile(match.path)
    }

    public func openFirstMatch() {
        if let first = folderMatches?.results.first { openMatch(first) }
    }

    // MARK: Pinned folders

    public var pinnedHere: [FolderPin] { folderView.pins.pins.filter { $0.machine == folderView.machine } }

    /// Pinning is a write: it needs the reader's writer, which a launch with writes off and a Watch column do not have.
    public var canPin: Bool { writer != nil }
    /// Why the pin buttons are off.
    public var pinOffWords: String { hasPicker ? ReaderWriteError.writesOff.plain : "Pin folders from the Reader column." }

    public func loadPins() {
        guard let source = documentSource else { return }
        documentWork.pinsRequest += 1
        let request = documentWork.pinsRequest
        folderView.pinsLoading = true; folderView.pinsError = ""
        Task { [weak self] in
            let answer: Result<FolderPins, Error>
            do { answer = .success(try await source.pins()) } catch { answer = .failure(error) }
            guard let self, self.documentWork.pinsRequest == request else { return }
            self.folderView.pinsLoading = false
            switch answer {
            case .success(let pins): self.folderView.pins = pins; self.folderView.pinsLoaded = true
            case .failure(let error): self.folderView.pinsError = Self.words(error, else: "The pinned folders could not be read.")
            }
        }
    }

    /// Pins or unpins a folder. A write: it follows the writes setting.
    public func changePin(add: Bool, path: String) {
        guard !folderView.pinsBusy else { return }
        folderView.pinsError = ""
        guard let writer else { folderView.pinsError = ReaderWriteError.writesOff.plain; return }
        let request = DocumentRequest.changePin(add: add, path: path, machine: folderView.machine)
        folderView.pinsBusy = true
        documentWork.pinsRequest += 1
        folderView.pinsLoading = false
        Task { [weak self] in
            let answer: Result<FolderPins, Error>
            do {
                let reply = try await writer.post(request.route, json: request.body ?? [:], maxBytes: 4096, timeout: nil)
                answer = .success(try DocumentReplies.pins(reply.body))
            } catch { answer = .failure(error) }
            guard let self else { return }
            self.folderView.pinsBusy = false
            switch answer {
            case .success(let pins): self.folderView.pins = pins; self.folderView.pinsLoaded = true
            case .failure(let error): self.folderView.pinsError = Self.words(error, else: "The pin could not be changed.")
            }
        }
    }

    public func setPinsFolded(_ folded: Bool) {
        documentsChoice.change { $0.pinsFolded = folded }
    }
}
