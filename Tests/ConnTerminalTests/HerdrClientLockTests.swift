import Testing
import Foundation
import AppKit
import ConnCore
@testable import ConnTerminal

/// The embedded client lens at the pty level (ROADMAP N5): the keyboard lock through `FallbackTerminalController.filter(_:)` with events built in process, and the fleet's
/// size through `ClientScreenHost`. The stand-in client is a shell script that reports each byte it receives, so what reached the pty is read from its screen.
struct NoGrid: Error, CustomStringConvertible {
    let width: CGFloat, height: CGFloat
    var description: String { "the area \(width) by \(height) holds no grid" }
}

extension SwiftTermMainActorTests {
@Suite("Herdr client lens through a pty") @MainActor struct HerdrClientLensPtyTests {
    func byteReportingHerdr() throws -> String {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("conn-stub-lens-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("herdr").path
        let script = """
        #!/bin/sh
        stty raw -echo
        echo "ready"
        while :; do
          b=$(dd bs=1 count=1 2>/dev/null | od -An -tx1 | tr -d ' ')
          [ -n "$b" ] && echo "byte:$b"
        done
        """
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    func screen(_ c: FallbackTerminalController) -> String {
        c.view.visibleRowsText(0..<c.view.terminalDimensions.rows).joined(separator: "\n")
    }

    /// Waits for `condition`, at least three minutes whatever the caller asks (the same floor as the other pty suites: a busy machine gives a child process no turns for seconds).
    func wait(_ seconds: Double, until condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(max(seconds, 180))
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return condition()
    }

    /// A pause for something that must NOT happen: long enough for a byte sent now to have been reported.
    func settle() async { try? await Task.sleep(nanoseconds: 800_000_000) }

    /// A client running the byte reporter, in a window of its own that is never shown, so events built for it have a window to belong to.
    func rig() async throws -> (c: FallbackTerminalController, window: NSWindow, area: NSView) {
        let endpoint = HerdrEndpoint(session: "demo", socketDirectory: "/tmp/conn-no-sockets", binaryPath: try byteReportingHerdr())
        let c = FallbackTerminalController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 520), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let area = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 520))
        window.contentView = area
        c.view.frame = area.bounds
        area.addSubview(c.view)
        c.start(endpoint: endpoint, theme: .dark)
        #expect(await wait(5) { screen(c).contains("ready") }, "the client did not start:\n\(screen(c))")
        return (c, window, area)
    }

