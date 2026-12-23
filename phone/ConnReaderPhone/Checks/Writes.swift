// Slice Q1's steps on the phone: writes are on at launch (the stand-in writer and sender, which send nothing), the live switch turns them off and on again through the same call the
// Mac's menu uses, the bar keeps its draft and offers Turn on, the star and the marks say the one sentence, and the badge says live or read-only. The phone has no menu; Turn on
// is the bar's button (the model call it makes, since a SwiftUI button cannot be pressed in a headless launch). Nothing here reaches a server.
import SwiftUI
import UIKit

extension PhoneCheck {
    func writesSteps() async {
        let r = store.reader
        let session = FakeReaderData.navigationSession
        r.show(session: session)
        await until(15) { r.phase == .ready && r.whole && r.session == session && r.bar?.conversation == session }
        r.controller.settle(); await wait(0.5)
        guard let bar = r.bar else { report("the reader has a bar", false, "none"); return }
        struct Working: SendGate {
            func readiness(for entry: LiveIndex.Entry) -> SendReadiness { .ready(SendNames.name(of: entry)) }
            func stateWord(for entry: LiveIndex.Entry) -> String? { "working" }
        }
        let gateBefore = bar.gate
        bar.gate = Working()
        defer { bar.gate = gateBefore; r.setWrites(true, saving: false); bar.text = "" }
        let defaults = UserDefaults(suiteName: "dev.local.conn.phone.check")

        report("writes are on at launch, through the stand-in writer and sender", r.canWrite && r.writer is FixtureReaderWriter && bar.sender is FixtureSender && r.marks.writesEnabled && r.canStar,
               "canWrite=\(r.canWrite) sender=\(bar.sender.map { "\(type(of: $0))" } ?? "none")")
        report("the bar names its agent and its state in the page's words, and the badge says live",
               bar.toLine == "To \(bar.name) \u{00B7} working" && ReaderBadge.word(canWrite: r.canWrite, syncFailing: r.badgeOffline, connecting: r.connecting) == "live", "line=\(bar.toLine ?? "none")")
        shot("phone-q1-on")

        report("turning writes off through the model's call says it stands as asked", r.setWrites(false), "")
        report("with writes off the box takes typing, Send is dim, the bar says so in one line and offers Turn on",
               bar.boxEnabled && !bar.canSend && bar.disabledReason == WritesWords.barOff && bar.canTurnOn && bar.toLine == nil, "reason=\(bar.disabledReason ?? "none")")
        report("the star, the marks and the answer sheet say the one sentence and the badge says read-only",
               r.starDisabledReason == WritesWords.controlOff && !r.marks.canWrite && r.answerSheet.sendReason == WritesWords.controlOff
                   && ReaderBadge.word(canWrite: r.canWrite, syncFailing: false, connecting: false) == "read-only", "star=\(r.starDisabledReason ?? "none")")
        bar.text = "typed while writes were off"
        await wait(0.3)
        shot("phone-q1-off")
        bar.turnOn()
        report("Turn on brings writes back with the draft in the box, and the choice is saved in the phone's own defaults",
               r.canWrite && bar.sender is FixtureSender && bar.text == "typed while writes were off" && bar.canSend && defaults?.object(forKey: PhoneStore.writesKey) as? Bool == true, "saved=\(String(describing: defaults?.object(forKey: PhoneStore.writesKey)))")
        report("the star and the marks work again", r.canStar && r.marks.canWrite, "star=\(r.starDisabledReason ?? "on")")
        bar.text = ""
    }
}
