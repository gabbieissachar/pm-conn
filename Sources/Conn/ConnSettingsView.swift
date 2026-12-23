// Settings (Conn > Settings, Cmd+,): the native reader's switches (ReaderSettingsViews.swift), then those of the build's optional parts.
import SwiftUI

struct ConnSettingsView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        Form {
            ReaderSettingsSection(settings: app.readerSettings)
            if let own = app.ext.settings { own }
            if let last = app.ext.settingsAtEnd { last }
        }
        .formStyle(.grouped).frame(width: 520, height: 760)
    }
}
