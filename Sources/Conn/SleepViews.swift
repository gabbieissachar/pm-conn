import SwiftUI
import ConnCore

/// The bottom-bar item for macOS's SleepDisabled setting.
struct SleepStatusItem: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        SleepStatusInner(sleep: app.sleep)
    }
}

private struct SleepStatusInner: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var sleep: SleepDisabledController

    var body: some View {
        Button { app.toggleSleep() } label: {
            Text(sleep.displayText)
                .foregroundStyle(sleep.state.isDisabled == true ? Color.orange : Color.secondary)
        }
        .buttonStyle(.plain)
        .help(sleep.tooltip)
        .disabled(!sleep.canToggle)
        .accessibilityIdentifier("sleep-status")
        .accessibilityValue(sleep.state.rawLine ?? "unknown")
    }
}
