// The optional parts of a build taken together: Conn asks one extension (`ConnExtension.current`), and this one hands each hook on to the parts. Where Conn has room for one answer (the
// centre, the title, a column) the part it belongs to gives it; where it has room for several (the sidebar, the status bar, Settings, the menus) every part gets its own place, in the order
// of the parts' names.
import SwiftUI
import Combine
import ConnCore

@MainActor
final class ExtensionGroup: ConnExtension {
    private var parts: [ConnExtension] = []
    private var watching = Set<AnyCancellable>()

    required init() { super.init() }

    convenience init(_ parts: [ConnExtension]) {
        self.init()
        self.parts = parts
        for part in parts { part.objectWillChange.sink { [weak self] _ in self?.changed() }.store(in: &watching) }
    }

    override func part<T: ConnExtension>(_ type: T.Type) -> T? { first { $0 as? T } }

    /// The views of the parts that have one, one after the other.
    private func together(_ view: (ConnExtension) -> AnyView?, divided: Bool = false) -> AnyView? {
        let views = parts.compactMap(view)
        guard views.count > 1 else { return views.first }
        return AnyView(ForEach(views.indices, id: \.self) { i in
            if divided && i > 0 { Divider() }
            views[i]
        })
    }
    private func first<T>(_ answer: (ConnExtension) -> T?) -> T? {
        for part in parts { if let found = answer(part) { return found } }
        return nil
    }

    // MARK: launch

    override func start(_ app: AppModel) { parts.forEach { $0.start(app) } }
    override func launched(_ app: AppModel) { parts.forEach { $0.launched(app) } }
    override func shutdown() { parts.forEach { $0.shutdown() } }
    override func checks(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        for part in parts { await part.checks(model: model, report: report, wait: wait) }
    }

    // MARK: the window

    private var centreOwner: ConnExtension? { parts.first { $0.ownsCentre } }
    override var ownsCentre: Bool { centreOwner != nil }
    override func leaveCentre() { parts.forEach { $0.leaveCentre() } }
    override var centre: AnyView? { centreOwner?.centre }
    override var readerColumn: AnyView? { first { $0.readerColumn } }
    override var windowTitle: String? { first { $0.windowTitle } }
    override var windowSubtitle: String? { first { $0.windowSubtitle } }
    override var statusItem: AnyView? { together { $0.statusItem } }
    override var menus: [ExtensionMenu] { parts.flatMap { $0.menus } }
    override var settings: AnyView? { together { $0.settings } }
    override var settingsAtEnd: AnyView? { together { $0.settingsAtEnd } }
    override var sheets: AnyView? { together { $0.sheets } }

    // MARK: the sidebar, the starred row, the quick switcher and Cmd+J

    override var sidebarSection: AnyView? { together({ $0.sidebarSection }, divided: true) }
    override var waiting: [String] { parts.flatMap { $0.waiting } }
    override var currentWaiting: String? { first { $0.currentWaiting } }
    override func openWaiting(_ id: String) { parts.first { $0.waiting.contains(id) }?.openWaiting(id) }
    override var starredChips: [ExtensionItem] { parts.flatMap { $0.starredChips } }
    override var selectedChipID: String? { first { $0.selectedChipID } }
    override var starredHint: String? { first { $0.starredHint } }
    override func switcherRows(matching query: String) -> [ExtensionItem] { parts.flatMap { $0.switcherRows(matching: query) } }

    // MARK: Watch columns

    private func owner(ofColumn key: String) -> ConnExtension? { parts.first { $0.ownsColumn(key) } }
    override func ownsColumn(_ key: String) -> Bool { owner(ofColumn: key) != nil }
    override func columnIsGone(_ key: String) -> Bool { owner(ofColumn: key)?.columnIsGone(key) ?? false }
    override func columnTitle(_ key: String) -> String? { owner(ofColumn: key)?.columnTitle(key) }
    override func columnState(_ key: String) -> AgentState? { owner(ofColumn: key)?.columnState(key) }
    override func columnView(_ column: WatchColumn, index: Int, watch: WatchModel) -> AnyView? { owner(ofColumn: column.session)?.columnView(column, index: index, watch: watch) }
    override func columnLand(_ key: String) { owner(ofColumn: key)?.columnLand(key) }
    override func columnsChanged(_ watch: WatchModel) { parts.forEach { $0.columnsChanged(watch) } }
    override var links: [ExtensionLinkRule] { parts.flatMap { $0.links } }
    override func openLink(_ url: URL, command: Bool, fromColumn column: Int) {
        parts.first { $0.links.contains { $0.matches(url) } }?.openLink(url, command: command, fromColumn: column)
    }
}

/// The parts' menus in the menu bar. SwiftUI builds the bar from a fixed list, so there are places for four (`--ui-check` says when a build needs more).
struct ExtensionMenus: Commands {
    static let places = 4
    let menus: [ExtensionMenu]

    private func menu(_ place: Int) -> ExtensionMenu? { place < menus.count ? menus[place] : nil }

    var body: some Commands {
        if let m = menu(0) { CommandMenu(m.title) { m.items } }
        if let m = menu(1) { CommandMenu(m.title) { m.items } }
        if let m = menu(2) { CommandMenu(m.title) { m.items } }
        if let m = menu(3) { CommandMenu(m.title) { m.items } }
    }
}
