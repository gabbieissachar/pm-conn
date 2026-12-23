// `--ui-check` steps for the optional parts (README "Optional parts"): the running app has what its bundle says it was built with. Without this a part whose class the linker or a rename lost
// would only make its own steps go missing, and nobody misses a step that does not print. `tools/parts-check.sh` checks the files of the bundle, in every setting.
import SwiftUI
import ConnCore

@MainActor
enum PartsCheck {
    static func run(model: AppModel, report: (String, Bool, String) -> Void) {
        let parts = ConnExtension.partNames, ext = model.ext
        guard !parts.isEmpty else {
            let listed = Bundle.main.url(forResource: "parts", withExtension: "txt") != nil
            report("a build without optional parts says so and has no extension", listed && type(of: ext) == ConnExtension.self, "parts.txt \(listed ? "is empty" : "is missing"), extension=\(type(of: ext))")
            let places: [(String, Bool)] = [
                ("the centre", ext.centre != nil), ("the Reader column", ext.readerColumn != nil), ("the sidebar", ext.sidebarSection != nil), ("the status bar", ext.statusItem != nil),
                ("the menu bar", !ext.menus.isEmpty), ("Settings", ext.settings != nil), ("sheets", ext.sheets != nil), ("the starred row", !ext.starredChips.isEmpty || ext.starredHint != nil),
                ("the quick switcher", !ext.switcherRows(matching: "").isEmpty), ("Cmd+J", !ext.waiting.isEmpty), ("links", !ext.links.isEmpty), ("options", !ConnExtension.allFlags.isEmpty),
            ]
            let shown = places.filter { $0.1 }.map { $0.0 }
            report("and nothing of one shows in any place an extension can use", shown.isEmpty, shown.isEmpty ? "\(places.count) places looked at" : shown.joined(separator: ", "))
            return
        }
        let lost = parts.filter { ConnExtension.kind(of: $0) == nil }
        report("a build with optional parts (\(parts.joined(separator: ", "))) found the class of each at launch", lost.isEmpty, lost.isEmpty ? "\(parts.count) found" : "no class for \(lost.joined(separator: ", "))")
        report("and the menu bar has a place for the menu of each", ext.menus.count <= ExtensionMenus.places, "\(ext.menus.count) menus, \(ExtensionMenus.places) places")
    }
}
