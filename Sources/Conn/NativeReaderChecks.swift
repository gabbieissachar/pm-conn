// The list of `--ui-check` steps for the native reader (slice P0's seam). `Diagnostics.swift` runs the list in its two places (the one named
// by `CONN_UI_CHECK_ONLY` and the whole run), so a slice adds a check file and one line here and never edits `Diagnostics.swift`.
//   CONN_UI_CHECK_ONLY=native-reader          the first entry alone (slices A and B), exactly as before
//   CONN_UI_CHECK_ONLY=native-reader-<slice>  a slice's own entry (a name is matched whole: a prefix match would change what `native-reader` runs)
import Foundation

@MainActor
enum NativeReaderChecks {
    struct Entry {
        let name: String
        let run: @MainActor (AppModel, NativeReaderCheck.Report, NativeReaderCheck.Wait) async -> Void
    }

    /// One line per slice, in the slice map's order (P0, W, C1, C2, ...), each named `native-reader-<slice>` except the first.
    static let all: [Entry] = [
        Entry(name: "native-reader") { model, report, wait in await NativeReaderCheck.run(model: model, report: report, wait: wait) },
        Entry(name: "native-reader-asks") { model, report, wait in await NativeReaderAsksCheck.run(model: model, report: report, wait: wait) },
        Entry(name: "native-reader-watch") { model, report, wait in await NativeReaderWatchCheck.run(model: model, report: report, wait: wait) },
        Entry(name: "native-reader-folds") { model, report, wait in await NativeReaderFoldsCheck.run(model: model, report: report, wait: wait) },
        Entry(name: "native-reader-bar") { model, report, wait in await NativeReaderBarCheck.run(model: model, report: report, wait: wait) },
        Entry(name: "native-reader-bar-extras") { model, report, wait in await NativeReaderBarExtrasCheck.run(model: model, report: report, wait: wait) },  // D2
        Entry(name: "native-reader-files") { model, report, wait in await NativeReaderFilesCheck.run(model: model, report: report, wait: wait) },  // D5
        Entry(name: "native-reader-c4") { model, report, wait in await NativeReaderAsksBoxCheck.run(model: model, report: report, wait: wait) },
        Entry(name: "native-reader-links") { model, report, wait in await NativeReaderLinksCheck.run(model: model, report: report, wait: wait) },  // C5
        Entry(name: "native-reader-header") { model, report, wait in await NativeReaderHeaderCheck.run(model: model, report: report, wait: wait) },  // C2
        Entry(name: "native-reader-marks") { model, report, wait in await NativeReaderMarksCheck.run(model: model, report: report, wait: wait) },
        Entry(name: "native-reader-fx") { model, report, wait in await NativeReaderFxCheck.run(model: model, report: report, wait: wait) },  // FX
        Entry(name: "native-reader-sheet") { model, report, wait in await NativeReaderSheetCheck.run(model: model, report: report, wait: wait) },  // D4
        Entry(name: "native-reader-docs") { model, report, wait in await NativeReaderDocsCheck.run(model: model, report: report, wait: wait) },  // Q10
        Entry(name: "native-reader-files-scale") { model, report, wait in await NativeReaderFilesScaleCheck.run(model: model, report: report, wait: wait) },  // N275
        Entry(name: "native-reader-settings") { model, report, wait in await NativeReaderSettingsCheck.run(model: model, report: report, wait: wait) },  // the Settings switches
        Entry(name: "native-reader-q2") { model, report, wait in await NativeReaderTokensCheck.run(model: model, report: report, wait: wait) },  // Q2
        Entry(name: "native-reader-q1") { model, report, wait in await NativeReaderWritesCheck.run(model: model, report: report, wait: wait) },  // Q1 (landed after Q2: the list keeps the order slices arrived in)
        Entry(name: "native-reader-q3") { model, report, wait in await NativeReaderCardsCheck.run(model: model, report: report, wait: wait) },  // Q3
        Entry(name: "native-reader-permissions") { model, report, wait in await NativeReaderPermissionsCheck.run(model: model, report: report, wait: wait) },  // Q11
        Entry(name: "native-reader-q6") { model, report, wait in await NativeReaderWakeCheck.run(model: model, report: report, wait: wait) },  // Q6
        Entry(name: "native-reader-search") { model, report, wait in await NativeReaderSearchCheck.run(model: model, report: report, wait: wait) },  // Q5 part B
        Entry(name: "native-reader-dictation") { model, report, wait in await NativeReaderDictationCheck.run(model: model, report: report, wait: wait) },  // D3
        Entry(name: "native-reader-machines") { model, report, wait in await NativeReaderMachinesCheck.run(model: model, report: report, wait: wait) },  // multi-machine X1
        Entry(name: "native-reader-session-chip") { model, report, wait in await NativeReaderSessionChipCheck.run(model: model, report: report, wait: wait) },  // parity row 83
    ]

    /// The entries whose names are in `only`, in list order; every entry when `only` is nil.
    static func entries(only: Set<String>?) -> [Entry] { all.filter { only?.contains($0.name) ?? true } }

    static func run(only: Set<String>? = nil, model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        for entry in entries(only: only) { await entry.run(model, report, wait) }
    }
}
