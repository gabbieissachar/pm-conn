// The client view of another machine (multi-machine slice H4): the one command it runs, which program runs it, its environment and its last words.
import Foundation
import Testing
import ConnCore
@testable import ConnTerminal

@MainActor
@Suite struct RemoteClientCommandTests {
    @Test func theCommandIsExactlyRemoteAndSession() {
        let cmd = FallbackTerminalController.remoteCommand(executable: "/usr/local/bin/herdr", alias: "my-macbook", farSession: "work")
        #expect(cmd?.executable == "/usr/local/bin/herdr")
        #expect(cmd?.args == ["--remote", "my-macbook", "--session", "work"])
    }

    @Test func anInputThatCouldBeReadAsSomethingElseIsRefused() {
        for bad in ["-oProxyCommand=x", "a b", "host\n", "", "a;b", "a$(b)", String(repeating: "a", count: 65)] {
            #expect(FallbackTerminalController.remoteCommand(executable: "/bin/herdr", alias: bad, farSession: "work") == nil, "alias \(bad)")
        }
        for bad in ["-x", "a b", "work\n", "", "a/b", "a;b"] {
            #expect(FallbackTerminalController.remoteCommand(executable: "/bin/herdr", alias: "box", farSession: bad) == nil, "session \(bad)")
        }
        #expect(FallbackTerminalController.remoteCommand(executable: "herdr", alias: "box", farSession: "work") == nil)
    }

    @Test func theLocalCommandIsUnchanged() {
        let ep = HerdrEndpoint(session: "work", socketDirectory: "/tmp/x", binaryPath: "/bin/herdr")
        #expect(FallbackTerminalController.command(for: ep)?.args == ["session", "attach", "work"])
    }

    @Test func aScriptedLaunchRunsOnlyTheStandIn() {
        let yes: (String) -> Bool = { _ in true }
        #expect(FallbackTerminalController.remoteBinary(scripted: true, standIn: nil, installed: "/bin/herdr", isExecutable: yes) == nil)
        #expect(FallbackTerminalController.remoteBinary(scripted: true, standIn: "stand-in", installed: "/bin/herdr", isExecutable: yes) == nil)
        #expect(FallbackTerminalController.remoteBinary(scripted: true, standIn: "/t/stand-in", installed: "/bin/herdr", isExecutable: { _ in false }) == nil)
        #expect(FallbackTerminalController.remoteBinary(scripted: true, standIn: "/t/stand-in", installed: "/bin/herdr", isExecutable: yes) == "/t/stand-in")
        #expect(FallbackTerminalController.remoteBinary(scripted: false, standIn: "/t/stand-in", installed: "/bin/herdr", isExecutable: yes) == "/bin/herdr")
    }

    @Test func theEnvironmentNamesTheClientConfigAndNoSessionOrPaneOfThisMac() {
        let base = ["HERDR_SESSION": "a", "HERDR_PANE_ID": "p", "HERDR_SOCKET_PATH": "/s", "HOME": "/h"]
        let env = FallbackTerminalController.clientEnvironment(base: base, clientConfig: URL(fileURLWithPath: "/tmp/c.toml"))
        #expect(env == ["HOME": "/h", "TERM": "xterm-256color", "COLORTERM": "truecolor", "HERDR_CONFIG_PATH": "/tmp/c.toml"])
    }

    @Test func theLastLineOfAScreen() {
        #expect(FallbackTerminalController.lastLine(fromRows: ["one", "  two  ", "", ""]) == "two")
        #expect(FallbackTerminalController.lastLine(fromRows: ["", " "]) == nil)
    }
}
