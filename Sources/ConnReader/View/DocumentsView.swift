// The Documents view (parity slice Q10): what stands in the column in place of the conversation while the header's Documents tab is selected. The list
// (`FilesPane.swift`, `FolderPane.swift`) and the file (`DocumentPane.swift`) sit side by side from 820 points, as on the reader's page, and are one page
// each below that. This file also has the view's colours and sizes, the header's file picker and the small parts the panes share.
// Foundation and SwiftUI (AppKit for the Mac's Esc): macOS and iOS.
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The view's colours and sizes, in one place. The colours are the page's own variables (slice Q2's `PageTokens`). The sizes are those of the page's rules
/// for the Files list, the folder and the contents list; Q2's type table names no size for those, so they are written here.
enum DocumentsStyle {
    static let name = Font.system(size: 14, weight: .semibold)  // .frow .nm, .gtitle, .toc summary
    static let text = Font.system(size: 12)  // .fp-note, .fp-count
    static let line = Font.system(size: 12)  // .frow .sb, .gpath, .gwhen
    static let count = Font.system(size: CGFloat(PageTokens.Size.chip))  // .gcount
    static let link = Font.system(size: 13)  // .toc a
    static let subLink = Font.system(size: 12)  // .toc .toc-l2
    static let code = Font.system(size: CGFloat(PageTokens.Size.pre), design: .monospaced)
    static let ink = PageTokens.swiftUI("ink")
    static let muted = PageTokens.swiftUI("muted")
    static let mark = PageTokens.swiftUI("you")
    static let wash = PageTokens.swiftUI("you-wash")
    static let headWash = PageTokens.swiftUI("wash")
    static let bad = PageTokens.swiftUI("open")
    static let paper = PageTokens.swiftUI("paper")
    #if os(iOS)
    static let rowHeight: CGFloat = 44
    #else
    static let rowHeight: CGFloat = 36
    #endif
    /// From this width the list and the file stand side by side, and from the second the contents list stands beside the file.
    static let twoPanes: CGFloat = 820
    static let contentsBeside: CGFloat = 1180
    static let contentsWidth: CGFloat = 220
    static let contentsFoldHeight: CGFloat = 220
    static func listWidth(_ width: CGFloat) -> CGFloat { min(max(width * 0.28, 272), 336) }
}

struct DocumentsView: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        if model.documentsOpen {
            GeometryReader { g in page(width: g.size.width).frame(width: g.size.width, height: g.size.height, alignment: .topLeading) }
                .foregroundStyle(DocumentsStyle.ink)
                .background(DocumentsStyle.paper)
                #if os(macOS)
                .background(DocumentsEscape { model.takeBackOnDocumentsEscape() })
                #endif
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("native-reader-docs")
        }
    }

    @ViewBuilder private func page(width: CGFloat) -> some View {
        let wide = width >= DocumentsStyle.twoPanes
        if model.listedDocuments.isEmpty {
            ScrollView {
                Text(LocalizedStringKey(DocBrowse.emptyWords(byTask: model.groupsByTask)))
                    .font(DocumentsStyle.text).foregroundStyle(DocumentsStyle.muted).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).padding(24)
                    .accessibilityIdentifier("native-reader-docs-empty")
            }
        } else if wide {
            HStack(alignment: .top, spacing: 0) {
                FilesPane(model: model, wide: true).frame(width: DocumentsStyle.listWidth(width))
                Divider()
                DocumentPane(model: model, wide: true, contentsBeside: width >= DocumentsStyle.contentsBeside)
            }
        } else if model.documentsView.showsList {
            FilesPane(model: model, wide: false)
        } else {
            DocumentPane(model: model, wide: false, contentsBeside: false)
        }
    }
}

#if os(macOS)
private struct DocumentsEscape: NSViewRepresentable {
    let take: @MainActor () -> Bool
    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.take = take }

    final class Catcher: NSView {
        var take: @MainActor () -> Bool = { false }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if event.keyCode == 53, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty, keyboardIsFree, take() { return true }
            return super.performKeyEquivalent(with: event)
        }

        /// Nothing has the keyboard, or a part of the view this lies behind does; a search box with words in it keeps its Esc, to clear them.
        private var keyboardIsFree: Bool {
            guard let window else { return false }
            guard let holder = window.firstResponder as? NSView else { return window.firstResponder === window }
            if let field = holder as? NSTextView, field.isFieldEditor, !field.string.isEmpty { return false }
            let seen = holder.convert(holder.visibleRect, to: nil)
            return convert(bounds, to: nil).contains(CGPoint(x: seen.midX, y: seen.midY))
        }
    }
}
#endif

/// The folded header's Documents icon: the tab, lit while its view is on screen.
struct FilesHeaderButton: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        let label = HeaderRules.documentsLabel(model.documentsCount)
        Button { if !model.documentsOpen { model.open(tab: .documents) } } label: { Image(systemName: model.documentsOpen ? "doc.text.fill" : "doc.text") }
            .buttonStyle(.borderless)
            .help(model.documentsOpen ? "\(label) (on screen)" : label)
            .accessibilityLabel(label)
            .accessibilityAddTraits(model.documentsOpen ? .isSelected : [])
            .accessibilityIdentifier("native-reader-files")
            .disabled(!model.canOpen(tab: .documents))
    }
}

