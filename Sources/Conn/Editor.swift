// The plain text and markdown editor (decision B4): open, edit, save, and browse a folder. Not a code editor: no language
// services, no project state, just files. Documents are ConnCore.TextFile; this file owns the open-document list, the opened
// folder, the panels and the NSTextView. The Explorer's tree and table are in Explorer.swift. A markdown file is drawn
// (rendered, with a list of contents) by MarkdownViewBox and MarkdownViews.swift, a CSV or TSV file as a table by CSVGridView and CSVViews.swift,
// and either is shown as text by the NSTextView on request.
import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import ConnCore

extension TextFile: Identifiable { public var id: ObjectIdentifier { ObjectIdentifier(self) } }

/// Where the keyboard goes after a file is opened.
enum OpenFocus { case editor, explorer }

/// How a file is drawn when it is not shown as its text: markdown as a page with a list of contents, CSV and TSV as a table.
enum RenderedKind { case markdown, table }

/// The answer to "Save changes to X?" (the buttons Save, Cancel and Don't Save).
enum SaveChoice { case save, cancel, discard }

/// A request to the tab strip to bring one tab into view; `token` makes asking twice for the same tab a new request.
struct TabReveal: Equatable {
    let id: ObjectIdentifier
    let token: Int
}

@MainActor
final class EditorModel: ObservableObject {
    @Published var docs: [TextFile] = []
    @Published var selectedID: ObjectIdentifier? { didSet { if selectedID != oldValue { followActiveTab() } } }
    /// The pinned tabs (README "Editor tabs"): always the first ones in `docs`, kept by the three Close All actions, never a preview tab, remembered with the open files.
    @Published private(set) var pinnedIDs: Set<ObjectIdentifier> = []
    /// Set when a tab moved (a pin, a move): the tab strip scrolls that tab into view.
    @Published private(set) var reveal: TabReveal?
    @Published var wrapLines = true
    @Published var fontSize: CGFloat = 13
    @Published var alert: String?
    /// The opened folder (one per window). Open tabs stay open when it changes.
    @Published private(set) var folder: FolderModel?
    /// Folders opened before, newest first.
    @Published private(set) var recentFolders: [String] = []
    /// Paths of documents with unsaved changes, for the dots in the Explorer.
    @Published private(set) var dirtyPaths: Set<String> = []
    /// True while the Explorer's table has the keyboard (the copy-path keys then act on its selected row).
    @Published var explorerFocused = false
    /// The Go to File panel, while it is up.
    @Published var quickOpen: QuickOpenModel?
    /// Counts up to ask the Explorer's table for the keyboard.
    @Published private(set) var explorerFocusToken = 0
    /// Tree options, remembered across launches.
    @Published var showHiddenFiles: Bool { didSet { folder?.setShowHidden(showHiddenFiles); defaults.set(showHiddenFiles, forKey: Keys.showHidden) } }
    @Published var compactFolders: Bool { didSet { folder?.setCompact(compactFolders); defaults.set(compactFolders, forKey: Keys.compact) } }
    @Published var followActiveFile: Bool { didSet { defaults.set(followActiveFile, forKey: Keys.follow); if followActiveFile { followActiveTab() } } }
    /// Markdown, CSV and TSV files shown as their text. Such a file opens rendered; the choice is per tab and lasts until the tab closes.
    @Published private(set) var sourceViewDocs: Set<ObjectIdentifier> = []
    /// The list of headings beside a rendered markdown file (where the window is wide enough), remembered across launches.
    @Published var markdownContentsShown: Bool { didSet { defaults.set(markdownContentsShown, forKey: Keys.markdownContents) } }
    /// The list of headings as a popover from the Contents button (where the column is too narrow for it beside the page).
    @Published var markdownContentsPopover = false

    /// Where Copy Path writes. A check points it at a private pasteboard so it never replaces the person's clipboard.
    var pasteboard: NSPasteboard = .general
    /// One line and an optional second line of text shown briefly at the bottom of the window (set by the app model).
    var toast: (String, String?) -> Void = { _, _ in }
    /// Asks the window to show the Explorer (set by the app model, which owns whether it is visible).
    var showExplorer: () -> Void = {}
    /// What a tab with unsaved edits is asked when it is about to be closed (one tab, or one of several by a Close All action). A check puts its own answer here, because a real alert waits for a click.
    var askToSave: (TextFile) -> SaveChoice = EditorModel.askWithAlert
    weak var activeTextView: NSTextView?

    enum Keys {
        static let openFiles = "conn.openFiles"
        static let pinnedFiles = "conn.openFiles.pinned"   // the paths of the pinned tabs among them
        static let folder = "conn.explorer.folder"
        static let expanded = "conn.explorer.expanded"   // [folder path: [expanded paths]]
        static let recent = "conn.explorer.recentFolders"
        static let showHidden = "conn.explorer.showHidden"
        static let compact = "conn.explorer.compact"
        static let follow = "conn.explorer.followActiveFile"
        static let markdownContents = "conn.editor.markdownContents"
    }

