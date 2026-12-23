// Where a build can add to Conn without changing a file of this repository.
//
// Every hook below does nothing here, so Conn is complete as it is. An optional part is a folder `Sources/Conn/Parts/<Name>`, which Package.swift leaves out unless CONN_PARTS names it. A
// part has one subclass in that folder, named for the Objective-C runtime after the part,
//
//     @objc(ConnExtension_Name) final class MyExtension: ConnExtension { ... }
//
// which is found by that name at launch (the app's `parts.txt` says which parts the build has), and its overrides take the hooks' place. Several parts in one build share the hooks
// (`ExtensionGroup`). So a part is only ever added files, and an update of this repository merges under it without a conflict (docs/EXTENDING.md). Keep the hooks few and general: a hook
// names a place in Conn, never what somebody puts there.
import SwiftUI
import ConnCore

/// A command-line option an extension reads (`AppConfig.extensionFlags`).
struct ExtensionFlag {
    var takesValue = false
    /// True for an option that drives the launch from a script: the launch then counts as a scripted one (`AppConfig.isScriptedLaunch`).
    var scripted = false
}

/// A row or a chip an extension draws in one of Conn's lists.
struct ExtensionItem: Identifiable {
    let id: String
    let view: AnyView
    var open: () -> Void = {}
}

/// A menu of the menu bar.
struct ExtensionMenu {
    let title: String
    let items: AnyView
}

/// Links that a Watch column hands to the extension instead of following them: the host, and a regular expression the path must match.
struct ExtensionLinkRule {
    let host: String
    let path: String

    func matches(_ url: URL) -> Bool { url.host == host && url.path.range(of: path, options: .regularExpression) != nil }
}

@MainActor
class ConnExtension: NSObject, ObservableObject {
    /// The optional parts this app was built with, by name and sorted (build.sh writes the file).
    nonisolated static let partNames: [String] = {
        let file = Bundle.main.url(forResource: "parts", withExtension: "txt")
        return (file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "").split(whereSeparator: \.isNewline).map(String.init)
    }()
    /// The class of a part, by the part's name.
    nonisolated static func kind(of part: String) -> ConnExtension.Type? { NSClassFromString("ConnExtension_" + part) as? ConnExtension.Type }
    nonisolated static let kinds: [ConnExtension.Type] = partNames.compactMap { kind(of: $0) }
    /// The options the parts of this build read, by name (`--name`).
    nonisolated static let allFlags: [String: ExtensionFlag] = kinds.reduce(into: [:]) { all, kind in all.merge(kind.flags) { first, _ in first } }
    /// What this launch adds to Conn: nothing in a build without parts, else all of its parts together.
    static let current: ConnExtension = kinds.isEmpty ? ConnExtension() : ExtensionGroup(kinds.map { $0.init() })

    /// Counted up when what the extension draws changed: the starred row and the agents' header redraw.
    @Published private(set) var revision = 0
    func changed() { revision &+= 1 }

    required override init() { super.init() }

    /// The running extension of a part, for that part's own files: `app.ext.part(MyExtension.self)`.
    func part<T: ConnExtension>(_ type: T.Type) -> T? { self as? T }

    // MARK: launch

    /// The options it reads, by name (`--name`). Start them with the part's name, so two parts never share one.
    nonisolated class var flags: [String: ExtensionFlag] { [:] }
    /// The app model is ready: make what the extension needs and start it.
    func start(_ app: AppModel) {}
    /// The first window is about to show (a check that runs alone starts here).
    func launched(_ app: AppModel) {}
    func shutdown() {}
    /// Steps of `--ui-check`, after Conn's own.
    func checks(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {}

    // MARK: the window

    /// True while the extension's own view fills the centre: no agent row is then drawn as selected.
    var ownsCentre: Bool { false }
    /// The centre goes back to Conn (an agent, a tab or a view was chosen), or to another part: a part that is about to take the centre calls `app.ext.leaveCentre()` first.
    func leaveCentre() {}
    var centre: AnyView? { nil }
    /// What the Reader column shows in place of the reader.
    var readerColumn: AnyView? { nil }
    var windowTitle: String? { nil }
    var windowSubtitle: String? { nil }
    var statusItem: AnyView? { nil }
    var menu: ExtensionMenu? { nil }
    /// The menus of all parts, for the menu bar (`ExtensionMenus`).
    var menus: [ExtensionMenu] { menu.map { [$0] } ?? [] }
    /// Sections of the Settings form, after the reader's.
    var settings: AnyView? { nil }
    /// The same, at the end of the form.
    var settingsAtEnd: AnyView? { nil }
    /// An invisible view in the window that the extension's sheets and dialogs hang on.
    var sheets: AnyView? { nil }

    // MARK: the sidebar, the starred row, the quick switcher and Cmd+J

    var sidebarSection: AnyView? { nil }
    /// Its open questions, counted with the agents' in the AGENTS header, and visited by Cmd+J after them.
    var waiting: [String] { [] }
    var currentWaiting: String? { nil }
    func openWaiting(_ id: String) {}
    /// Chips after the starred sessions, the one on screen, and what the row says when it is empty.
    var starredChips: [ExtensionItem] { [] }
    var selectedChipID: String? { nil }
    var starredHint: String? { nil }
    /// Rows of the quick switcher for a lowercased query (empty: all).
    func switcherRows(matching query: String) -> [ExtensionItem] { [] }

    // MARK: Watch columns

    /// Whether a column's key is the extension's rather than a reader session id. A part gives `WatchSetup.allowKeys` the same rule in its `init`, for remembered setups.
    func ownsColumn(_ key: String) -> Bool { false }
    func columnIsGone(_ key: String) -> Bool { false }
    func columnTitle(_ key: String) -> String? { nil }
    func columnState(_ key: String) -> AgentState? { nil }
    func columnView(_ column: WatchColumn, index: Int, watch: WatchModel) -> AnyView? { nil }
    /// A hidden column of its own was shown again: go to its newest entry.
    func columnLand(_ key: String) {}
    /// The columns changed (one closed, replaced or added).
    func columnsChanged(_ watch: WatchModel) {}
    var links: [ExtensionLinkRule] { [] }
    func openLink(_ url: URL, command: Bool, fromColumn column: Int) {}
}
