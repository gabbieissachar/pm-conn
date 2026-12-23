// The Reader section of Settings (Conn > Settings, Cmd+,): the native reader's switch, the writes switch, what is running and what a relaunch gives, and Relaunch Conn.
// A switch saves at once. The writes switch also applies at once (slice Q1); the native reader switch is read at launch, so the running Conn changes at the next launch. Rules and words: `ReaderSettingsState` (ConnCore).
import SwiftUI
import ConnCore

struct ReaderSettingsSection: View {
    @ObservedObject var settings: ReaderSettings

    var body: some View {
        let state = settings.state
        Section("Reader") {
            switchRow(.native, state: state.native, id: "reader-settings-native")
            switchRow(.writes, state: state.writes, id: "reader-settings-writes")
            if state.needsRelaunch {
                HStack {
                    Text(ReaderSettingsState.relaunchNote).font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Button(ReaderSettingsState.relaunchButton) { settings.relaunch() }.accessibilityIdentifier("reader-settings-relaunch")
                }
            }
            if let note = settings.relaunchNote {
                Text(note).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("reader-settings-note")
            }
        }
        .onAppear { settings.reload() }
    }

    private func switchRow(_ which: ReaderSwitch, state: ReaderSwitchState, id: String) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Toggle(which.title, isOn: Binding(get: { state.isOn }, set: { settings.set(which, $0) })).accessibilityIdentifier(id)
            Text(which.help).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(state.stateLine).font(.system(size: 11)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(id + "-state")
        }
    }
}