    private let defaults: UserDefaults
    private var diskTimer: Timer?
    private var docSinks: [ObjectIdentifier: AnyCancellable] = [:]
    private var focusEditorOnAppear = true
    /// A request from outside (the `conn` command, a drop, Open With) arrived before the last session was restored: it wins.
    private var outsideFolderRequested = false
    private var outsideOpened = false
    /// The remembered open files are written back only after they were read: a request from outside that arrives first must not
    /// replace the list with its own file before the session is restored.
    private var sessionRestored = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showHiddenFiles = defaults.object(forKey: Keys.showHidden) as? Bool ?? false
        compactFolders = defaults.object(forKey: Keys.compact) as? Bool ?? true
        followActiveFile = defaults.object(forKey: Keys.follow) as? Bool ?? true
        markdownContentsShown = defaults.object(forKey: Keys.markdownContents) as? Bool ?? true
        recentFolders = defaults.stringArray(forKey: Keys.recent) ?? []
        diskTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.docs.forEach { $0.checkDisk() } }
        }
    }

    /// Draws the markdown file on screen. Made when a rendered file is first shown, so an Editor with none never starts WebKit.
    var markdown: MarkdownViewBox {
        if let box = markdownBox { return box }
        let box = MarkdownViewBox()
        box.onOpenFile = { [weak self] url, fragment in self?.openLinked(url, fragment: fragment) }
        box.onNotice = { [weak self] title, detail in self?.toast(title, detail) }
        box.onProcessLost = { [weak self] in if let d = self?.current, self?.isRendered(d, as: .markdown) == true { self?.markdown.show(d) } }
        markdownBox = box
        return box
    }
    /// The markdown view, if one was ever made (closing a tab never makes one).
    private var markdownBox: MarkdownViewBox?
    /// What the table view keeps for each CSV or TSV tab that was shown as a table (the table, the column widths, the selection, the place), until the tab goes.
    private var tableModels: [ObjectIdentifier: CSVViewModel] = [:]

    /// The table view's state for `d`, made when the tab is first drawn as a table.
    func table(for d: TextFile) -> CSVViewModel {
        if let t = tableModels[d.id] { return t }
        let t = CSVViewModel()
        t.onNotice = { [weak self] title, detail in self?.toast(title, detail) }
        // A tab that has just been closed can still be drawn once more: that draw gets a model of its own that nothing keeps.
        if docs.contains(where: { $0.id == d.id }) { tableModels[d.id] = t }
        return t
    }
    /// The table view's state for `d` if it has one (looking never makes one).
    func existingTable(for d: TextFile) -> CSVViewModel? { tableModels[d.id] }
    /// Where the Source view should land when it next appears (the line the rendered page was at), by document.
    private var sourceLineRequests: [ObjectIdentifier: Int] = [:]

    var current: TextFile? { docs.first { $0.id == selectedID } }
    var dirtyDocs: [TextFile] { docs.filter { $0.isDirty } }

    // MARK: Session

    /// Brings back the last folder and open files. A folder asked for from outside before this ran wins over the remembered one;
    /// the remembered files stay, behind the one that was asked for.
    func restoreSession() {
        if !outsideFolderRequested, let p = defaults.string(forKey: Keys.folder) {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue { _ = openFolder(URL(fileURLWithPath: p), focus: nil, remember: false, quiet: true, showsExplorer: false) }
        }
        for p in defaults.stringArray(forKey: Keys.openFiles) ?? [] { open(URL(fileURLWithPath: p), quiet: true, select: false) }
        restorePins()
        sessionRestored = true
        if selectedID == nil { selectedID = docs.last?.id }
        persistFiles()
    }

    private func persistFiles() {
        guard sessionRestored else { return }
        defaults.set(docs.compactMap { $0.url?.path }, forKey: Keys.openFiles)
        defaults.set(docs.filter { pinnedIDs.contains($0.id) }.compactMap { $0.url?.path }, forKey: Keys.pinnedFiles)
    }

    /// The tabs that were pinned when Conn last quit are pinned again, at the front where a pinned tab belongs. A pin for a file that is no longer there is simply not found.
    private func restorePins() {
        let paths = Set(defaults.stringArray(forKey: Keys.pinnedFiles) ?? [])
        guard !paths.isEmpty else { return }
        let ids = Set(docs.filter { d in d.url.map { paths.contains($0.path) } ?? false }.map(\.id))
        apply(TabOrder(ids: docs.map(\.id), pinned: ids))
    }

    private func persistFolder() {
        guard let f = folder else { defaults.removeObject(forKey: Keys.folder); return }
        defaults.set(f.root.path, forKey: Keys.folder)
        var all = defaults.dictionary(forKey: Keys.expanded) as? [String: [String]] ?? [:]
        all[f.root.path] = f.expanded
        if all.count > 30 { for k in all.keys.sorted().prefix(all.count - 30) where k != f.root.path { all[k] = nil } }
        defaults.set(all, forKey: Keys.expanded)
    }

    // MARK: Folder

    /// Opens `url` as the Explorer's folder. `focus`: where the keyboard goes (nil leaves it). `showsExplorer`: whether a hidden Explorer is shown for it (a folder the person asked for shows it;
    /// the folder brought back at launch does not, or an Explorer collapsed with its button would be back at every start). False, with an alert, when it cannot be read.
    @discardableResult
    func openFolder(_ url: URL, focus: OpenFocus? = .explorer, remember: Bool = true, quiet: Bool = false, showsExplorer: Bool = true) -> Bool {
        let saved = (defaults.dictionary(forKey: Keys.expanded) as? [String: [String]])?[url.resolvingSymlinksInPath().path] ?? []
        let model = FolderModel(root: url, expanded: Set(saved), showHidden: showHiddenFiles, compact: compactFolders)
        guard model.isReadable else {
            if !quiet { alert = "Conn cannot read the folder “\(url.lastPathComponent)”. If macOS asked for access to it, allow it in System Settings, Privacy & Security, Files and Folders." }
            return false
        }
        folder?.stop()
        model.onChange = { [weak self] in self?.persistFolder() }
        model.start()
        folder = model
        if remember {
            recentFolders = RecentFolders.adding(model.root.path, to: recentFolders)
            defaults.set(recentFolders, forKey: Keys.recent)
        }
        persistFolder()
        if showsExplorer { showExplorer() }
        followActiveTab()
        if focus == .explorer { focusExplorer() }
        return true
    }

    func closeFolder() {
        folder?.stop()
        folder = nil
        explorerFocused = false
        persistFolder()
    }

    /// Open Folder… (Shift+Cmd+O): a panel that picks folders only.
    func showOpenFolderPanel(startingIn dir: String? = nil) {
        let panel = NSOpenPanel()
        startDirectory(panel, dir)
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose a folder to browse in the Editor"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openFromOutside([url])
    }

    private func startDirectory(_ panel: NSOpenPanel, _ dir: String?) {
        if let d = dir, !d.isEmpty, FileManager.default.fileExists(atPath: d) { panel.directoryURL = URL(fileURLWithPath: d) }
    }

    /// The one way anything outside the editor asks it to open paths: the `conn` command, Finder's Open With and a drop on the Dock
    /// icon, a drop on the window, Open… and Open Recent. The first folder becomes the Explorer's folder, files open as tabs
    /// (kept, not previews: the person named them), and nothing unsaved is ever touched.
    @discardableResult
    func openFromOutside(_ urls: [URL]) -> OpenRequest {
        let req = OpenRequest(urls: urls)
        if let f = req.folder { outsideFolderRequested = true; _ = openFolder(f, focus: .explorer) }
        for file in req.files { outsideOpened = true; open(file, focus: req.folder == nil ? .editor : .explorer) }
        if !req.skipped.isEmpty {
            let names = req.skipped.prefix(3).map { "“\($0.lastPathComponent)”" }.joined(separator: ", ")
            alert = "Conn could not open \(names)\(req.skipped.count > 3 ? " and \(req.skipped.count - 3) more" : ""): not found, or not a file or folder it can show."
        }
        if req.ignoredFolders > 0, let f = req.folder {
            toast("Opened \(f.lastPathComponent)", "Ignored \(req.ignoredFolders) more folder\(req.ignoredFolders == 1 ? "" : "s"): a window shows one folder")
        }
        return req
    }

    // MARK: Documents

    func newDocument() {
        let d = TextFile()
        track(d)
        docs.append(d)
        selectedID = d.id
    }

    // MARK: New markdown file

    /// Where a new file starts by default: the folder of the Explorer's selected row (a file's own folder, so with the Explorer following the open file a new note lands beside
    /// it), else the opened folder. nil with no folder open.
    var newFileDirectory: URL? {
        guard let f = folder else { return nil }
        guard let id = f.selection, let row = f.row(id) else { return f.root }
        let url = f.url(for: id)
        return row.kind == .file ? url.deletingLastPathComponent() : url
    }

    /// The panel New Markdown File… shows. It starts in `dir`, else `newFileDirectory`, else `fallback` (the selected agent's working directory), offers the first free
    /// "Untitled.md" there, and takes markdown names only; a name typed without an extension gets `.md`.
    func newMarkdownPanel(in dir: URL? = nil, fallback: String? = nil) -> NSSavePanel {
        func isFolder(_ u: URL) -> Bool { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: u.path, isDirectory: &d) && d.boolValue }
        let start = [dir, newFileDirectory, fallback.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }].compactMap { $0 }.first(where: isFolder)
        let panel = NSSavePanel()
        if let s = start { panel.directoryURL = s }
        panel.nameFieldStringValue = start.map { NewMarkdownFile.suggestedName(in: $0) } ?? "\(NewMarkdownFile.defaultStem).\(NewMarkdownFile.defaultExtension)"
        if let t = UTType("net.daringfireball.markdown") ?? UTType(filenameExtension: NewMarkdownFile.defaultExtension) { panel.allowedContentTypes = [t] }
        panel.allowsOtherFileTypes = false
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.canSelectHiddenExtension = false
        panel.message = "Name the new markdown file. It is made empty and opens in the Editor, ready to type in."
        panel.prompt = "Create"
        return panel
    }

    /// New Markdown File… (Opt+Cmd+N, the Explorer's button and menus, the empty Editor): asks for a name and a place in a panel, then `createMarkdownFile`.
    func showNewMarkdownPanel(in dir: URL? = nil, startingIn fallback: String? = nil) {
        let panel = newMarkdownPanel(in: dir, fallback: fallback)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        createMarkdownFile(at: url)
    }

    /// Makes the empty markdown file `typed` names (`.md` added when the name has no markdown extension) and opens it in a tab, kept (not a preview), as its text and with the keyboard
    /// in it: an empty page drawn as markdown would show nothing to type into. The Explorer shows the new row and selects it. A file already there is opened as it is, never replaced.
    @discardableResult
    func createMarkdownFile(at typed: URL) -> TextFile? {
        do {
            switch try NewMarkdownFile.create(at: typed) {
            case .created(let url):
                guard let d = open(url, preview: false, focus: .editor) else { return nil }
                setRendered(false, for: d)
                if let f = folder, f.tree.relativePath(of: url) != nil { f.refreshFromDisk { [weak f] in _ = f?.reveal(url) } }
                // The text view is made by SwiftUI a moment from now. Ask once more, for whichever one is there then, so one that was made late or made twice still ends with the keyboard;
                // not when the new file is no longer the open one or the person has already moved to the Explorer.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak d] in
                    if let self = self, let d = d, self.current === d, !self.explorerFocused { self.focusEditor() }
                }
                return d
            case .existed(let url):
                toast("\(url.lastPathComponent) was already there", "Opened as it is; nothing was replaced")
                return open(url, preview: false, focus: .editor)
            }
        } catch {
            alert = "\(error)"
            return nil
        }
    }

    /// Open… (Cmd+O): files and folders in one panel. `startingIn`: where the panel opens (the selected agent's working directory).
    func showOpenPanel(startingIn dir: String? = nil) {
        let panel = NSOpenPanel()
        startDirectory(panel, dir)
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.message = "Open files, or a folder to browse"
        guard panel.runModal() == .OK else { return }
        openFromOutside(panel.urls)
    }

    /// `preview`: a preview tab, replaced by the next preview and kept by the first edit. `focus`: where the keyboard goes.
    /// `select: false` is for restoring a session.
    @discardableResult
    func open(_ url: URL, quiet: Bool = false, preview: Bool = false, focus: OpenFocus = .editor, select: Bool = true) -> TextFile? {
        if let existing = docs.first(where: { $0.url?.standardizedFileURL == url.standardizedFileURL }) {
            // The tab read the file when it was first opened, and the file may have changed since (an agent saved it): opening it again shows what is on disk now, unless the tab has unsaved edits.
            // Every way in (the Explorer, Open With, a drop, `conn`, a link, Open Recent) comes here, so this is the one place.
            existing.refreshFromDisk()
            if !preview { existing.isPreview = false }
            guard select else { return existing }
            let already = selectedID == existing.id
            focusEditorOnAppear = focus == .editor
            selectedID = existing.id
            if already { followActiveTab(); if focus == .editor { DispatchQueue.main.async { [weak self] in self?.focusEditor() } } }
            return existing
        }
        do {
            let d = try TextFile.open(url)
            d.isPreview = preview
            track(d)
            if preview, case .replace(let i) = PreviewSlot.place(previewFlags: docs.map(\.isPreview)) {
                docSinks[docs[i].id] = nil
                releaseMarkdown(docs[i])
                docs[i] = d
            } else {
                docs.append(d)
            }
            if select { focusEditorOnAppear = focus == .editor; selectedID = d.id }
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            persistFiles()
            refreshDirty()
            return d
        } catch {
            if !quiet { alert = "\(error)" }
            return nil
        }
    }

    func save(_ d: TextFile) {
        if d.url == nil { saveAs(d); return }
        do { try d.save() } catch TextFileError.changedOnDisk {
            let a = NSAlert()
            a.messageText = "\(d.title) changed on disk"
            a.informativeText = "Another program saved a newer version after you opened it. Overwriting loses those changes."
            a.addButton(withTitle: "Cancel"); a.addButton(withTitle: "Overwrite"); a.addButton(withTitle: "Reload from Disk")
            switch a.runModal() {
            case .alertSecondButtonReturn: do { try d.save(overwrite: true) } catch { alert = "\(error)" }
            case .alertThirdButtonReturn: do { try d.reloadFromDisk() } catch { alert = "\(error)" }
            default: break
            }
        } catch { alert = "\(error)" }
        persistFiles()
    }

    func saveAs(_ d: TextFile) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = d.title
        panel.message = "Save as a text or markdown file"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try d.saveAs(url); NSDocumentController.shared.noteNewRecentDocumentURL(url) } catch { alert = "\(error)" }
        persistFiles()
    }

    /// The question a tab with unsaved edits is asked before it goes: Save, Cancel or Don't Save. True when the tab may go (nothing unsaved, saved, or given up); false on Cancel
    /// or when the save did not happen. Every way of closing a tab asks it here, so a Close All action is as careful as a single close.
    private func settleUnsavedEdits(of d: TextFile) -> Bool {
        guard d.isDirty else { return true }
        switch askToSave(d) {
        case .save:
            save(d)
            return !d.isDirty
        case .cancel: return false
        case .discard: return true
        }
    }

    private static func askWithAlert(_ d: TextFile) -> SaveChoice {
        let a = NSAlert()
        a.messageText = "Save changes to \(d.title)?"
        a.informativeText = "Your changes are lost if you don't save them."
        a.addButton(withTitle: "Save"); a.addButton(withTitle: "Cancel"); a.addButton(withTitle: "Don't Save")
        switch a.runModal() {
        case .alertFirstButtonReturn: return .save
        case .alertSecondButtonReturn: return .cancel
        default: return .discard
        }
    }

    /// What a tab that is going away lets go of: its change watcher, what the markdown view kept for it, its pin.
    private func forget(_ d: TextFile) {
        docSinks[d.id] = nil
        releaseMarkdown(d)
        pinnedIDs.remove(d.id)
    }

    /// Returns false if the user cancelled.
    @discardableResult
    func close(_ d: TextFile) -> Bool {
        guard settleUnsavedEdits(of: d) else { return false }
        if let i = docs.firstIndex(where: { $0.id == d.id }) {
            forget(docs[i])
            docs.remove(at: i)
            if selectedID == d.id { focusEditorOnAppear = true; selectedID = docs.indices.contains(i) ? docs[i].id : docs.last?.id }
        }
        persistFiles()
        refreshDirty()
        return true
    }

    /// For the quit prompt: true if it is fine to quit.
    func confirmQuit() -> Bool {
        for d in dirtyDocs { selectedID = d.id; if !close(d) { return false } }
        return true
    }

    func reload(_ d: TextFile) { do { try d.reloadFromDisk() } catch { alert = "\(error)" } }

    /// Shift+Cmd+] and Shift+Cmd+[.
    func cycleTab(_ delta: Int) {
        guard docs.count > 1, let i = docs.firstIndex(where: { $0.id == selectedID }) else { return }
        focusEditorOnAppear = true
        selectedID = docs[(i + delta + docs.count) % docs.count].id
    }

    /// Keep a preview tab: the same as a double click on it.
    func keepOpen(_ d: TextFile) { d.isPreview = false }

    // MARK: Tab actions: close all, pin, move

    /// The open tabs as the plain rule sees them (ConnCore `TabOrder`: the order, the pins, what a close action closes).
    private var tabOrder: TabOrder<ObjectIdentifier> { TabOrder(ids: docs.map(\.id), pinned: pinnedIDs) }

    func isPinned(_ d: TextFile) -> Bool { pinnedIDs.contains(d.id) }
    var currentIsPinned: Bool { current.map(isPinned) ?? false }
    /// The last pinned tab, after which the strip draws its divider.
    var lastPinnedID: ObjectIdentifier? { docs.last(where: { pinnedIDs.contains($0.id) })?.id }
    var hasUnpinnedTabs: Bool { docs.contains { !pinnedIDs.contains($0.id) } }

    /// Puts `docs` in the order of `order` and takes its pins.
    private func apply(_ order: TabOrder<ObjectIdentifier>) {
        let byID = Dictionary(uniqueKeysWithValues: docs.map { ($0.id, $0) })
        docs = order.ids.compactMap { byID[$0] }
        pinnedIDs = order.pinned
    }

    private var revealCount = 0
    private func revealTab(_ d: TextFile) {
        revealCount += 1
        reveal = TabReveal(id: d.id, token: revealCount)
    }

    /// Pins a tab: it goes to the end of the pinned block at the left of the strip, the three Close All actions keep it, and it is never the preview tab (pinning a preview tab keeps it).
    func pin(_ d: TextFile) {
        guard docs.contains(where: { $0.id == d.id }), !isPinned(d) else { return }
        var order = tabOrder
        order.pin(d.id)
        d.isPreview = false
        apply(order)
        revealTab(d)
        persistFiles()
    }

    /// Unpins a tab: it goes to the front of the other tabs, right after the pinned block.
    func unpin(_ d: TextFile) {
        guard isPinned(d) else { return }
        var order = tabOrder
        order.unpin(d.id)
        apply(order)
        revealTab(d)
        persistFiles()
    }

    func togglePin(_ d: TextFile) { if isPinned(d) { unpin(d) } else { pin(d) } }

    func canMove(_ d: TextFile, _ step: TabStep) -> Bool { tabOrder.canMove(d.id, step) }

    /// Moves a tab one place left or right, among the tabs of its own kind (a pinned tab stays among the pinned ones, any other among the others). False when it has no place that way.
    @discardableResult
    func move(_ d: TextFile, _ step: TabStep) -> Bool {
        var order = tabOrder
        guard order.move(d.id, step) else { return false }
        apply(order)
        revealTab(d)
        persistFiles()
        return true
    }

    /// Whether Close All (or to the left, or to the right) of `d` has any tab to close: the pinned ones are never closed.
    func canClose(_ scope: TabCloseScope, around d: TextFile) -> Bool { !tabOrder.closing(scope, around: d.id).isEmpty }

    /// Close All, Close All to the Left, Close All to the Right of the tab `d` was acted on: every tab on that side except the pinned ones. A tab with unsaved edits is asked about as a single close asks
    /// (Save, Cancel, Don't Save), one at a time with the tab on screen; Cancel on any of them (or a save that did not happen) stops the whole action and every tab stays open. False then.
    @discardableResult
    func closeTabs(_ scope: TabCloseScope, around d: TextFile) -> Bool {
        let order = tabOrder
        let targets = order.closing(scope, around: d.id)
        guard !targets.isEmpty else { return true }
        let before = selectedID
        let byID = Dictionary(uniqueKeysWithValues: docs.map { ($0.id, $0) })
        for id in targets {
            guard let t = byID[id], t.isDirty else { continue }
            selectedID = t.id
            guard settleUnsavedEdits(of: t) else { selectedID = before; return false }
        }
        let next = order.selection(afterClosing: targets, selected: before, acted: d.id)
        for id in targets { if let t = byID[id] { forget(t) } }
        let gone = Set(targets)
        docs.removeAll { gone.contains($0.id) }
        if selectedID != next { focusEditorOnAppear = true; selectedID = next }
        persistFiles()
        refreshDirty()
        return true
    }

    // MARK: Markdown view

    /// What a file can be drawn as besides its text: a markdown file as a page, a CSV or TSV file as a table; nil for any other file, and for one that is not text at all.
    func renderedKind(of d: TextFile) -> RenderedKind? {
        guard d.kind != .binary else { return nil }
        if d.isMarkdown { return .markdown }
        return d.tableDelimiter != nil ? .table : nil
    }
    /// A markdown file is drawn as formatted text with a list of contents, and a CSV or TSV file as a table, unless this tab was switched to its text.
    func isRendered(_ d: TextFile) -> Bool { renderedKind(of: d) != nil && !sourceViewDocs.contains(d.id) }
    func isRendered(_ d: TextFile, as kind: RenderedKind) -> Bool { renderedKind(of: d) == kind && !sourceViewDocs.contains(d.id) }
    var currentIsMarkdown: Bool { current.map { renderedKind(of: $0) == .markdown } ?? false }
    var currentHasRenderedView: Bool { current.map { renderedKind(of: $0) != nil } ?? false }
    var currentIsRendered: Bool { current.map(isRendered) ?? false }
    var currentIsMarkdownRendered: Bool { current.map { isRendered($0, as: .markdown) } ?? false }
    var currentIsTableRendered: Bool { current.map { isRendered($0, as: .table) } ?? false }
    var currentIsTable: Bool { current.map { renderedKind(of: $0) == .table } ?? false }

    /// Cmd+F on a table: the table has no search of its own yet, so the key says where the file can be searched.
    func noteTableHasNoFind() { toast("Find searches the text", "Switch to Text (Shift+Cmd+V) to search this file") }

    /// Switches a tab between the rendered view and the text. The other view lands on the place this one was at: the line at the top of the text becomes the block at the top of the page (or the row
    /// at the top of the table), and the other way round. The keyboard goes to the view that appears.
    func setRendered(_ on: Bool, for d: TextFile) {
        guard let kind = renderedKind(of: d), on != isRendered(d) else { return }
        focusEditorOnAppear = true
        switch kind {
        case .markdown:
            if on {
                if selectedID == d.id, let tv = activeTextView { markdown.request(line: Self.topLine(of: tv), for: d.id) }
                sourceViewDocs.remove(d.id)
            } else {
                if let box = markdownBox, box.displayedDoc == d.id { sourceLineRequests[d.id] = box.currentLine }
                markdownBox?.closeFindQuietly()
                sourceViewDocs.insert(d.id)
            }
        case .table:
            if on {
                if selectedID == d.id, let tv = activeTextView { table(for: d).request(line: Self.topLine(of: tv)) }
                sourceViewDocs.remove(d.id)
            } else {
                if let t = tableModels[d.id], t.table != nil { sourceLineRequests[d.id] = t.topLine }
                sourceViewDocs.insert(d.id)
            }
        }
    }

    /// A tab that is going away (closed, or a preview replaced by the next) lets go of what the markdown view and the table view kept for it.
    private func releaseMarkdown(_ d: TextFile) {
        sourceViewDocs.remove(d.id); sourceLineRequests[d.id] = nil
        markdownBox?.forget(d.id)
        if let t = tableModels.removeValue(forKey: d.id) { t.grid?.detach() }
    }

    /// Shift+Cmd+V: the open markdown, CSV or TSV file between its rendered view and its text.
    func toggleRenderedView() { if let d = current, renderedKind(of: d) != nil { setRendered(!isRendered(d), for: d) } }

    func takeSourceLine(for d: TextFile) -> Int? { sourceLineRequests.removeValue(forKey: d.id) }

    /// A link in a rendered file to another file: opens it in a tab (in the page, at the heading the link names, when it is markdown too), or says why not.
    func openLinked(_ url: URL, fragment: String?) {
        switch ReaderFileRef.check(url.path) {
        case .refused(let name, let reason):
            let n = ReaderFileRef.notice(name: name, reason: reason)
            toast(n.title, n.detail)
        case .open(let file):
            guard let d = open(file, focus: .editor) else { return }
            if let f = fragment, isRendered(d, as: .markdown) { markdown.request(anchor: f, for: d.id) }
        }
    }

    /// The line (from 0) of the text at the top of the visible part of `tv`.
    static func topLine(of tv: NSTextView) -> Int {
        guard let lm = tv.layoutManager, let tc = tv.textContainer, let scroll = tv.enclosingScrollView else { return 0 }
        let origin = tv.textContainerOrigin
        let point = CGPoint(x: 2, y: scroll.contentView.bounds.minY - origin.y + 2)
        let glyph = lm.glyphIndex(for: point, in: tc)
        return MarkdownLines.line(atUTF16Offset: lm.characterIndexForGlyph(at: glyph), in: tv.string)
    }

    // MARK: Unsaved marks

    /// Watches a document so its unsaved mark reaches the Explorer's rows.
    private func track(_ d: TextFile) {
        docSinks[d.id] = d.objectWillChange.sink { [weak self] _ in DispatchQueue.main.async { self?.refreshDirty() } }
    }

    private func refreshDirty() {
        let now = Set(docs.filter { $0.isDirty }.compactMap { $0.url?.path })
        if now != dirtyPaths { dirtyPaths = now }
    }

    /// Unsaved files as paths below the opened folder.
    func dirtyRelativePaths() -> Set<String> {
        guard let f = folder else { return [] }
        return Set(docs.filter { $0.isDirty }.compactMap { $0.url }.compactMap { f.tree.relativePath(of: $0) }.filter { !$0.isEmpty })
    }

    // MARK: Focus

    /// A text view that has just appeared takes the keyboard unless the file was opened from the Explorer and stays there.
    func consumeFocusOnAppear() -> Bool { defer { focusEditorOnAppear = true }; return focusEditorOnAppear }

    func focusEditor() {
        if currentIsMarkdownRendered { markdown.focus(); return }
        if currentIsTableRendered, let d = current { table(for: d).focus(); return }
        guard let tv = activeTextView, let w = tv.window else { return }
        w.makeFirstResponder(tv)
    }

    func focusExplorer() {
        showExplorer()
        explorerFocusToken += 1
    }

    /// Shift+Cmd+E: the Explorer takes the keyboard, or gives it back to the editor.
    func toggleExplorerFocus() {
        if explorerFocused { focusEditor() } else { focusExplorer() }
    }

    // MARK: Following the active tab

    private func followActiveTab() {
        guard followActiveFile, let f = folder, let url = current?.url else { return }
        if !f.reveal(url) { f.selection = nil }
    }

    func revealActiveFile() {
        guard let f = folder, let url = current?.url else { return }
        showExplorer()
        if !f.reveal(url) { toast("That file is not in the opened folder", nil) }
    }

    func revealInExplorer(_ d: TextFile) {
        guard let f = folder, let url = d.url else { return }
        showExplorer()
        if !f.reveal(url) { toast("That file is not in the opened folder", nil) }
    }

    // MARK: Copy path

    /// What Copy Path acts on: the Explorer's selected row while it has the keyboard, otherwise the open file.
    var copyTarget: URL? {
        if explorerFocused, let f = folder, let id = f.selection { return f.url(for: id) }
        return current?.url
    }

    func copyPath(relative: Bool, of url: URL? = nil) {
        let result = PathCopy.copy(url ?? copyTarget, relative: relative, folder: folder?.root)
        guard let text = result.text else { toast(result.title, nil); return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        toast(result.title, text)
    }

    func copyPath(of d: TextFile, relative: Bool) { copyPath(relative: relative, of: d.url) }

    // MARK: Go to File

    func showQuickOpen() {
        guard let f = folder else { toast("Open a folder first", "Go to File searches the opened folder"); return }
        quickOpen = QuickOpenModel(root: f.root)
    }

    func closeQuickOpen() { quickOpen = nil }
}

