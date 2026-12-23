// The Documents view's Files > Folder (parity slice Q10): the folder's path with its pin and read-again buttons, the search box, the pinned folders, and
// the folder's rows or the search's matches. The words are `Text/DocBrowse.swift`'s; the requests are the model's. Foundation and SwiftUI: macOS and iOS.
import SwiftUI

struct FolderPane: View {
    @ObservedObject var model: ReaderModel
    @ObservedObject var choice: DocumentsChoice

    init(model: ReaderModel) {
        self.model = model
        self.choice = model.documentsChoice
    }

    private var folder: FolderState { model.folderView }
    private var here: String { folder.listing?.path ?? "" }
    private var folderName: String { folder.listing?.name ?? DocBrowse.folderName(folder.path) }

    var body: some View {
        let typed = DocBrowse.findInput(folder.query)
        VStack(alignment: .leading, spacing: 0) {
            header
            if !folder.path.isEmpty {
                DocumentsSearchBox(prompt: DocBrowse.findPlaceholder(folderName),
                                   text: Binding(get: { model.folderView.query }, set: { $0.isEmpty ? model.clearFolderSearch() : model.typeInFolderSearch($0) }),
                                   id: "native-reader-folder-find") { model.openFirstMatch() }
            }
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    pins(typed)
                    if typed.text.isEmpty { rows } else { matches(typed) }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            machineMenu
            Text(verbatim: folder.listing.map { DocBrowse.folderLine(shown: $0.shown, path: $0.path) } ?? (folder.path.isEmpty ? "No folder" : DocFiles.tail(folder.path, max: 60)))
                .font(DocumentsStyle.line).foregroundStyle(DocumentsStyle.muted).lineLimit(1).truncationMode(.head)
                .help(here.isEmpty ? folder.path : here)
                .accessibilityIdentifier("native-reader-folder-path")
            Spacer(minLength: 4)
            if let listing = folder.listing, folder.error.isEmpty {
                let pinned = model.pinnedHere.contains { $0.path == listing.path }
                Button { model.changePin(add: !pinned, path: listing.path) } label: { Image(systemName: pinned ? "pin.fill" : "pin") }
                    .buttonStyle(.borderless)
                    .disabled(!model.canPin || folder.pinsBusy || !folder.pinsLoaded)
                    .help(model.canPin ? DocBrowse.pinLabel(pinned: pinned) : model.pinOffWords)
                    .accessibilityLabel(DocBrowse.pinLabel(pinned: pinned))
                    .accessibilityIdentifier("native-reader-folder-pin")
            }
            Button { model.readFolderAgain() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .help("Read the folder again")
                .accessibilityLabel("Read the folder again")
                .accessibilityIdentifier("native-reader-folder-again")
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
    }

    /// Whose folders are shown: drawn only when there is a linked machine to offer. One whose folders cannot be read now cannot be chosen.
    @ViewBuilder private var machineMenu: some View {
        let others = DocBrowse.folderMachines(model.machines)
        if !others.isEmpty {
            let own = model.machines.first(where: \.isSelf)?.label ?? "This machine"
            Menu {
                Button(own) { model.showFolders(of: nil) }
                ForEach(others, id: \.id) { machine in
                    Button(DocBrowse.machineChoice(machine)) { model.showFolders(of: machine.id) }
                        .disabled(!DocBrowse.servesFiles(machine) && machine.id != folder.machine)
                }
            } label: {
                Text(verbatim: folder.machine.map { id in others.first { $0.id == id }.map { DocBrowse.machineChoice($0) } ?? id } ?? own).font(DocumentsStyle.line)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Whose folders to browse")
            .accessibilityIdentifier("native-reader-folder-machine")
        }
    }

    /// The pinned folders: folded or not as the person left them, and while words are typed only the pins whose name has them, always shown.
    @ViewBuilder private func pins(_ typed: DocBrowse.FindInput) -> some View {
        if !folder.pinsError.isEmpty { DocumentsLine(words: folder.pinsError, bad: true) }
        let shown = DocBrowse.pinMatches(model.pinnedHere, typed: typed.text)
        if !shown.isEmpty {
            let searching = !typed.text.isEmpty
            let open = searching || !choice.value.pinsFolded
            Button { if !searching { model.setPinsFolded(open) } } label: {
                HStack(spacing: 8) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(DocumentsStyle.muted).frame(width: 12)
                    Text(searching ? "Pinned folders that match" : "Pinned folders").font(DocumentsStyle.name)
                    Spacer(minLength: 4)
                    Text(verbatim: "\(shown.count)").font(DocumentsStyle.count).foregroundStyle(DocumentsStyle.muted)
                }
                .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: DocumentsStyle.rowHeight)
                .background(DocumentsStyle.headWash)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("native-reader-folder-pins")
            if open {
                ForEach(DocBrowse.pinRows(shown, here: here)) { pin in
                    HStack(spacing: 0) {
                        DocumentRow(symbol: "folder", name: pin.pin.name, line: pin.note.isEmpty ? pin.pin.shown : pin.note,
                                    help: pin.opens ? pin.pin.path : "\(pin.pin.path): \(pin.note.lowercased())", query: typed.text,
                                    current: pin.current, dim: !pin.opens, bad: !pin.note.isEmpty, id: "native-reader-folder-pinned") {
                            guard pin.opens else { return }
                            model.clearFolderSearch()
                            model.browse(to: pin.pin.path)
                        }
                        Button { model.changePin(add: false, path: pin.pin.path) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.borderless).foregroundStyle(DocumentsStyle.muted).padding(.trailing, 12)
                            .disabled(!model.canPin || folder.pinsBusy)
                            .help(model.canPin ? "Unpin this folder" : model.pinOffWords)
                            .accessibilityLabel("Unpin \(pin.pin.name)")
                            .accessibilityIdentifier("native-reader-folder-unpin")
                    }
                }
            }
            Divider()
        }
    }

    @ViewBuilder private var rows: some View {
        if folder.path.isEmpty {
            DocumentsLine(words: "This file has no folder on this computer to browse.")
        } else if !folder.error.isEmpty {
            // A folder that could not be read leaves no listing to go up from: the way back is where the person came from.
            DocumentsLine(words: folder.error)
            if let back = model.folderWayBack {
                up("Back to " + DocBrowse.folderName(back), to: back)
            }
        } else if let listing = folder.listing {
            DocumentsLine(words: DocBrowse.folderCount(folders: listing.folders, files: listing.files, truncated: listing.truncated))
            if let above = DocBrowse.upRow(listing) { up(above.label, to: above.path) }
            let found = DocBrowse.folderRows(listing, current: model.currentDocument?.doc.path)
            ForEach(found) { row in
                if row.isDirectory {
                    DocumentRow(symbol: "folder", name: row.name, help: row.path, chevron: true, id: "native-reader-folder-row") { model.browse(to: row.path) }
                } else {
                    DocumentRow(mark: DocBrowse.icon(kind: row.kind), name: row.name, line: DocBrowse.folderFileLine(mtime: row.mtime, size: row.size),
                                help: row.path, current: row.current, id: "native-reader-folder-row") { model.openFolderFile(row.path) }
                }
            }
            if found.isEmpty { DocumentsLine(words: "No folder, and no Markdown, HTML or picture file, here.") }
        } else {
            DocumentsLine(words: "Reading the folder\u{2026}")
        }
    }

    private func up(_ label: String, to path: String) -> some View {
        DocumentRow(symbol: "arrow.up", name: label, help: path, id: "native-reader-folder-up") { model.browse(to: path) }
    }

    /// The search's own part: how many matches, what could not be searched, and the matches, best first.
    @ViewBuilder private func matches(_ typed: DocBrowse.FindInput) -> some View {
        if !typed.run {
            DocumentsLine(words: typed.hint)
        } else if !folder.searchError.isEmpty {
            DocumentsLine(words: folder.searchError, bad: true)
        } else if let found = model.folderMatches {
            if !found.results.isEmpty { DocumentsLine(words: DocBrowse.findCount(found.results.count, truncated: found.truncated)) }
            if found.partial { DocumentsLine(words: DocBrowse.findPartial) }
            ForEach(found.results, id: \.path) { match in
                DocumentRow(mark: DocBrowse.icon(kind: match.kind), symbol: match.kind == "dir" ? "folder" : "", name: match.name, line: DocBrowse.foundWhere(match.place),
                            help: match.path, query: typed.text, chevron: match.kind == "dir", id: "native-reader-folder-match") { model.openMatch(match) }
            }
            if found.results.isEmpty {
                DocumentsLine(words: DocBrowse.findEmpty(typed.text, folder: folderName))
                // Nothing below this folder: the same words, from the folder above.
                if let listing = folder.listing, !listing.parent.isEmpty {
                    up("Search from " + (listing.parentName.isEmpty ? listing.parent : listing.parentName), to: listing.parent)
                }
            }
        } else {
            DocumentsLine(words: "Searching\u{2026}")
        }
    }
}
