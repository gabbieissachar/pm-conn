// The open header's lines under the title row (parity slice Q4), in the page's order: the Synced line, the tabs, the pills, the origin line and the count
// line. The words are `Text/HeaderRules.swift`'s; what a tab or a pill does is `ReaderModel+Header.swift`'s. The follow note and the kept note of the page
// are not drawn. Foundation and SwiftUI: macOS and iOS.
import SwiftUI

struct ReaderHeaderOpen: View {
    @ObservedObject var model: ReaderModel
    @ObservedObject var marks: MarksModel
    @ObservedObject var copy: CopyOnSelect

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HeaderSyncLine(model: model)
            FlowLayout(spacing: 4) {
                ForEach(model.headerTabs, id: \.kind) { tab in tabButton(tab) }
            }
            // The pills act on the conversation and the Documents view has its own buttons; copy on select serves both, as on the page.
            FlowLayout(spacing: 4) {
                ForEach(HeaderRules.pills(model.headerPillState).filter { !model.documentsOpen || $0.kind == .copyOnSelect }, id: \.kind) { pill in pillButton(pill) }
            }
            VStack(alignment: .leading, spacing: 0) {
                if !model.originLine.isEmpty {
                    Text(model.originLine).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .help(model.originLine)
                        .accessibilityIdentifier("native-reader-origin")
                }
                // Always there, so the text below does not move when a jump has something to say.
                ReaderHeaderStatus(model: model).frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
            }
            .font(.system(size: 11))
        }
    }

    private func tabButton(_ tab: HeaderTab) -> some View {
        let id: String
        switch tab.kind {
        case .documents: id = "native-reader-files"
        case .allTasks: id = "native-reader-tab-all-tasks"
        default: id = "native-reader-tab-" + tab.kind.rawValue
        }
        return Button(tab.label) { model.open(tab: tab.kind) }
            .buttonStyle(HeaderPillStyle(pressed: tab.selected, bordered: false))
            .fixedSize()
            .disabled(!model.canOpen(tab: tab.kind))
            .help(tab.help)
            .accessibilityAddTraits(tab.selected ? .isSelected : [])
            .accessibilityIdentifier(id)
    }

    @ViewBuilder private func pillButton(_ pill: HeaderPill) -> some View {
        if pill.kind == .copyOnSelect {
            CopyOnSelectItem(copy: copy)
        } else {
            let reason = pill.kind == .close ? model.closeDisabledReason : pill.kind == .byTask ? model.byTaskDisabledReason : nil
            Button(pill.label) { model.press(pill.kind) }
                .buttonStyle(HeaderPillStyle(pressed: pill.pressed == true))
                .fixedSize()
                .disabled(!enabled(pill.kind))
                .help(reason ?? pill.help)
                .accessibilityAddTraits(pill.pressed == true ? .isSelected : [])
                .accessibilityIdentifier(identifier(pill.kind))
        }
    }

    private func enabled(_ kind: HeaderPill.Kind) -> Bool {
        switch kind {
        case .previous, .next, .nextAsk: return model.phase == .ready && model.turnCount > 0
        case .pins, .queue, .hidden, .wakes: return model.phase == .ready
        case .byTask: return model.byTaskDisabledReason == nil
        case .close: return model.closeDisabledReason == nil
        case .copyOnSelect, .follow: return true
        }
    }

    private func identifier(_ kind: HeaderPill.Kind) -> String {
        switch kind {
        case .previous: return "native-reader-jump-previous"
        case .next: return "native-reader-jump-next"
        case .nextAsk: return "native-reader-jump-ask"
        case .wakes: return "native-reader-wakes"
        case .byTask: return "native-reader-by-task"
        case .pins: return "native-reader-marks-pins"
        case .queue: return "native-reader-marks-queue"
        case .hidden: return "native-reader-marks-hidden"
        case .copyOnSelect: return "native-reader-copy-on-select"
        case .close: return "native-reader-close"
        case .follow: return "native-reader-follow"
        }
    }
}
