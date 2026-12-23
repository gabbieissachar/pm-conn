// The Editor's views for a markdown file (README "Markdown files in the Editor"): the bar with the Rendered / Source switch and the Contents button, the rendered page beside its contents list,
// and the contents list itself. The drawing is in the web view (`MarkdownViewBox`); the list is native, so it follows the Explorer's look, the keyboard and VoiceOver.
import SwiftUI
import WebKit
import ConnCore

/// The container the Editor's one web view is moved into. SwiftUI makes a new one for every file that is shown and keeps the old one around until it is gone, and an update of the old one must not
/// take the web view back from the new: a host takes it only while it is in a window, and the web view is never left in one that has been removed.
final class MarkdownHostView: NSView {
    let web: WKWebView
    init(web: WKWebView) { self.web = web; super.init(frame: .zero); claim() }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window != nil { claim() } }
    func claim() {
        guard web.superview !== self else { return }
        web.removeFromSuperview()
        web.frame = bounds
        web.autoresizingMask = [.width, .height]
        addSubview(web)
    }
}

/// Puts the box's web view in a SwiftUI view.
struct MarkdownWebRep: NSViewRepresentable {
    let box: MarkdownViewBox
    func makeNSView(context: Context) -> MarkdownHostView { MarkdownHostView(web: box.webView) }
    func updateNSView(_ v: MarkdownHostView, context: Context) { if v.window != nil { v.claim() } }
}

/// The strip above a markdown file: Rendered / Source, and the Contents button while the file is drawn.
struct MarkdownBar: View {
    @ObservedObject var doc: TextFile
    @ObservedObject var model: EditorModel
    @ObservedObject var box: MarkdownViewBox

    var body: some View {
        GeometryReader { geo in
            let rendered = model.isRendered(doc)
            let placement = MarkdownLayout.contents(columnWidth: geo.size.width)
            HStack(spacing: Space.sm) {
                Picker("View", selection: Binding(get: { rendered }, set: { model.setRendered($0, for: doc) })) {
                    Text("Rendered").tag(true)
                    Text("Source").tag(false)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(width: 164)
                .help("Draw this file as formatted text, or show the markdown itself (Shift+Cmd+V)")
                if rendered, doc.kind == .large || doc.kind == .text, box.truncated {
                    Text("Start of the file only").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if rendered {
                    Button {
                        if case .popover = placement { model.markdownContentsPopover.toggle() } else { model.markdownContentsShown.toggle() }
                    } label: {
                        Label("Contents", systemImage: "list.bullet.indent").font(.system(size: 11.5)).labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(contentsOn(placement) ? Color.accentColor : Color.secondary)
                    .help(box.headings.isEmpty ? "This file has no headings" : "Show or hide the list of headings")
                    .accessibilityLabel("Contents")
                    .accessibilityValue(contentsOn(placement) ? "shown" : "hidden")
                    .popover(isPresented: $model.markdownContentsPopover, arrowEdge: .bottom) {
                        MarkdownContentsPanel(box: box, onPick: { model.markdownContentsPopover = false }).frame(width: 288, height: min(440, max(140, CGFloat(box.headings.count) * 26 + 70)))
                    }
                }
            }
            .padding(.horizontal, Space.md)
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(height: 32)
    }

    private func contentsOn(_ placement: MarkdownLayout.Placement) -> Bool {
        if case .popover = placement { return model.markdownContentsPopover }
        return model.markdownContentsShown
    }
}

/// The rendered file: the page, and beside it the contents list when the column is wide enough and the list is on.
struct MarkdownDocumentView: View {
    @ObservedObject var doc: TextFile
    @ObservedObject var model: EditorModel
    @ObservedObject var box: MarkdownViewBox

    var body: some View {
        VStack(spacing: 0) {
            if box.findShown {
                MarkdownFindBar(box: box)
                Divider()
            }
            GeometryReader { geo in
                let placement = MarkdownLayout.contents(columnWidth: geo.size.width)
                HStack(spacing: 0) {
                    ZStack {
                        MarkdownWebRep(box: box)
                        // While another file's page is still on screen, or none is, the page is covered, so a tab switch never shows the wrong text.
                        if box.displayedDoc != doc.id { pageCover }
                    }
                    if model.markdownContentsShown, case .side(let width) = placement {
                        Rectangle().fill(Color.primary.opacity(0.10)).frame(width: 1)
                        MarkdownContentsPanel(box: box).frame(width: CGFloat(width))
                    }
                }
            }
        }
        .onAppear {
            box.show(doc)
            // The page takes the keyboard (space and the arrows scroll it) unless the file was opened from the Explorer, which keeps it.
            if model.consumeFocusOnAppear() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { box.focus() } }
        }
        .onReceive(doc.$text.dropFirst().debounce(for: .milliseconds(120), scheduler: RunLoop.main)) { _ in box.refresh(doc) }
    }

    @ViewBuilder private var pageCover: some View {
        ZStack {
            Color(nsColor: .textBackgroundColor)
            if case .failed(let why) = box.phase {
                VStack(spacing: Space.sm) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 22)).foregroundStyle(.orange)
                    Text("Conn could not draw this file").font(.system(size: 13, weight: .medium))
                    Text(why).font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 320)
                    Button("Show Source") { model.setRendered(false, for: doc) }
                }
                .padding(Space.xl)
            }
        }
    }
}

