// The Reader column with the native reader (ROADMAP L2, README "The native reader"): the starred row as over the web page, then the
// shared reader view (ConnReader), with the same notices the web page has (no conversation yet, privacy mode). The bottom of the
// reader is the message bar's place; slice A leaves it empty.
import SwiftUI
import ConnCore
import ConnReader

struct NativeReaderColumn: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var model: ReaderModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                StarredBar(starred: app.stars, ext: app.ext, shown: model.session)
                Button { model.reload() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help("Reload")
            }
            .padding(.horizontal, 12).frame(height: 32)
            Divider()
            ZStack {
                ReaderView(model: model)
                if app.readerHasNoTranscript { NoTranscriptNotice(agentName: app.selectedAgent?.name ?? "This agent", machine: app.noTranscriptMachine) }
                if app.privacy { Rectangle().fill(Color(nsColor: .windowBackgroundColor)); Label("Privacy mode", systemImage: "eye.slash").foregroundStyle(.secondary) }
            }
        }
        .accessibilityIdentifier("native-reader-column")
        // The two covers above hide the bar and its mic: dictation must not go on under them.
        .onChange(of: app.privacy || app.readerHasNoTranscript, initial: true) { _, covered in model.bar?.dictation?.covered = covered }
        // The column appears after the agent was chosen: show its conversation at once.
        .onAppear { app.pinReader(); app.startReaderWarmer() }
    }
}
