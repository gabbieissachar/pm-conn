// `--ui-check` step for the fix of ROADMAP N171 (task native-reader-fx): a native reader check that starts with the Reader column already on the conversation of the
// agent it chooses must not lose the conversation it shows next to the pin that follows the choice (`NativeReaderCheck.follow`). The Watch check leaves the column in
// that state, and the check after it used to find its own conversation replaced. Everything is made up and runs in this process: a conversation of two turns in a
// temporary folder; nothing is read from the reader's server and nothing is sent.
//   CONN_UI_CHECK_ONLY=native-reader-fx ./run.sh --fixture --native-reader --ui-check     this step alone
// The whole sequence that showed the crash is `CONN_UI_CHECK_ONLY=native-reader,native-reader-asks,native-reader-watch,native-reader-folds`.
import SwiftUI
import AppKit
import ConnCore
import ConnReader

@MainActor
enum NativeReaderFxCheck {
    static let session = "00000000-0000-4000-8000-00000000fa01"

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader's pin step (made-up conversations only; run with --fixture)"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let reader = model.nativeReader
        let saved = (on: model.nativeReaderOn, web: model.showWeb, tab: model.webTab, source: reader.source)
        let shapes = FakeReaderData.fixtureSessions[0]
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-fx-\(getpid())")
        defer {
            reader.source = saved.source
            model.nativeReaderOn = saved.on; model.showWeb = saved.web; model.webTab = saved.tab
            try? FileManager.default.removeItem(at: dir)
        }
        model.nativeReaderOn = true
        if model.watchOn { model.watchOn = false }
        model.showWeb = true
        model.webTab = .reader
        guard let agent = model.snapshot.agents.first(where: { $0.sessionID == shapes }) else {
            report("native reader pin: the fixture has the agent of the shapes conversation", false, "no agent with session \(shapes)"); return
        }
        do { try FakeReaderData.write([.init(id: session, pane: "Pin", exchanges: FakeReaderData.exchanges(id: session, turns: 2, seed: 5))], to: dir.appendingPathComponent("live")) }
        catch { report("native reader pin: the made-up conversation is written", false, "\(error)"); return }

        // The column starts on another conversation and the choice of the agent brings it to the agent's: that shows the pin is live (without it this step
        // would pass on an app that pins nothing). Then the column is on the chosen agent's conversation, as the Watch check leaves it.
        reader.show(session: FakeReaderData.fixtureSessions[1])
        _ = await NativeReaderCheck.until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == FakeReaderData.fixtureSessions[1] }
        let startedElsewhere = reader.session == FakeReaderData.fixtureSessions[1]
        let onShapes = await NativeReaderCheck.follow(agent.id, session: shapes, model: model, wait: wait)
        // The next check's start: the same agent is chosen again, the column's own conversation is shown, and a second goes by. The pin of the choice must be over by
        // the time the conversation is shown, or it takes the column back to the agent's conversation.
        _ = await NativeReaderCheck.follow(agent.id, session: shapes, model: model, wait: wait)
        reader.source = FolderReaderSource(folder: dir.appendingPathComponent("live"))
        reader.show(session: session)
        _ = await NativeReaderCheck.until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == session && reader.turnCount == 2 }
        await wait(1.2)
        report("native reader pin: a conversation shown right after choosing the agent whose conversation the column is on stays shown (the pin of the choice is over first)",
               startedElsewhere && onShapes && reader.phase == .ready && reader.session == session && reader.turnCount == 2,
               "startedElsewhere=\(startedElsewhere) pinBroughtShapes=\(onShapes) phase=\(reader.phase) session=\(reader.session.map { String($0.suffix(4)) } ?? "nil") turns=\(reader.turnCount)")
    }
}