// MARK: - Views

struct EditorTabStrip: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(model.docs) { d in
                        EditorTab(doc: d, selected: d.id == model.selectedID, pinned: model.isPinned(d), model: model).id(d.id)
                        // The pinned tabs are one block at the left: a thin line closes it when other tabs follow.
                        if d.id == model.lastPinnedID && model.hasUnpinnedTabs {
                            Rectangle().fill(Color.primary.opacity(0.22)).frame(width: 1, height: 16).padding(.horizontal, 2)
                        }
                    }
                    Button { model.newDocument() } label: { Image(systemName: "plus") }.buttonStyle(.borderless).help("New document (⌘N)")
                    Button { model.showOpenPanel() } label: { Image(systemName: "folder") }.buttonStyle(.borderless).help("Open a file or folder (⌘O)")
                }
                .padding(.horizontal, Space.sm)
            }
            // With many tabs (the Explorer makes that easy) the active one is brought into view.
            .onChange(of: model.selectedID) { _, id in
                // After the new tab has been laid out, so a tab that was just added is not left half out of view.
                if let id = id { DispatchQueue.main.async { withAnimation { proxy.scrollTo(id, anchor: .center) } } }
            }
            // A tab that was pinned, unpinned or moved is brought into view too: its new place can be off the strip's visible part.
            .onChange(of: model.reveal) { _, r in
                if let r = r { DispatchQueue.main.async { withAnimation { proxy.scrollTo(r.id, anchor: .center) } } }
            }
        }
        .frame(height: 36)
    }
}