/// The headings of the file: a click goes to one, the one at the top of the page is marked and kept in view.
struct MarkdownContentsPanel: View {
    @ObservedObject var box: MarkdownViewBox
    var onPick: (() -> Void)?
    /// Where the mark was last, so a step to the next heading scrolls the least and a long jump puts the new one in the middle.
    @State private var lastIndex: Int?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.sm) {
                Text("CONTENTS").font(.system(size: 11, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
                Spacer()
                if !box.headings.isEmpty { Text("\(box.headings.count)").font(.system(size: 11)).foregroundStyle(.tertiary) }
            }
            .padding(.horizontal, Space.md).frame(height: 28)
            Divider()
            if box.headings.isEmpty {
                VStack(spacing: Space.xs) {
                    Text(box.displayedDoc == nil ? "" : "No headings").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    Text(box.displayedDoc == nil ? "" : "Lines that start with # make a list of contents.").font(.system(size: 11)).foregroundStyle(.tertiary).multilineTextAlignment(.center)
                }
                .padding(Space.lg).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                let shallowest = box.headings.map(\.level).min() ?? 1
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(box.headings) { h in
                                MarkdownContentsRow(heading: h, indent: MarkdownLayout.indent(level: h.level, shallowest: shallowest), current: box.currentHeading == h.id) {
                                    box.jump(to: h.id)
                                    onPick?()
                                }
                                .id(h.id)
                            }
                        }
                        .padding(.vertical, Space.xs).padding(.horizontal, Space.xs)
                    }
                    // Kept in view as the page moves: the least scroll that shows it (no animation: it is asked for at every heading the page passes).
                    .onChange(of: box.currentHeading) { _, id in
                        guard let id = id, let index = box.headings.firstIndex(where: { $0.id == id }) else { return }
                        if let last = lastIndex, abs(index - last) <= 1 { proxy.scrollTo(id) } else { proxy.scrollTo(id, anchor: .center) }
                        lastIndex = index
                    }
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
    }
}

struct MarkdownContentsRow: View {
    let heading: MarkdownHeading
    let indent: Int
    let current: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(heading.text.isEmpty ? "(empty heading)" : heading.text)
                    .font(.system(size: 12, weight: current || heading.level == 1 ? .semibold : .regular))
                    .foregroundStyle(current ? Color.primary : heading.level <= 2 ? Color.primary.opacity(0.85) : Color.secondary)
                    .lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.leading, Space.sm + CGFloat(indent) * Space.md).padding(.trailing, Space.sm).padding(.vertical, Space.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(current ? Color.accentColor.opacity(0.16) : hovered ? Color.primary.opacity(0.06) : Color.clear)
            }
            .overlay(alignment: .leading) {
                if current { Capsule().fill(Color.accentColor).frame(width: 2).padding(.vertical, Space.xs).padding(.leading, 2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("\(heading.text), heading level \(heading.level)")
        .accessibilityAddTraits(current ? .isSelected : [])
        .help(heading.text)
    }
}

/// "12 headings" in the footer of a rendered file.
struct MarkdownHeadingCount: View {
    @ObservedObject var box: MarkdownViewBox
    let doc: TextFile
    var body: some View {
        if box.displayedDoc == doc.id, !box.headings.isEmpty { Text("\(box.headings.count) heading\(box.headings.count == 1 ? "" : "s")") }
    }
}

/// Find in the rendered page: a field, Previous and Next, and "Not found". Return goes to the next match, Esc closes the bar.
struct MarkdownFindBar: View {
    @ObservedObject var box: MarkdownViewBox
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Space.sm) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
            TextField("Find in this file", text: $box.findText)
                .textFieldStyle(.plain).font(.system(size: 12.5)).focused($focused)
                .onSubmit { Task { await box.find() } }
                .onExitCommand { box.hideFind() }
                .onChange(of: box.findText) { _, _ in Task { await box.find() } }
            if box.findMissing { Text("Not found").font(.system(size: 11)).foregroundStyle(.orange) }
            Button { Task { await box.find(backwards: true) } } label: { Image(systemName: "chevron.up") }.buttonStyle(.borderless).help("Previous match (Shift+Cmd+G)").disabled(box.findText.isEmpty)
            Button { Task { await box.find() } } label: { Image(systemName: "chevron.down") }.buttonStyle(.borderless).help("Next match (Cmd+G)").disabled(box.findText.isEmpty)
            Button("Done") { box.hideFind() }.controlSize(.small).help("Close the Find bar (Esc)")
        }
        .padding(.horizontal, Space.md).frame(height: 28)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
        .onAppear { focused = true }
        .onChange(of: box.findFocusToken) { _, _ in focused = true }
    }
}
