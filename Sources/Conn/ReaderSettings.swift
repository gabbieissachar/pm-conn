// The Reader section of Settings (README "The native reader"): the two saved switches, what is running, and the relaunch that applies a change. The rules and words are
// `ReaderSettingsState` in ConnCore; this class holds the values the section shows and writes the saved ones. The native reader switch applies at the next launch; the writes switch
// applies at once (slice Q1): `liveWrites` turns it on or off in the running reader and the app then tells this object what runs (`applyLive`).
import SwiftUI
import AppKit
import ConnCore

@MainActor
final class ReaderSettings: ObservableObject {
    /// What this launch read for each switch, and for writes what a live change since then made it. `AppConfig.nativeReader` reads the saved value again each time it is asked, so it cannot say
    /// what is running after a switch changed it.
    @Published private(set) var running: (native: ReaderSwitchReading, writes: ReaderSwitchReading)
    /// Turns writes on or off in the running reader (the app sets it; true when the reader now stands as asked). Without one, the writes switch applies at the next launch as the other does.
    var liveWrites: ((Bool) -> Bool)?
    /// The launch's own settings domain (`AppModel.defaults`): the person's in a normal launch, the test domain in a scripted one.
    private let defaults: UserDefaults
    /// What a relaunch asks. The real one quits Conn; a check replaces it.
    var relauncher: any AppRelauncher
    @Published private(set) var saved: (native: Bool?, writes: Bool?)
    /// What the last press of Relaunch Conn said, when it did not quit (cancelled, or refused with its reason).
    @Published private(set) var relaunchNote: String?

    /// For a launch: reads the launch option, the environment variable and the saved value the way `AppConfig.nativeReader` does, and for writes the way the app's writer does
    /// (`AppModel.writesReading`: on unless set otherwise, with the guard for a scripted launch that is not a fixture launch), so the state line says what runs.
    convenience init(config: AppConfig, defaults: UserDefaults, relauncher: any AppRelauncher) {
        let env = ProcessInfo.processInfo.environment
        self.init(running: (ReaderSwitchReading.read(.native, launch: config.nativeReaderRequested, environment: env[ReaderSwitch.native.environmentName], saved: ReaderSwitchStorage.saved(.native, in: defaults)),
                            AppModel.writesReading(config: config, defaults: defaults)),
                  defaults: defaults, relauncher: relauncher)
    }

    init(running: (native: ReaderSwitchReading, writes: ReaderSwitchReading), defaults: UserDefaults, relauncher: any AppRelauncher) {
        self.running = running
        self.defaults = defaults
        self.relauncher = relauncher
        saved = (ReaderSwitchStorage.saved(.native, in: defaults), ReaderSwitchStorage.saved(.writes, in: defaults))
    }

    var state: ReaderSettingsState { ReaderSettingsState(running: running, saved: saved) }

    /// A switch was turned: written at once to the launch's domain. The native reader switch changes what runs at the next launch; the writes switch changes it now, when the app
    /// has a live switch (`liveWrites`), and is then shown as what runs.
    func set(_ which: ReaderSwitch, _ on: Bool) {
        ReaderSwitchStorage.save(on, for: which, in: defaults)
        reload()
        relaunchNote = nil
        if which == .writes, let live = liveWrites, live(on) { applyLive(writes: on) }
    }

    /// Writes were turned on or off in the running reader (by this section, the Reader menu or the bar's Turn on): that is now what runs, decided by the saved value.
    func applyLive(writes on: Bool) {
        let next = ReaderSwitchReading(value: on, decider: .saved)
        if running.writes != next { running = (running.native, next) }
        reload()
    }

    /// Reads the saved values again (the section calls it when it appears, so a `defaults write` made meanwhile shows).
    func reload() {
        let now = (ReaderSwitchStorage.saved(.native, in: defaults), ReaderSwitchStorage.saved(.writes, in: defaults))
        if now.0 != saved.native || now.1 != saved.writes { saved = now }
    }

    /// The Relaunch Conn button: quits this Conn and opens it again, as a normal launch.
    func relaunch() {
        switch relauncher.relaunch() {
        case .started: relaunchNote = "Relaunching Conn..."
        case .cancelled: relaunchNote = "Relaunch cancelled. Conn is still running."
        case .refused(let why): relaunchNote = why
        }
    }
}