struct EditorTab: View {
    @ObservedObject var doc: TextFile
    let selected: Bool
    /// Passed in (not read from the model) so the tab is drawn again when its pin changes.
    let pinned: Bool
    let model: EditorModel

    var body: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: FileGlyph.symbol(name: doc.title, isFolder: false)).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(doc.title).font(.system(size: 12, weight: selected ? .semibold : .regular))
                .italic(doc.isPreview).strikethrough(doc.deletedOnDisk)
                .lineLimit(1).truncationMode(.middle)
            if doc.isDirty { Circle().fill(Color.orange).frame(width: 7, height: 7).help("Unsaved changes") }
            if pinned {
                // A pinned tab shows a pin where the close button would be: a click unpins. It is closed by Cmd+W or the right-click menu, never by a stray click.
                Button { model.unpin(doc) } label: { Image(systemName: "pin.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.accentColor) }
                    .buttonStyle(.borderless).help("Pinned: click to unpin").accessibilityLabel("Unpin \(doc.title)")
            } else {
                Button { model.close(doc) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }.buttonStyle(.borderless)
            }
        }
        .frame(maxWidth: 220)
        .padding(.horizontal, Space.sm).padding(.vertical, Space.xs)
        .background(selected ? Color.primary.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .contentShape(Rectangle())
        .help(doc.url?.path ?? "Not saved yet")
        .onTapGesture { model.selectedID = doc.id }
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.keepOpen(doc) })
        .contextMenu { TabMenu(doc: doc, model: model, selected: selected, pinned: pinned) }
    }
}