    func key(_ chars: String, code: UInt16, _ flags: NSEvent.ModifierFlags = [], type: NSEvent.EventType = .keyDown, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                      context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code))
    }

    func click(_ type: NSEvent.EventType, at p: NSPoint, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    /// What the app's local monitor and the window do with an event: the filter first, then, when it passes, the window.
    func deliver(_ event: NSEvent, to c: FallbackTerminalController, in window: NSWindow) -> Bool {
        guard let passed = c.filter(event) else { return false }
        window.sendEvent(passed)
        return true
    }

    @Test func aNewClientIsLockedAndTakingTheKeyboardNeedsARunningClient() async throws {
        let c = FallbackTerminalController()
        #expect(!c.lock.taken)
        c.takeKeyboard()                                  // nothing runs yet: nothing to take
        #expect(!c.lock.taken)
        let (running, _, _) = try await rig()
        defer { running.stop() }
        #expect(!running.lock.taken)
        running.takeKeyboard()
        #expect(running.lock.taken)
        running.giveKeyboardBack()
        #expect(!running.lock.taken)
    }

    @Test func aLockedClientDropsKeysAndMouseAimedAtItAndNothingReachesThePty() async throws {
        let (c, window, area) = try await rig()
        defer { c.stop() }
        let w = window.windowNumber
        try #require(w > 0, "the window has no number, so events built for it would have no window")
        // The view holds the keyboard, as it would after a Tab into it: the lock still drops the keys.
        window.makeFirstResponder(c.view)
        let inside = NSPoint(x: area.bounds.midX, y: area.bounds.midY)
        let events: [(String, NSEvent)] = [
            ("a plain key down", try key("x", code: 7, in: window)),
            ("a key up", try key("x", code: 7, type: .keyUp, in: window)),
            ("a control chord", try key("\u{3}", code: 8, [.control], in: window)),
            ("an option chord", try key("b", code: 11, [.option], in: window)),
            ("a shift change", try key("", code: 56, [.shift], type: .flagsChanged, in: window)),
            ("Return", try key("\r", code: 36, in: window)),
            ("a click down", try click(.leftMouseDown, at: inside, in: window)),
            ("a click up", try click(.leftMouseUp, at: inside, in: window)),
            ("a drag", try click(.leftMouseDragged, at: inside, in: window)),
            ("a right click", try click(.rightMouseDown, at: inside, in: window)),
        ]
        // The first key that meets a locked view holding the keyboard takes it away, so the view is given the keyboard again for each event (a Tab into it before each one).
        for (name, e) in events { window.makeFirstResponder(c.view); #expect(c.filter(e) == nil, "the lock passed \(name)") }
        for (_, e) in events { window.makeFirstResponder(c.view); _ = deliver(e, to: c, in: window) }
        await settle()
        #expect(!screen(c).contains("byte:"), "something reached the client while locked:\n\(screen(c))")
        // Conn's own typed bytes are not events and are not filtered: the sidebar still moves a locked client.
        #expect(c.sendNavigation([0x02, 0x77]))
        #expect(await wait(5) { screen(c).contains("byte:02") && screen(c).contains("byte:77") }, "\(screen(c))")
        // A key pressed while locked does not count as the person using the client.
        #expect(c.lastUserInput == nil)
    }

    @Test func commandChordsPassTheLockAndAreNeverSentToTheClient() async throws {
        let (c, window, _) = try await rig()
        defer { c.stop() }
        window.makeFirstResponder(c.view)
        for (chars, code) in [("c", UInt16(8)), ("l", 37), ("1", 18), ("k", 40)] {
            let e = try key(chars, code: code, [.command], in: window)
            #expect(c.filter(e) === e, "Cmd+\(chars) did not pass the lock")
        }
        let shiftCmd = try key("p", code: 35, [.command, .shift], in: window)
        #expect(c.filter(shiftCmd) === shiftCmd)
    }

    @Test func eventsForOtherWindowsAndOtherViewsAreNeverTouched() async throws {
        let (c, window, area) = try await rig()
        defer { c.stop() }
        // A key while another view holds the keyboard is not aimed at the client.
        let other = NSTextField(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        area.addSubview(other)
        window.makeFirstResponder(other)
        let k = try key("x", code: 7, in: window)
        #expect(c.filter(k) === k)
        // A click on another view is not aimed at the client either: shrink the client so its right half is free, and click there.
        c.view.frame = NSRect(x: 0, y: 0, width: 400, height: 520)
        let outside = try click(.leftMouseDown, at: NSPoint(x: 800, y: 260), in: window)
        #expect(c.filter(outside) === outside)
        // An event of a window the view is not in.
        let elsewhere = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        elsewhere.isReleasedWhenClosed = false
        let e = try key("x", code: 7, in: elsewhere)
        #expect(c.filter(e) === e)
    }

    @Test func aTakenKeyboardPassesKeysAndMouseThroughToTheClient() async throws {
        let (c, window, area) = try await rig()
        defer { c.stop() }
        c.takeKeyboard()
        #expect(window.firstResponder === c.view, "taking the keyboard gives the view the first responder")
        #expect(deliver(try key("x", code: 7, in: window), to: c, in: window))
        #expect(await wait(5) { screen(c).contains("byte:78") }, "a key did not reach the client when taken:\n\(screen(c))")
        #expect(c.lastUserInput != nil, "a key that reaches a taken client is the person using it")
        let down = try click(.leftMouseDown, at: NSPoint(x: area.bounds.midX, y: area.bounds.midY), in: window)
        #expect(c.filter(down) === down)
        // Giving the keyboard back locks again and takes the keyboard away from the view.
        c.giveKeyboardBack()
        #expect(window.firstResponder !== c.view)
        let after = try key("y", code: 16, in: window)
        window.makeFirstResponder(c.view)
        #expect(c.filter(after) == nil)
    }

    @Test func everyEndOfTheClientLocksItAgain() async throws {
        let (c, _, _) = try await rig()
        c.takeKeyboard()
        #expect(c.lock.taken)
        var changes = 0
        c.onLockChange = { changes += 1 }
        c.stop()
        #expect(await wait(5) { !c.running })
        #expect(await wait(5) { !c.lock.taken }, "a stopped client kept the keyboard taken")
        #expect(changes >= 1)
    }

    // MARK: the lock, further (found by the code review)

    @Test func aLockedViewThatHoldsTheKeyboardLetsGoOfItAtTheNextEventAndTheNextUpdate() async throws {
        let (c, window, _) = try await rig()
        defer { c.stop() }
        // Command chords pass the lock, so a menu Paste (Cmd+V) would reach a locked view that holds the keyboard: the view must not hold it by then.
        window.makeFirstResponder(c.view)
        let paste = try key("v", code: 9, [.command], in: window)
        #expect(deliver(paste, to: c, in: window), "the chord must pass the lock")
        #expect(window.firstResponder !== c.view, "a locked view still held the keyboard when a Command chord passed")
        // A Tab can put it back without an event the filter sees first: the window's next update takes it away again.
        window.makeFirstResponder(c.view)
        NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: window)
        #expect(await wait(5) { window.firstResponder !== c.view }, "a locked view kept the keyboard through a window update")
        // A taken keyboard is left alone.
        c.takeKeyboard()
        NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: window)
        try? await Task.sleep(nanoseconds: 200_000_000)
        #expect(window.firstResponder === c.view)
        #expect(!screen(c).contains("byte:"), "something reached the client:\n\(screen(c))")
    }

    @Test func aDragBelongsToTheViewItsPressBeganIn() async throws {
        let (c, window, area) = try await rig()
        defer { c.stop() }
        c.view.frame = NSRect(x: 0, y: 0, width: 400, height: 520)       // the right half of the window is another view
        let free = NSPoint(x: 800, y: 260), onClient = NSPoint(x: 200, y: 260)
        // Pressed on another view, dragged across the locked client and released over it (a column handle dragged leftwards): nothing is dropped.
        for (type, at) in [(NSEvent.EventType.leftMouseDown, free), (.leftMouseDragged, onClient), (.leftMouseUp, onClient)] {
            let e = try click(type, at: at, in: window)
            #expect(c.filter(e) === e, "\(type) of a press that began elsewhere was dropped")
        }
        // Pressed on the locked client, dragged out and released outside: all three dropped, so the client never sees half a gesture.
        for (type, at) in [(NSEvent.EventType.leftMouseDown, onClient), (.leftMouseDragged, free), (.leftMouseUp, free)] {
            #expect(c.filter(try click(type, at: at, in: window)) == nil, "\(type) of a press that began on the client passed")
        }
        // The release forgot the press: the next press elsewhere passes again.
        let again = try click(.leftMouseDown, at: free, in: window)
        #expect(c.filter(again) === again)
        _ = area
    }

    @Test func theMonitorMaskListsEveryEventTypeTheViewHandles() {
        let mask = FallbackTerminalController.filteredEvents
        let types: [NSEvent.EventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                                          .otherMouseDown, .otherMouseUp, .otherMouseDragged, .mouseMoved, .scrollWheel]
        for t in types { #expect(mask.contains(NSEvent.EventTypeMask(rawValue: 1 << t.rawValue)), "the monitor does not look at \(t)") }
    }

    /// A stand-in client that turns on any-motion mouse reporting (modes 1003 and 1006) and reports each byte it gets.
    func motionReportingHerdr() throws -> String {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("conn-stub-motion-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("herdr").path
        let script = """
        #!/bin/sh
        stty raw -echo
        printf '\\033[?1003h\\033[?1006h'
        echo "ready"
        while :; do
          b=$(dd bs=1 count=1 2>/dev/null | od -An -tx1 | tr -d ' ')
          [ -n "$b" ] && echo "byte:$b"
        done
        """
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    /// Events sent to the application the way AppKit sends them, so the real local monitors run (the lock's and SwiftTerm's own): nothing is called on the filter by hand.
    @Test func eventsSentThroughTheApplicationAreDroppedWhileLockedAndReachTheClientWhenTaken() async throws {
        let endpoint = HerdrEndpoint(session: "demo", socketDirectory: "/tmp/conn-no-sockets", binaryPath: try motionReportingHerdr())
        let c = FallbackTerminalController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 520), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let area = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 520))
        window.contentView = area
        c.view.frame = area.bounds
        area.addSubview(c.view)
        c.start(endpoint: endpoint, theme: .dark)
        defer { c.stop() }
        #expect(await wait(5) { screen(c).contains("ready") }, "the client did not start:\n\(screen(c))")
        let inside = NSPoint(x: area.bounds.midX, y: area.bounds.midY)
        window.makeFirstResponder(c.view)
        func send(_ e: NSEvent) { NSApp.sendEvent(e) }
        // Locked: a click and a hover over the client reach nothing, however SwiftTerm's own monitors order themselves (the keys of a window that is not key do not go through the
        // application, so keys are the filter tests' business).
        send(try click(.leftMouseDown, at: inside, in: window)); send(try click(.leftMouseUp, at: inside, in: window))
        for i in 0..<5 { send(try click(.mouseMoved, at: NSPoint(x: inside.x + CGFloat(i) * 9, y: inside.y), in: window)) }
        await settle()
        #expect(!screen(c).contains("byte:"), "something reached the client while locked:\n\(screen(c))")
        // Taken: the same hover reaches it as motion reports (so the check above could have seen them).
        c.takeKeyboard()
        for i in 0..<5 { send(try click(.mouseMoved, at: NSPoint(x: inside.x + CGFloat(i) * 9, y: inside.y), in: window)) }
        #expect(await wait(5) { screen(c).contains("byte:1b") && screen(c).contains("byte:3c") }, "a hover did not reach the taken client as a motion report:\n\(screen(c))")
    }

    // MARK: the fleet's size

    /// A host with a running client, in a window whose content is the host, sized like a pane area.
    func hostRig(width: CGFloat, height: CGFloat) async throws -> (c: FallbackTerminalController, host: ClientScreenHost, window: NSWindow) {
        let endpoint = HerdrEndpoint(session: "demo", socketDirectory: "/tmp/conn-no-sockets", binaryPath: try byteReportingHerdr())
        let c = FallbackTerminalController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = c.host
        host.debounce = ClientFitDebounce(delay: 0.25, maxWait: 2)
        window.contentView = host
        host.setFrameSize(NSSize(width: width, height: height))
        c.start(endpoint: endpoint, theme: .dark)
        #expect(await wait(5) { screen(c).contains("ready") }, "the client did not start:\n\(screen(c))")
        return (c, host, window)
    }

    func expectedGrid(_ c: FallbackTerminalController, width: CGFloat, height: CGFloat) throws -> ClientGrid {
        let m = try #require(c.gridMetrics())
        guard case .grid(let g) = ClientFleetFit.fit(areaWidth: width - m.extraWidth, areaHeight: height, cellWidth: m.cellWidth, cellHeight: m.cellHeight) else { throw NoGrid(width: width, height: height) }
        return g
    }

    @Test func theFirstFitIsImmediateAndTheViewHoldsWholeCells() async throws {
        let (c, host, _) = try await hostRig(width: 1000, height: 600)
        defer { c.stop() }
        host.areaChanged()
        let want = try expectedGrid(c, width: 1000, height: 600)
        #expect(c.grid == want, "the view is \(c.grid), the area holds \(want)")
        #expect(host.fit == .grid(want))
        #expect(c.view.frame.origin == .zero)
    }

    @Test func aDragOfFortyStepsCommitsOnceAfterItGoesQuiet() async throws {
        let (c, host, _) = try await hostRig(width: 1000, height: 600)
        defer { c.stop() }
        host.areaChanged()
        let before = host.commits
        // The rules see this test's time, so how long a step takes on a busy machine changes nothing. The timer that asks them is the real one.
        var now = Date()
        host.clock = { now }
        // 40 steps of the window's width, 20 ms apart: a drag of about 0.8 s, then still.
        for i in 1...40 {
            now += 0.02
            host.setFrameSize(NSSize(width: 1000 - CGFloat(i) * 6, height: 600))
            try? await Task.sleep(nanoseconds: 20_000_000)
            if i == 20 { try? await Task.sleep(nanoseconds: 300_000_000) }  // one step held up past the quiet time, as on a busy machine
        }
        // During the drag the client kept its grid.
        let held = try expectedGrid(c, width: 1000, height: 600)
        #expect(c.grid == held && host.commits == before, "the client followed the drag: \(host.commits - before) commits")
        now += 0.3
        let final = try expectedGrid(c, width: 760, height: 600)
        #expect(await wait(5) { c.grid == final }, "the client never reached the final grid \(final): it is \(c.grid)")
        #expect(host.commits - before == 1, "a drag is one commit, saw \(host.commits - before)")
    }

    @Test func underTheGuardTheViewKeepsItsGridAndTheFitSaysWhy() async throws {
        let (c, host, _) = try await hostRig(width: 1000, height: 600)
        defer { c.stop() }
        host.areaChanged()
        let held = c.grid
        var seen: [ClientFleetFit.Fit] = []
        host.onFit = { seen.append($0) }
        let m = try #require(c.gridMetrics())
        host.setFrameSize(NSSize(width: m.cellWidth * 40, height: 600))      // 40 columns
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        #expect(c.grid == held, "the client was resized under the guard: \(c.grid)")
        if case .tooNarrow(let cols, _)? = host.fit { #expect(cols == 40) } else { Issue.record("fit is \(String(describing: host.fit))") }
        #expect(!seen.isEmpty)
        #expect(ClientFleetFit.notice(for: host.fit ?? .grid(held))?.contains("65 columns") == true)
        // Wide enough again: the grid comes back.
        host.setFrameSize(NSSize(width: 1000, height: 600))
        #expect(await wait(5) { c.grid == held }, "the grid did not come back: \(c.grid)")
    }

    @Test func fitFleetToWindowAppliesTheAreaNowWithoutWaitingForTheDebounce() async throws {
        let (c, host, _) = try await hostRig(width: 1000, height: 600)
        defer { c.stop() }
        host.areaChanged()
        host.debounce.delay = 30; host.debounce.maxWait = 60                  // a debounce that would wait half a minute
        host.setFrameSize(NSSize(width: 800, height: 500))
        let want = try expectedGrid(c, width: 800, height: 500)
        #expect(c.grid != want, "the debounce did not hold the grid")
        #expect(host.fitNow() == want)
        #expect(c.grid == want)
    }

    @Test func aClientThatIsNotRunningTakesTheNewGridAtOnce() async throws {
        let c = FallbackTerminalController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = c.host
        c.host.setFrameSize(NSSize(width: 900, height: 500))
        c.host.setFrameSize(NSSize(width: 700, height: 400))
        let want = try expectedGrid(c, width: 700, height: 400)
        #expect(c.grid == want, "no client is running, so the grid follows at once: \(c.grid) not \(want)")
    }
}
}
