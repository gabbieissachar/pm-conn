// `--ui-check` step for a starred reader session that no agent runs (a Craft Anything build): its name, its place in Cmd+K and the Watch bar, and the column it takes.
//
//   CONN_UI_CHECK_ONLY=starred-watch ./run.sh --fixture --ui-check     the steps alone (also part of the full --ui-check, after the starred row's)
//
// The reader writes `stars.json` and `glance.json`; a fixture launch reads scratch copies of the invented ones (run.sh makes them in the fixture folder under /tmp, never the bundle's), so
// this step writes the files the way the reader does: a star for a Craft Anything build, and its conversation in the glance feed with the title the reader gives it. Nothing here reaches
// the real reader, any agent, or the system: no pointer or key event is sent. SwiftUI builds no accessibility tree for an inert background window (see StarredBarCheck), so the
// steps read the model the views draw from: the chip's name, the rows Cmd+K and the Watch bar list (`starredWithoutAgent`, which both use), and the columns Watch holds.
import SwiftUI
import ConnCore

@MainActor
enum StarredWatchCheck {
    static let craft = "7d835d94-d2b2-4341-b4b8-9164508ec1c6"
    static let title = "Craft Anything · simple-gardenplan"

    private static func json(_ url: URL) -> [String: Any]? { (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
    private static func write(_ object: [String: Any], to url: URL) { if let d = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) { try? d.write(to: url, options: .atomic) } }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture else { print("ui-check: SKIP starred-watch (it writes the stars and glance files, so it runs on the fixture's scratch copies only: --fixture)"); return }
        let starsFile = model.stars.starsFile
        guard let glanceFile = model.stars.glanceFile, !starsFile.path.hasPrefix(Bundle.main.bundlePath), !glanceFile.path.hasPrefix(Bundle.main.bundlePath) else {
            report("starred-watch: the stars and the glance feed are scratch copies, not the bundle's", false, "stars=\(starsFile.path) glance=\(model.stars.glanceFile?.path ?? "-")")
            return
        }
        let savedStars = try? Data(contentsOf: starsFile), savedGlance = try? Data(contentsOf: glanceFile)
        let savedWatch = model.watchOn, savedMode = model.mode, savedWeb = model.showWeb, savedTab = model.webTab
        defer {
            if let d = savedStars { try? d.write(to: starsFile, options: .atomic) }
            if let d = savedGlance { try? d.write(to: glanceFile, options: .atomic) }
            model.stars.refresh()
        }
        model.mode = .agent; model.showWeb = true; model.webTab = .reader
        model.stars.resetOrder()

        // The reader starred a Craft Anything build and wrote its conversation in the glance feed, as it does for any listed session: no pane, the project's name in `title`.
        var stars = json(starsFile) ?? ["version": 1, "rev": 0, "stars": []]
        let before = (stars["stars"] as? [[String: Any]]) ?? []
        stars["stars"] = [["conv": craft, "starred": Date().timeIntervalSince1970] as [String: Any]] + before
        stars["rev"] = ((stars["rev"] as? Int) ?? 0) + 1
        write(stars, to: starsFile)
        var feed = json(glanceFile) ?? ["version": 1, "as_of": 0, "conversations": []]
        let conversations = (feed["conversations"] as? [[String: Any]]) ?? []
        feed["conversations"] = conversations + [["id": craft, "ids": [craft], "home": "craft-anything", "where": "simple-gardenplan", "title": title,
                                                   "last": Date().timeIntervalSince1970, "open_asks": 0, "ask": NSNull(), "pane": NSNull()] as [String: Any]]
        write(feed, to: glanceFile)
        model.stars.refresh()
        await wait(0.3)

        let names = model.agentNamesBySession
        report("a starred Craft Anything build is named by its project, not by the start of its id", model.stars.label(for: craft, agentNames: names) == title,
               "label=\(model.stars.label(for: craft, agentNames: names)) order=\(model.stars.order.count)")
        report("no agent runs it", model.agent(forSession: craft) == nil, "agent=\(model.agent(forSession: craft)?.name ?? "-")")

        // What Cmd+K and the Watch bar list: the starred sessions no agent runs, and only those, in the row's order.
        let offered = model.starredWithoutAgent
        let expected = model.stars.order.filter { model.agent(forSession: $0) == nil }
        report("Cmd+K and the Watch bar offer exactly the starred sessions no agent runs, in the row's order, by their chip names",
               offered.map(\.conv) == expected && offered.first?.conv == craft && offered.first?.label == title && !offered.isEmpty,
               "offered=\(offered.map { $0.conv.prefix(8) }) expected=\(expected.map { $0.prefix(8) })")
        let withAgent = model.stars.order.filter { model.agent(forSession: $0) != nil }
        report("a star an agent runs is not offered again (the sidebar places it)", !withAgent.isEmpty && withAgent.allSatisfy { c in !offered.contains { $0.conv == c } }, "withAgent=\(withAgent.count)")
        report("the Cmd+K query finds it by a part of its name, by the word starred, and not by another word",
               StarredChoices.matching(offered, query: "garden").map(\.conv) == [craft] && StarredChoices.matching(offered, query: "STARRED").count == offered.count
                   && StarredChoices.matching(offered, query: "no such session").isEmpty,
               "garden=\(StarredChoices.matching(offered, query: "garden").count) starred=\(StarredChoices.matching(offered, query: "starred").count)")

        // Placing it in Watch: the column rule, as for an agent. Its column says what it is and that no agent runs it (WatchView's header).
        model.watch.forgetEverything()
        model.setWatchCount(2)
        model.watchOn = true
        await wait(1)
        let placed = model.watch.open(session: craft)
        await wait(1)
        if let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"].map({ URL(fileURLWithPath: $0) }) { await Capture.window(to: dir.appendingPathComponent("starred-watch.png")) }
        let inColumns = model.watch.layout.sessions.contains { WatchLayout.same($0, craft) }
        report("Watch places it in a column by the column rule", placed != nil && inColumns, "placement=\(String(describing: placed)) columns=\(model.watch.layout.sessions.map { $0.prefix(8) })")
        let header = model.agent(forSession: craft)?.name ?? model.stars.label(for: craft, agentNames: model.agentNamesBySession)
        report("its column is headed by the project's name", header == title, "header=\(header)")
        // The menu's and the switcher's action is `openStarred`, which in Watch is the same call: a second pick keeps the column it has.
        model.openStarred(craft)
        report("choosing it again keeps its column (the column rule: already open)", model.watch.layout.sessions.filter { WatchLayout.same($0, craft) }.count == 1, "columns=\(model.watch.layout.sessions.map { $0.prefix(8) })")

        // Unstarred in the reader's picker, it leaves the list at the next look at the file.
        stars["stars"] = before
        stars["rev"] = ((stars["rev"] as? Int) ?? 0) + 1
        write(stars, to: starsFile)
        model.stars.refresh()
        report("a star taken away in the reader leaves the list", !model.starredWithoutAgent.contains { $0.conv == craft }, "offered=\(model.starredWithoutAgent.map { $0.conv.prefix(8) })")

        model.watch.forgetEverything()
        model.setWatchCount(WatchLayout.defaultCount)
        model.watchOn = savedWatch; model.mode = savedMode; model.showWeb = savedWeb; model.webTab = savedTab
        await wait(0.5)
    }
}