/// The keys of the tab actions (README "Editor tabs"). Each carries Command, as every app shortcut does (`KeyRule`), and none is on another menu item (`--ui-check` reads every menu for a repeat).
enum TabKeys {
    static let closeAll = (key: KeyEquivalent("w"), modifiers: EventModifiers([.command, .option]))
    static let pin = (key: KeyEquivalent("p"), modifiers: EventModifiers([.command, .option]))
    static let moveLeft = (key: KeyEquivalent("["), modifiers: EventModifiers([.command, .shift, .control]))
    static let moveRight = (key: KeyEquivalent("]"), modifiers: EventModifiers([.command, .shift, .control]))
}

/// The right-click menu of a tab (and the one on the editor's footer path, minus the first items).
struct TabMenu: View {
    @ObservedObject var doc: TextFile
    @ObservedObject var model: EditorModel
    let selected: Bool
    let pinned: Bool

    var body: some View {
        Button("Close") { model.close(doc) }
        if doc.isPreview { Button("Keep Open") { model.keepOpen(doc) } }
        Divider()
        // The three Close All actions leave the pinned tabs open. The keys act on the open file, so only its own tab shows them (as with Copy Path below).
        Button("Close All") { model.closeTabs(.all, around: doc) }
            .keyboardShortcut(selected ? TabKeys.closeAll.key : nil, modifiers: TabKeys.closeAll.modifiers).disabled(!model.canClose(.all, around: doc))
        Button("Close All to the Left") { model.closeTabs(.toTheLeft, around: doc) }.disabled(!model.canClose(.toTheLeft, around: doc))
        Button("Close All to the Right") { model.closeTabs(.toTheRight, around: doc) }.disabled(!model.canClose(.toTheRight, around: doc))
        Divider()
        Button(pinned ? "Unpin Tab" : "Pin Tab") { model.togglePin(doc) }
            .keyboardShortcut(selected ? TabKeys.pin.key : nil, modifiers: TabKeys.pin.modifiers)
        Button("Move Left") { model.move(doc, .left) }
            .keyboardShortcut(selected ? TabKeys.moveLeft.key : nil, modifiers: TabKeys.moveLeft.modifiers).disabled(!model.canMove(doc, .left))
        Button("Move Right") { model.move(doc, .right) }
            .keyboardShortcut(selected ? TabKeys.moveRight.key : nil, modifiers: TabKeys.moveRight.modifiers).disabled(!model.canMove(doc, .right))
        Divider()
        // The keys act on the open file, so only its own tab shows them.
        Button("Copy Path") { model.copyPath(of: doc, relative: false) }
            .keyboardShortcut(selected ? KeyEquivalent("c") : nil, modifiers: [.command, .option]).disabled(doc.url == nil)
        Button("Copy Relative Path") { model.copyPath(of: doc, relative: true) }
            .keyboardShortcut(selected ? KeyEquivalent("c") : nil, modifiers: [.command, .option, .shift]).disabled(doc.url == nil)
        Divider()
        Button("Reveal in Explorer") { model.revealInExplorer(doc) }
            .disabled(doc.url.flatMap { model.folder?.tree.relativePath(of: $0) } == nil)
        Button("Reveal in Finder") { if let u = doc.url { NSWorkspace.shared.activateFileViewerSelecting([u]) } }.disabled(doc.url == nil)
    }
}