/// The header's picker on the Documents view: every listed file, grouped as the list is; a very long list has a shorter menu (`DocBrowse.shortPicker`).
struct DocumentPicker: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        let list = model.documentList
        let current = model.currentDocument
        let title = current.map { DocFiles.displayName($0.doc) } ?? (model.groupsByTask ? "No file in a task folder" : "No file named")
        let short = DocBrowse.shortPicker(list.groups, count: list.entries.count, current: current?.id, home: list.group(of: current?.id))
        Menu {
            if list.groups.isEmpty { Button(title) {}.disabled(true) }
            if let short {
                if let home = short.home { section(home, files: short.files, current: current?.id) }
                if !short.others.isEmpty {
                    Section(DocBrowse.pickerOthers(byTask: list.byTask)) {
                        ForEach(short.others) { group in
                            Button(group.pickerTitle) { if let newest = group.files.first { model.showDocument(newest.id) } }
                        }
                    }
                }
                Button(DocBrowse.pickerRest(list.entries.count)) {}.disabled(true)
            } else {
                ForEach(list.groups) { group in section(group, files: group.files, current: current?.id) }
            }
        } label: {
            #if os(macOS)
            Text(verbatim: title).font(DocumentsStyle.name).lineLimit(1).truncationMode(.middle)
            #else
            HStack(spacing: 4) {
                Text(verbatim: title).font(DocumentsStyle.name).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            #endif
        }
        .menuStyle(.borderlessButton)
        .accessibilityIdentifier("native-reader-docs-picker")
    }

    private func section(_ group: DocBrowse.Group, files: [DocFiles.Entry], current: String?) -> some View {
        Section(group.pickerTitle) {
            ForEach(files) { entry in
                Toggle(DocBrowse.pickerName(entry, in: group, leader: model.documentLeader),
                       isOn: Binding(get: { entry.id == current }, set: { _ in model.showDocument(entry.id) }))
            }
        }
    }
}

/// One of the view's bordered buttons.
struct DocumentsPill: View {
    let label: String
    let help: String
    var on = false
    let id: String
    let action: () -> Void

    init(_ label: String, help: String, on: Bool = false, id: String, action: @escaping () -> Void) {
        self.label = label; self.help = help; self.on = on; self.id = id; self.action = action
    }

    var body: some View {
        Button(label, action: action)
            .buttonStyle(HeaderPillStyle(pressed: on))
            .fixedSize()
            .help(help)
            .accessibilityAddTraits(on ? .isSelected : [])
            .accessibilityIdentifier(id)
    }
}

/// A search box: the magnifying glass, the words, and the button that clears them. Escape clears too.
struct DocumentsSearchBox: View {
    let prompt: String
    @Binding var text: String
    let id: String
    var onSubmit: () -> Void = {}

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(DocumentsStyle.muted)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain).font(DocumentsStyle.text).autocorrectionDisabled()
                .onSubmit(onSubmit)
                .onKeyPress(.escape) {
                    guard !text.isEmpty else { return .ignored }
                    text = ""
                    return .handled
                }
                .accessibilityLabel(prompt)
                .accessibilityIdentifier(id)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(DocumentsStyle.muted).help("Clear the search").accessibilityLabel("Clear the search")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
    }
}

/// One row of a list: a mark or a symbol, a name, and a line under it.
struct DocumentRow: View {
    var mark = ""
    var symbol = ""
    let name: String
    var line = ""
    var help = ""
    var query = ""
    var current = false
    var dim = false
    var bad = false
    var chevron = false
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Group {
                    if symbol.isEmpty { Text(verbatim: mark).font(.system(size: 13)) } else { Image(systemName: symbol) }
                }
                .foregroundStyle(current ? DocumentsStyle.mark : DocumentsStyle.muted)
                .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text.marking(name, query: query).font(DocumentsStyle.name).lineLimit(2)
                        .foregroundStyle(current ? DocumentsStyle.mark : dim ? DocumentsStyle.muted : DocumentsStyle.ink)
                    if !line.isEmpty {
                        Text(verbatim: line).font(DocumentsStyle.line).foregroundStyle(bad ? DocumentsStyle.bad : DocumentsStyle.muted).lineLimit(1).truncationMode(.head)
                    }
                }
                Spacer(minLength: 0)
                if chevron { Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(DocumentsStyle.muted) }
            }
            .padding(.horizontal, 12).padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: DocumentsStyle.rowHeight, alignment: .leading)
            .background(current ? DocumentsStyle.wash : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

/// A line that stands where rows would.
struct DocumentsLine: View {
    let words: String
    var bad = false

    var body: some View {
        Text(verbatim: words).font(DocumentsStyle.text).foregroundStyle(bad ? DocumentsStyle.bad : DocumentsStyle.muted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 8)
    }
}
