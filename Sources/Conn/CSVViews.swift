// The Editor's views for a CSV or TSV file (README "CSV and TSV files in the Editor"): the bar with the Table / Text switch, the table, and the words in the status line. The drawing is in
// `CSVGridView`; what a tab keeps (the table, the widths, the selection) is in `CSVViewModel`.
import SwiftUI
import AppKit
import ConnCore

/// Puts the grid in a SwiftUI view.
struct CSVGridRep: NSViewRepresentable {
    let table: CSVViewModel
    /// Part of the value so that a new read of the file is a change SwiftUI sees (the model is one reference, and an unchanged value is not updated); the model also tells its grid directly.
    let version: Int

    func makeNSView(context: Context) -> CSVGridView {
        let grid = CSVGridView()
        grid.attach(table)
        return grid
    }

    func updateNSView(_ grid: CSVGridView, context: Context) {
        if grid.model !== table { grid.attach(table) } else { grid.refresh() }
    }

    static func dismantleNSView(_ grid: CSVGridView, coordinator: ()) { grid.detach() }
}

/// The strip above a CSV or TSV file: Table / Text, and what is wrong with the file when something is.
struct CSVBar: View {
    @ObservedObject var doc: TextFile
    @ObservedObject var model: EditorModel
    @ObservedObject var table: CSVViewModel

    var body: some View {
        let rendered = model.isRendered(doc)
        HStack(spacing: Space.sm) {
            Picker("View", selection: Binding(get: { rendered }, set: { model.setRendered($0, for: doc) })) {
                Text("Table").tag(true)
                Text("Text").tag(false)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(width: 140)
            .help("Draw this file as a table, or show the text itself to edit it (Shift+Cmd+V)")
            if rendered, let row = table.table?.unterminatedQuoteRow {
                Label(row == 0 ? "A quote in the header is never closed" : "A quote in row \(row) is never closed", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11)).foregroundStyle(.orange).labelStyle(.titleAndIcon)
                    .help("Everything after that quote is one cell, as a spreadsheet would read it. Look at the text to fix it.")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.md)
        .frame(height: 32)
    }
}

/// The table, with a note over it while it is being read, when the file is empty or has no rows, and when it could not be read.
struct CSVDocumentView: View {
    @ObservedObject var doc: TextFile
    @ObservedObject var model: EditorModel
    @ObservedObject var table: CSVViewModel

    var body: some View {
        ZStack {
            CSVGridRep(table: table, version: table.version)
            note
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear {
            table.show(doc)
            // The table takes the keyboard (the arrows move the selection) unless the file was opened from the Explorer, which keeps it.
            if model.consumeFocusOnAppear() { table.wantsKeyboard = true; table.grid?.takeKeyboard() }
        }
        .onReceive(doc.$text.dropFirst().debounce(for: .milliseconds(120), scheduler: RunLoop.main)) { _ in table.refresh(doc) }
    }

    @ViewBuilder private var note: some View {
        switch table.phase {
        case .loading:
            if table.showsProgress {
                VStack(spacing: Space.sm) {
                    ProgressView().controlSize(.small)
                    Text("Reading the table…").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
        case .failed(let why):
            VStack(spacing: Space.sm) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 22)).foregroundStyle(.orange)
                Text("Conn could not draw this file as a table").font(.system(size: 13, weight: .medium))
                Text(why).font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 320)
                Button("Show Text") { model.setRendered(false, for: doc) }
            }
            .padding(Space.xl).background(Color(nsColor: .textBackgroundColor))
        case .ready:
            if let t = table.table, t.isEmpty {
                VStack(spacing: Space.xs) {
                    Text("This file is empty").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                    Text("Switch to Text to type in it.").font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                .padding(Space.xl).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .textBackgroundColor))
            } else if let t = table.table, t.dataRowCount == 0 {
                Text("No rows below the header").font(.system(size: 12)).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center).padding(.top, CSVGridView.headerHeight).allowsHitTesting(false)
            }
        }
    }
}

/// "1,203 rows × 9 columns · 148 KB" in the footer of a table.
struct CSVCounts: View {
    @ObservedObject var table: CSVViewModel
    var body: some View {
        if let l = table.loaded {
            // An empty file has nothing to count, and its size would only say "Zero KB".
            Text(l.table.isEmpty ? table.countsText : "\(table.countsText) · \(table.sizeText)").monospacedDigit().help("The rows below the header, the widest row's cells, and the file's size")
        }
    }
}

/// The note under a big file's bar: the table of a file over the Editor's size limit is read from the disk (so it shows more than the first megabyte the text view has), up to a limit of its own.
struct CSVLargeBanner: View {
    @ObservedObject var doc: TextFile
    @ObservedObject var table: CSVViewModel

    var body: some View {
        if let l = table.loaded, l.table.isCut {
            HStack(spacing: 8) {
                Image(systemName: "info.circle.fill").foregroundStyle(.secondary)
                Text("Large file: the table shows the first \(table.rowsText), \(EditorPage.size(l.table.byteCount)) of \(EditorPage.size(l.fileBytes)), read-only.")
                    .font(.system(size: 12)).lineLimit(2)
                Spacer()
                Button("Reveal in Finder") { if let u = doc.url { NSWorkspace.shared.activateFileViewerSelecting([u]) } }
                Button("Open in Default App") { if let u = doc.url { NSWorkspace.shared.open(u) } }
            }
            .padding(.horizontal, 12).padding(.vertical, Space.xs).background(Color.secondary.opacity(0.12))
        }
    }
}