extension NSView {
    /// Asks for the keyboard on the next turn of the run loop, and again every 50 ms while the view has no window yet. A SwiftUI representable is put in its window a moment after
    /// `makeNSView` returns, longer on a busy machine, and a request made before then found no window and was lost: a file opened or made on a loaded Mac did not take the keyboard
    /// (a full `--ui-check` run saw it once in five). With a window the request is made once and never repeated, so it cannot take the keyboard back from a person who moved it.
    func takeKeyboardWhenAttached(attempts: Int = 40) {
        DispatchQueue.main.async { [weak self] in
            guard let view = self else { return }
            if let window = view.window { window.makeFirstResponder(view); return }
            guard attempts > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak view] in view?.takeKeyboardWhenAttached(attempts: attempts - 1) }
        }
    }
}

extension View {
    /// `keyboardShortcut` that can be absent.
    @ViewBuilder func keyboardShortcut(_ key: KeyEquivalent?, modifiers: EventModifiers) -> some View {
        if let k = key { self.keyboardShortcut(k, modifiers: modifiers) } else { self }
    }
}

struct EditorArea: View {
    @ObservedObject var model: EditorModel
    @EnvironmentObject var app: AppModel

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                if app.explorerVisible {
                    // The editor column is never squeezed below 300 pt by the Explorer, whatever width was dragged to.
                    let width = min(ExplorerLayout.clamped(app.explorerWidth), max(ExplorerLayout.minWidth, geo.size.width - 300))
                    ExplorerPanel(editor: model).frame(width: width)
                    ColumnHandle(width: Binding(get: { CGFloat(app.explorerWidth) }, set: { app.explorerWidth = Double($0) }),
                                 min: CGFloat(ExplorerLayout.minWidth), max: CGFloat(ExplorerLayout.maxWidth), growsWithDragRight: true)
                }
                editorColumn
            }
        }
        .alert("Editor", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK") { model.alert = nil }
        } message: { Text(model.alert ?? "") }
    }

    private var editorColumn: some View {
        VStack(spacing: 0) {
            EditorTabStrip(model: model)
            Divider()
            if let d = model.current {
                EditorPage(doc: d, model: model).id(d.id)
            } else {
                EmptyEditor(model: model)
            }
        }
        .frame(minWidth: CGFloat(WindowColumns.editorMin))
    }
}

