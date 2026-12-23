// The native reader's SwiftUI chrome (decision NR1=a): the page's header (`ReaderHeader.swift`), the conversation's text view, and a place at the bottom
// for the message bar: slice D1's `MessageBarSlot` draws it when the model has one, and the caller may pass a view of its own besides.
import SwiftUI

public struct ReaderView<Bar: View>: View {
    @ObservedObject var model: ReaderModel
    let bar: Bar
    /// False where the caller draws the message bar itself, below this view (a hidden Watch column covers the text and leaves the bar sharp).
    let drawsBar: Bool

    public init(model: ReaderModel, drawsBar: Bool = true, @ViewBuilder bottomBar: () -> Bar) {
        self.model = model
        self.drawsBar = drawsBar
        self.bar = bottomBar()
    }

    public var body: some View {
        GeometryReader { outer in
        VStack(spacing: 0) {
            ReaderHeader(model: model, height: outer.size.height)
            Divider()
            ZStack {
                ReaderHost(controller: model.controller)
                    .opacity(model.phase == .ready && !model.documentsOpen ? 1 : 0)
                    .allowsHitTesting(!model.documentsOpen)
                    .accessibilityHidden(model.documentsOpen)
                    .accessibilityIdentifier("native-reader-text")
                notice
                if model.newReply && model.phase == .ready && !model.documentsOpen {
                    VStack { Spacer(); NewReplyPill { model.showLatest() }.padding(.bottom, 12) }
                }
                DocumentsView(model: model)
                StepSheetView(model: model)
                MarksOverlay(model: model)
                AnswerSheetView(sheet: model.answerSheet)
                GeometryReader { g in
                    ReaderHeaderNote(model: model, choice: model.headerChoice, copy: model.copyOnSelect, width: g.size.width).frame(width: g.size.width, alignment: .center)
                }
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            bar
            if drawsBar { MessageBarSlot(model: model) }
        }
        #if os(macOS)
        .background(SearchKeys(model: model))  // Cmd+F, Shift+Cmd+F, Cmd+G: the page's search keys (Q5 part B)
        #endif
        }
    }

    @ViewBuilder private var notice: some View {
        if let n = model.notice {
            VStack(spacing: 8) {
                if n.spinner { ProgressView() }
                ForEach(n.lines, id: \.self) { line in
                    Text(line).font(.system(size: CGFloat(PageTokens.Size.body))).foregroundStyle(PageTokens.swiftUI("muted")).multilineTextAlignment(.center)  // the page's `.empty`
                        .accessibilityIdentifier(model.phase == .missing ? "native-reader-missing" : "native-reader-empty")
                }
                if n.retry { Button("Try Again") { model.reload() } }
            }
            .padding(24)
        }
    }
}

extension ReaderView where Bar == EmptyView {
    public init(model: ReaderModel, drawsBar: Bool = true) { self.init(model: model, drawsBar: drawsBar) { EmptyView() } }
}
