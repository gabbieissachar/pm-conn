// The Documents view's list (parity slice Q10): Groups or Folder, for a leader's conversation By folder or By task, the search box, the type buttons, the
// count line, and the groups or the matches. The words and the grouping are `Text/DocBrowse.swift`'s. Foundation and SwiftUI: macOS and iOS.
import SwiftUI

struct FilesPane: View {
    @ObservedObject var model: ReaderModel
    @ObservedObject var choice: DocumentsChoice
    /// Beside the file rather than a page of its own: the newest group then starts open.
    let wide: Bool

    init(model: ReaderModel, wide: Bool) {
        self.model = model
        self.choice = model.documentsChoice
        self.wide = wide
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FlowLayout(spacing: 4) {
                DocumentsPill("Groups", help: "The files this conversation names, grouped by folder", on: !choice.value.folderView, id: "native-reader-docs-groups") { model.setFolderView(false) }
                DocumentsPill("Folder", help: "Browse the folder the open file is in: go up a level, go down into a folder, open a file", on: choice.value.folderView, id: "native-reader-docs-folder") { model.setFolderView(true) }
            }
            .padding(.horizontal, 12).padding(.vertical, 4)
            if choice.value.folderView {
                FolderPane(model: model)
            } else {
                groups
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // Everything here is read from the made list (ROADMAP N275): a leader's list holds tens of thousands of files, so nothing walks them for a head or a row.
    @ViewBuilder private var groups: some View {
        let byTask = model.groupsByTask
        let list = model.documentList
        let listed = list.groups
        let open = model.openGroups(wide: wide)
        let current = model.currentDocument?.id
        let holding = list.group(of: current)
        let state = model.documentsView
        let narrowing = DocBrowse.narrowing(query: state.query, type: state.type)
        let found = narrowing ? model.foundDocuments : []
        if model.isLeaderConversation {
            FlowLayout(spacing: 4) {
                DocumentsPill("By folder", help: "Group the files by the folder they are in", on: !byTask, id: "native-reader-docs-by-folder") { model.setDocumentGrouping(byFolder: true) }
                DocumentsPill("By task", help: "Group the files by the task they belong to, from the home's backlog", on: byTask, id: "native-reader-docs-by-task") { model.setDocumentGrouping(byFolder: false) }
            }
            .padding(.horizontal, 12).padding(.bottom, 4)
        }
        DocumentsSearchBox(prompt: byTask ? "Find a file, folder or task" : "Find a file or folder",
                           text: Binding(get: { model.documentsView.query }, set: { model.documentsView.query = $0 }), id: "native-reader-docs-find")
        if !list.typeButtons.isEmpty {
            FlowLayout(spacing: 4) {
                ForEach(list.typeButtons) { button in
                    DocumentsPill("\(button.label) \(button.count)", help: "", on: state.type == button.type, id: "native-reader-docs-type-" + button.id) { model.documentsView.type = button.type }
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 4)
        }
        HStack(spacing: 8) {
            Text(verbatim: narrowing ? DocBrowse.matchCount(found.count, of: list.entries.count) : list.countLine)
                .font(DocumentsStyle.line).foregroundStyle(DocumentsStyle.muted).accessibilityIdentifier("native-reader-docs-count")
            Spacer(minLength: 4)
            Group {
                if narrowing {
                    Button("Show folders") { model.documentsView.query = ""; model.documentsView.type = nil }
                } else if !listed.isEmpty {
                    Button(listed.allSatisfy { open.contains($0.key) } ? "Fold all" : "Unfold all") { model.foldAllGroups(wide: wide) }
                }
            }
            .buttonStyle(.borderless).font(DocumentsStyle.line.weight(.semibold))
        }
        .padding(.horizontal, 12).padding(.bottom, 4)
        Divider()
        ScrollView {
            LazyVStack(spacing: 0) {
                if narrowing {
                    if found.isEmpty { DocumentsLine(words: "No file matches. Try fewer words, or All.") }
                    // Its own identity: a match that kept the identity of its row in a group kept that row's drawing too, so its words were not marked.
                    ForEach(found, id: \.matchRowID) { file in row(file, place: model.foundPlace(file), query: state.query, current: file.id == current) }
                } else {
                    ForEach(listed) { group in
                        head(group, open: open.contains(group.key), holds: group.key == holding)
                        if open.contains(group.key) {
                            ForEach(group.files) { entry in row(entry, place: DocBrowse.place(entry, in: group, leader: model.documentLeader), query: "", current: entry.id == current) }
                        }
                    }
                }
            }
        }
    }

    private func row(_ entry: DocFiles.Entry, place: String, query: String, current: Bool) -> some View {
        DocumentRow(mark: DocBrowse.icon(kind: DocBrowse.kind(of: entry.doc), why: entry.doc.why), name: DocFiles.displayName(entry.doc),
                    line: DocBrowse.rowLine(entry, place: place), help: "\(entry.doc.dir)/\(entry.doc.name)", query: query,
                    current: current, id: "native-reader-docs-row") { model.showDocument(entry.id) }
    }

    /// A group's head: its title, its line (for a task where it stands, then its id), how many files, and when the newest was named.
    /// `holds`: the file on screen is one of its files.
    private func head(_ group: DocBrowse.Group, open: Bool, holds: Bool) -> some View {
        Button { model.toggleGroup(group.key, wide: wide) } label: {
            HStack(spacing: 8) {
                Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(DocumentsStyle.muted).frame(width: 12)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: group.title).font(DocumentsStyle.name).lineLimit(1).foregroundStyle(holds ? DocumentsStyle.mark : DocumentsStyle.ink)
                    HStack(spacing: 4) {
                        Text(verbatim: group.line).foregroundStyle(group.live ? DocumentsStyle.mark : DocumentsStyle.muted).lineLimit(1).truncationMode(.head)
                            .layoutPriority(1)
                        if !group.taskID.isEmpty { Text(verbatim: group.taskID).foregroundStyle(DocumentsStyle.muted).lineLimit(1).truncationMode(.head) }
                    }
                    .font(DocumentsStyle.line)
                }
                Spacer(minLength: 4)
                Text(verbatim: "\(group.files.count)").font(DocumentsStyle.count).foregroundStyle(DocumentsStyle.muted)
                Text(verbatim: DocBrowse.listedTime(group.at)).font(DocumentsStyle.line).foregroundStyle(DocumentsStyle.muted).fixedSize()
            }
            .padding(.horizontal, 12).padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: DocumentsStyle.rowHeight, alignment: .leading)
            .background(DocumentsStyle.headWash)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(group.help)
        .accessibilityIdentifier("native-reader-docs-group")
    }
}

private extension DocFiles.Entry {
    /// The identity of this file's row among the matches of a find.
    var matchRowID: String { "found." + id }
}

extension Text {
    /// The name with the query's words marked, as the page's `<mark>` does.
    static func marking(_ text: String, query: String) -> Text {
        let ranges = DocFiles.marks(text, query: query)
        guard !ranges.isEmpty else { return Text(verbatim: text) }
        var a = AttributedString(text)
        for r in ranges {
            let lo = String.Index(utf16Offset: r.lowerBound, in: text), hi = String.Index(utf16Offset: r.upperBound, in: text)
            if let range = Range(lo..<hi, in: a) { a[range].backgroundColor = Color.yellow.opacity(0.4) }
        }
        return Text(a)
    }
}