struct EmptyEditor: View {
    @ObservedObject var model: EditorModel
    @EnvironmentObject var app: AppModel

    var body: some View {
        VStack(spacing: Space.sm) {
            Image(systemName: "doc.text").font(.system(size: 30)).foregroundStyle(.tertiary)
            Text("No file open").font(.system(size: 14, weight: .medium))
            Text(model.folder == nil ? "Open a folder to browse it, a file, or start a new one." : "Choose a file in the Explorer, or start a new one.")
                .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack {
                if model.folder == nil { Button("Open Folder…") { model.showOpenFolderPanel(startingIn: app.selectedLocalFolder) } }
                Button("Open…") { model.showOpenPanel(startingIn: app.selectedLocalFolder) }
                Button("New") { model.newDocument() }
                Button("New Markdown File…") { model.showNewMarkdownPanel(startingIn: app.selectedLocalFolder) }
            }
            if model.folder == nil {
                RecentFoldersList(model: model, limit: 5).padding(.top, 8)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct RecentFoldersList: View {
    @ObservedObject var model: EditorModel
    let limit: Int

    var body: some View {
        let recents = RecentFolders.existing(model.recentFolders).prefix(limit)
        if !recents.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text("RECENT FOLDERS").font(.system(size: 11, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary).padding(.bottom, 2)
                ForEach(Array(recents), id: \.self) { path in
                    Button { model.openFromOutside([URL(fileURLWithPath: path)]) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(.secondary)
                            Text((path as NSString).lastPathComponent).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                            Text((path as NSString).abbreviatingWithTildeInPath).font(.system(size: 11)).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.head)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(path)
                }
            }
            .frame(maxWidth: 360, alignment: .leading)
        }
    }
}

struct EditorPage: View {
    @ObservedObject var doc: TextFile
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            if doc.deletedOnDisk {
                banner("This file was deleted from disk. The text is still here.") {
                    Button("Close") { model.close(doc) }
                    Button("Save to Restore") { model.save(doc) }.help("Writes the file back where it was")
                }
            } else if doc.changedOnDisk {
                banner("This file changed on disk.") {
                    Button("Reload") { model.reload(doc) }
                    Button("Keep Mine") { model.save(doc) }.help("Saves your version over the one on disk, after asking")
                }
            }
            // A CSV or TSV file shown as a table has its own note: the table of a big file holds more than the first megabyte the text view shows.
            if doc.kind == .large {
                if model.isRendered(doc, as: .table) {
                    CSVLargeBanner(doc: doc, table: model.table(for: doc))
                } else {
                    banner("Large file: showing the first \(Self.size(TextFile.headLimit)) of \(Self.size(doc.totalBytes)), read-only.", color: .secondary) { fileButtons }
                }
            }
            switch model.renderedKind(of: doc) {
            case .markdown:
                MarkdownBar(doc: doc, model: model, box: model.markdown)
                Divider()
            case .table:
                CSVBar(doc: doc, model: model, table: model.table(for: doc))
                Divider()
            case nil:
                EmptyView()
            }
            if doc.kind == .binary {
                BinaryPlaceholder(doc: doc)
            } else if model.isRendered(doc, as: .markdown) {
                MarkdownDocumentView(doc: doc, model: model, box: model.markdown)
            } else if model.isRendered(doc, as: .table) {
                CSVDocumentView(doc: doc, model: model, table: model.table(for: doc))
            } else {
                PlainTextEditor(doc: doc, model: model)
            }
            Divider()
            HStack(spacing: 12) {
                pathButton
                Spacer()
                if doc.kind == .text {
                    if model.isRendered(doc, as: .markdown) {
                        MarkdownHeadingCount(box: model.markdown, doc: doc)
                    } else if model.isRendered(doc, as: .table) {
                        CSVCounts(table: model.table(for: doc))
                    } else {
                        Text("\(doc.text.count) characters")
                        Toggle("Wrap", isOn: $model.wrapLines).toggleStyle(.checkbox).controlSize(.small)
                    }
                    Button(doc.isDirty ? "Save" : "Saved") { model.save(doc) }.disabled(!doc.isDirty && doc.url != nil).controlSize(.small)
                } else {
                    if model.isRendered(doc, as: .table) { CSVCounts(table: model.table(for: doc)) }
                    Text("Read-only")
                }
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.horizontal, 12).frame(height: 26)
        }
    }

    /// The footer path: the full path with the file name, cut from the left so the name stays. A click copies it; a right click offers both copies.
    private var pathButton: some View {
        Button { model.copyPath(of: doc, relative: false) } label: {
            Text(doc.url?.path ?? "Not saved yet").lineLimit(1).truncationMode(.head)
        }
        .buttonStyle(.plain)
        .disabled(doc.url == nil)
        .help(doc.url == nil ? "Not saved yet" : "Click to copy the path")
        .contextMenu {
            Button("Copy Path") { model.copyPath(of: doc, relative: false) }.disabled(doc.url == nil)
            Button("Copy Relative Path") { model.copyPath(of: doc, relative: true) }.disabled(doc.url == nil)
            Button("Reveal in Finder") { if let u = doc.url { NSWorkspace.shared.activateFileViewerSelecting([u]) } }.disabled(doc.url == nil)
        }
    }

    @ViewBuilder private var fileButtons: some View {
        Button("Reveal in Finder") { if let u = doc.url { NSWorkspace.shared.activateFileViewerSelecting([u]) } }
        Button("Open in Default App") { if let u = doc.url { NSWorkspace.shared.open(u) } }
    }

    private func banner<Buttons: View>(_ text: String, color: Color = .orange, @ViewBuilder buttons: () -> Buttons) -> some View {
        HStack(spacing: 8) {
            Image(systemName: color == .orange ? "exclamationmark.triangle.fill" : "info.circle.fill").foregroundStyle(color)
            Text(text).font(.system(size: 12)).lineLimit(2)
            Spacer()
            buttons()
        }
        .padding(.horizontal, 12).padding(.vertical, Space.xs).background(color.opacity(0.12))
    }

    static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

/// What a click on a file that is not text opens: its name, its kind and size, and the two things a person can do with it.
struct BinaryPlaceholder: View {
    @ObservedObject var doc: TextFile

    var body: some View {
        VStack(spacing: Space.sm) {
            Image(systemName: FileGlyph.symbol(name: doc.title, isFolder: false)).font(.system(size: 34)).foregroundStyle(.tertiary)
            Text(doc.title).font(.system(size: 14, weight: .medium)).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
            Text("\(doc.url.map { $0.pathExtension.isEmpty ? "File" : "\($0.pathExtension.uppercased()) file" } ?? "File") · \(EditorPage.size(doc.totalBytes))")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            Text("Conn's editor shows text. This file is not text it can show.").font(.system(size: 12)).foregroundStyle(.secondary)
            HStack {
                Button("Open in Default App") { if let u = doc.url { NSWorkspace.shared.open(u) } }
                Button("Reveal in Finder") { if let u = doc.url { NSWorkspace.shared.activateFileViewerSelecting([u]) } }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// NSTextView in a scroll view: plain text, no smart substitutions, undo, find bar, optional wrapping. Read-only for a large file.
struct PlainTextEditor: NSViewRepresentable {
    @ObservedObject var doc: TextFile
    @ObservedObject var model: EditorModel

    func makeCoordinator() -> Coordinator { Coordinator(doc: doc) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasVerticalScroller = true
        let tv = scroll.documentView as! NSTextView
        tv.isRichText = false
        tv.allowsUndo = true
        tv.isEditable = !doc.isReadOnly
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.textContainerInset = NSSize(width: 12, height: 10)
        tv.font = NSFont.monospacedSystemFont(ofSize: model.fontSize, weight: .regular)
        tv.delegate = context.coordinator
        tv.string = doc.text
        context.coordinator.textView = tv
        model.activeTextView = tv
        applyWrap(tv, scroll: scroll)
        if model.consumeFocusOnAppear() { tv.takeKeyboardWhenAttached() }
        // Switched here from the rendered page: the text lands on the line the page was at (after the first layout, which gives the text its width).
        if let line = model.takeSourceLine(for: doc) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak tv] in if let tv = tv { Self.land(on: line, in: tv) } } }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        // An external change (reload from disk) replaces the text; typing already updated the model, so equal text is skipped.
        if tv.string != doc.text { context.coordinator.suppress = true; tv.string = doc.text; context.coordinator.suppress = false }
        tv.isEditable = !doc.isReadOnly
        tv.font = NSFont.monospacedSystemFont(ofSize: model.fontSize, weight: .regular)
        applyWrap(tv, scroll: scroll)
    }

    /// Scrolls so that line `line` (from 0) is at the top. The text takes its width from the window a moment after it is made, which moves every line, so this is done again until the person
    /// scrolls (the position is then no longer the one it set).
    static func land(on line: Int, in tv: NSTextView) {
        var lastY: CGFloat?
        func place() {
            guard let lm = tv.layoutManager, let tc = tv.textContainer, let scroll = tv.enclosingScrollView else { return }
            let clip = scroll.contentView
            if let l = lastY, abs(clip.bounds.origin.y - l) > 1.5 { return }
            let length = (tv.string as NSString).length
            let offset = min(MarkdownLines.utf16Offset(ofLine: line, in: tv.string), max(0, length - 1))
            lm.ensureLayout(for: tc)
            let rect = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: offset), effectiveRange: nil)
            let y = max(0, rect.minY + tv.textContainerOrigin.y - 4)
            clip.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(clip)
            lastY = clip.bounds.origin.y
            if lastY == nil || tv.selectedRange().length == 0 { tv.setSelectedRange(NSRange(location: offset, length: 0)) }
        }
        place()
        for delay in [0.15, 0.4, 0.8] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak tv] in if tv != nil { place() } } }
    }

    private func applyWrap(_ tv: NSTextView, scroll: NSScrollView) {
        if model.wrapLines {
            tv.isHorizontallyResizable = false
            tv.textContainer?.widthTracksTextView = true
            tv.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
            scroll.hasHorizontalScroller = false
        } else {
            tv.isHorizontallyResizable = true
            tv.textContainer?.widthTracksTextView = false
            tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            scroll.hasHorizontalScroller = true
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let doc: TextFile
        weak var textView: NSTextView?
        var suppress = false
        init(doc: TextFile) { self.doc = doc }
        func textDidChange(_ notification: Notification) {
            guard !suppress, !doc.isReadOnly, let tv = notification.object as? NSTextView else { return }
            if doc.text != tv.string { doc.text = tv.string }
        }
    }
}
