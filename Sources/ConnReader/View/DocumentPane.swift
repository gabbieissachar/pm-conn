// The Documents view's file (parity slice Q10): its buttons, the line saying where it is, and what it holds: a markdown file in the reader's text view
// with its contents list, a code or text file with line numbers, a picture, or a sentence saying why there is nothing. An HTML page is not drawn here yet.
// Foundation and SwiftUI, with AppKit or UIKit for the picture: macOS and iOS.
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct DocumentPane: View {
    @ObservedObject var model: ReaderModel
    let wide: Bool
    let contentsBeside: Bool
    @State private var copiedPath: String?

    init(model: ReaderModel, wide: Bool, contentsBeside: Bool) {
        self.model = model
        self.wide = wide
        self.contentsBeside = contentsBeside
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let entry = model.currentDocument {
                buttons(entry)
                meta(entry.doc)
                Divider()
                content(entry.doc).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func buttons(_ entry: DocFiles.Entry) -> some View {
        let file = entry.doc
        return FlowLayout(spacing: 4) {
            if !wide {
                DocumentsPill("\u{2039} Files (\(model.listedDocuments.count))", help: "The files this session names", id: "native-reader-docs-list") { model.showDocumentList() }
            }
            if model.turnBehind != nil {
                DocumentsPill("\u{2190} Back to the turn", help: "The turn whose reply named this file", id: "native-reader-docs-back") { model.backToTurn() }
            }
            if model.canMessageAboutDocument {
                DocumentsPill("Message about this file", help: DocBrowse.messageHelp(kind: DocBrowse.kind(of: file)), id: "native-reader-docs-message") { model.messageAboutDocument() }
            }
            if model.canOpenInEditor(file) {
                DocumentsPill("Open in editor", help: "Open \(file.path) in your editor", id: "native-reader-docs-editor") { model.openInEditor() }
            }
            if !file.path.isEmpty {
                DocumentsPill(copiedPath == file.path ? "Copied" : "Copy path", help: "Copy \(file.path)", id: "native-reader-docs-copy-path") {
                    model.copyDocumentPath()
                    copiedPath = file.path
                    Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copiedPath = nil }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
    }

    private func meta(_ file: DocumentRef) -> some View {
        let framed = ["html", "image"].contains(DocBrowse.kind(of: file))
        let line = model.documentLine(file, DocBrowse.metaLine(dir: file.dir, name: file.name, changed: framed ? "" : TurnTextMaker.when(file.mtime)))
        return Text(verbatim: line).font(DocumentsStyle.line).foregroundStyle(DocumentsStyle.muted).lineLimit(2).truncationMode(.head)
            .textSelection(.enabled)
            .help(model.documentLine(file, "\(file.dir)/\(file.name)"))
            .padding(.horizontal, 12).padding(.bottom, 4)
            .accessibilityIdentifier("native-reader-docs-meta")
    }

    @ViewBuilder private func content(_ file: DocumentRef) -> some View {
        switch model.documentContent {
        case .empty:
            EmptyView()
        case .opening:
            DocumentsLine(words: "Opening\u{2026}")
        case .markdown:
            markdown
        case .source(let contents):
            SourceView(contents: contents) { model.documentController.copyText(toPasteboard: contents.text) }.id(file.id)
        case .note(let words):
            DocumentsLine(words: words).accessibilityIdentifier("native-reader-docs-note")
        case .picture(let address, let data):
            PictureView(address: address, data: data, canOpenAlone: model.canOpenAlone(file), reload: model.reloadDocument, openAlone: model.openAlone).id(file.id)
        case .page:
            VStack(alignment: .leading, spacing: 8) {
                // Another machine's page cannot be opened alone from here: the web reader shows it.
                DocumentsLine(words: DocBrowse.machine(ofID: file.id).map { "An HTML page of \(FarRules.label(of: $0, in: model.machines)) is not shown here. Open it from the web reader page." }
                              ?? "An HTML page is not shown here yet.")
                if model.canOpenAlone(file) {
                    DocumentsPill("Open alone", help: "The file by itself, in the browser", id: "native-reader-docs-alone") { model.openAlone() }.padding(.horizontal, 12)
                }
            }
        case .failed(let words):
            VStack(alignment: .leading, spacing: 8) {
                DocumentsLine(words: words).accessibilityIdentifier("native-reader-docs-failed")
                DocumentsPill("Reload", help: "Read the file again from disk", id: "native-reader-docs-reload") { model.reloadDocument() }.padding(.horizontal, 12)
            }
        }
    }

    // MARK: A markdown file and its contents list

    @ViewBuilder private var markdown: some View {
        let text = ReaderHost(controller: model.documentController).accessibilityIdentifier("native-reader-docs-text")
        if contentsBeside {
            HStack(alignment: .top, spacing: 0) {
                text
                Divider()
                ScrollView { contents }.frame(width: DocumentsStyle.contentsWidth)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Button { model.setContentsOpen(!model.contentsOpen) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: model.contentsOpen ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                        Text(verbatim: "Contents (\(model.documentHeadings.count))").font(DocumentsStyle.name)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("native-reader-docs-contents")
                if model.contentsOpen {
                    ScrollView { contents }.frame(maxHeight: DocumentsStyle.contentsFoldHeight).fixedSize(horizontal: false, vertical: model.documentHeadings.count < 9)
                }
                Divider()
                text
            }
        }
    }

    private var contents: some View {
        let rows = DocBrowse.contents(levels: model.documentHeadings.map(\.level))
        return VStack(alignment: .leading, spacing: 0) {
            if rows.isEmpty { DocumentsLine(words: "This file has no headings.") }
            ForEach(rows.indices, id: \.self) { i in
                let row = rows[i]
                if model.documentHeadings.indices.contains(row.heading) {
                    let current = model.documentHeading == row.heading
                    Button { model.jump(toHeading: row.heading) } label: {
                        Text(verbatim: model.documentHeadings[row.heading].words)
                            .font(row.indent >= 2 ? DocumentsStyle.subLink : DocumentsStyle.link).fontWeight(current ? .semibold : .regular)
                            .foregroundStyle(current ? DocumentsStyle.mark : DocumentsStyle.muted)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 8 + 12 * CGFloat(row.indent)).padding(.trailing, 8).padding(.vertical, 4)
                            .background(current ? DocumentsStyle.wash : Color.clear)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(current ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// A code or text file: what it is, how long, a Copy button for the whole of it, and its lines with their numbers. The lines are drawn a hundred at a
/// time, so a long file draws what is on screen; a selection stays within one such run. No syntax colours yet.
struct SourceView: View {
    let contents: FileContents
    let copy: () -> Void
    @State private var copied = false
    private static let chunk = 100

    var body: some View {
        let lines = DocBrowse.sourceLines(contents.text)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(verbatim: contents.kind == "code" ? (contents.label.isEmpty ? "Code" : contents.label) : "Plain text").font(DocumentsStyle.name)
                Text(verbatim: "\(DocBrowse.lineWords(lines.count)) \u{00B7} \(DocBrowse.sizeText(contents.size))").font(DocumentsStyle.line).foregroundStyle(DocumentsStyle.muted)
                Spacer(minLength: 4)
                DocumentsPill(copied ? "Copied" : "Copy", help: "Copy the whole file, exactly as it is on disk", id: "native-reader-docs-copy-file") {
                    copy()
                    copied = true
                    Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 4)
            Divider()
            if lines.isEmpty {
                DocumentsLine(words: "This file is empty.")
            } else {
                GeometryReader { g in
                    ScrollView([.vertical, .horizontal]) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(0..<((lines.count + Self.chunk - 1) / Self.chunk), id: \.self) { i in
                                run(lines, from: i * Self.chunk)
                            }
                        }
                        .padding(.vertical, 8).padding(.trailing, 8)
                        .frame(minWidth: g.size.width, minHeight: g.size.height, alignment: .topLeading)
                    }
                }
                .accessibilityIdentifier("native-reader-docs-source")
            }
        }
    }

    private static func numberWidth(_ total: Int) -> CGFloat {
        let size = CGFloat(PageTokens.Size.pre)
        #if os(macOS)
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        #else
        let font = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        #endif
        return ceil((DocBrowse.numberCell(total, of: total) as NSString).size(withAttributes: [.font: font]).width)
    }

    /// The numbers are a text of their own, so a selection of the lines holds no number. Each of its lines repeats the code line, clear and clipped
    /// away, so a line that takes a taller font is as tall in both columns.
    private func run(_ lines: [String], from first: Int) -> some View {
        let last = min(first + Self.chunk, lines.count)
        var numbers = AttributedString()
        for i in first..<last {
            var number = AttributedString(DocBrowse.numberCell(i + 1, of: lines.count))
            number.foregroundColor = DocumentsStyle.muted
            var unseen = AttributedString(lines[i] + (i + 1 < last ? "\n" : ""))
            unseen.foregroundColor = Color.clear
            numbers += number + unseen
        }
        return HStack(alignment: .top, spacing: 0) {
            Text(numbers)
                .fixedSize()
                .frame(width: Self.numberWidth(lines.count), alignment: .leading)
                .clipped()
                .allowsHitTesting(false)
                .padding(.horizontal, 8)
                .background(DocumentsStyle.paper)
                .visualEffect { numbers, proxy in numbers.offset(x: max(0, -proxy.frame(in: .scrollView).minX)) }
                .zIndex(1)
                .accessibilityHidden(true)
            Text(verbatim: lines[first..<last].joined(separator: "\n"))
                .textSelection(.enabled)
        }
        .font(DocumentsStyle.code)
        .fixedSize(horizontal: true, vertical: true)
    }
}

/// A picture: fitted to the width, or at its own size. The line above says it is as on disk now.
struct PictureView: View {
    let address: FileAddress
    let data: Data
    let canOpenAlone: Bool
    let reload: () -> Void
    let openAlone: () -> Void
    @State private var full = false
    @State private var picture: (image: Image, width: Int, height: Int)?
    @State private var read = false
    /// The width a fitted picture has, to tell one that is already at its own size.
    @State private var room: CGFloat = 0

    /// Fitted, a picture no wider than the room is at its own size already, so there is nothing to change (the page's `nozoom`).
    private var atOwnSize: Bool { !full && room > 0 && CGFloat(picture?.width ?? 0) <= room }
    private var zoomHelp: String {
        if atOwnSize { return "The picture is already at its own size" }
        return full ? "Fit the picture to the width of the screen" : "Show the picture at its own size, scrolling both ways"
    }
    private func zoom() { if !atOwnSize { full.toggle() } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FlowLayout(spacing: 4) {
                DocumentsPill("Reload", help: "Read the file again from disk: the agent may have changed it since it was opened", id: "native-reader-docs-reload", action: reload)
                DocumentsPill(full ? "Fit width" : "Full size", help: zoomHelp, on: full, id: "native-reader-docs-zoom", action: zoom).disabled(atOwnSize)
                if canOpenAlone { DocumentsPill("Open alone", help: "The file by itself, in its own app", id: "native-reader-docs-alone", action: openAlone) }
            }
            .padding(.horizontal, 12).padding(.vertical, 4)
            if let picture {
                Text(verbatim: DocBrowse.pictureLine(changed: TurnTextMaker.when(address.mtime), size: address.size, width: picture.width, height: picture.height))
                    .font(DocumentsStyle.line).foregroundStyle(DocumentsStyle.muted).padding(.horizontal, 12).padding(.bottom, 4)
                GeometryReader { g in
                    ScrollView(full ? [.vertical, .horizontal] : .vertical) {
                        picture.image.resizable().aspectRatio(contentMode: .fit)
                            .frame(width: full ? CGFloat(picture.width) : min(CGFloat(picture.width), g.size.width - 24))
                            .contentShape(Rectangle())
                            .onTapGesture(perform: zoom)
                            .padding(12)
                    }
                    .onAppear { room = g.size.width - 24 }
                    .onChange(of: g.size.width) { _, width in room = width - 24 }
                }
                .accessibilityIdentifier("native-reader-docs-picture")
            } else if read {
                DocumentsLine(words: "The picture could not be shown: the file may be damaged, or no longer there.")
            }
        }
        .onAppear(perform: decode)
        .onChange(of: data) { _, _ in decode() }
    }

    private func decode() {
        read = true
        #if os(macOS)
        guard let native = NSImage(data: data) else { picture = nil; return }
        let pixels = native.representations.first
        let width = pixels.map(\.pixelsWide).flatMap { $0 > 0 ? $0 : nil } ?? Int(native.size.width)
        let height = pixels.map(\.pixelsHigh).flatMap { $0 > 0 ? $0 : nil } ?? Int(native.size.height)
        picture = (Image(nsImage: native), width, height)
        #else
        guard let native = UIImage(data: data) else { picture = nil; return }
        picture = (Image(uiImage: native), Int(native.size.width * native.scale), Int(native.size.height * native.scale))
        #endif
    }
}
