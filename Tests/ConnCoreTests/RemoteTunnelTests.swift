import Testing
import Foundation
@testable import ConnCore

/// The pure rules of a remote Herdr tunnel (`RemoteTunnel.swift`). These carry the safety claims (the argument list, the refusals, the classifier), so none of them is to be loosened.
@Suite("Remote tunnel rules") struct RemoteTunnelTests {
    private let spec = RemoteMachineSpec(id: "mbp", alias: "my-macbook", farSession: "work")
    private let local = "/tmp/conn-501/mbp-0a1b2c/herdr.sock"
    private let far = "/Users/x/.config/herdr/sessions/work/herdr.sock"

    // MARK: the argument list

    @Test func theTunnelArgumentListIsExactlyThisOne() throws {
        let args = try RemoteTunnelArguments.tunnel(spec: spec, localSocket: local, farSocket: far)
        #expect(args == ["-N", "-T",
                         "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ForwardAgent=no", "-o", "ForwardX11=no",
                         "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=3", "-o", "ConnectTimeout=8",
                         "-o", "StreamLocalBindUnlink=yes",
                         "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "ControlPersist=no", "-o", "PermitLocalCommand=no",
                         "-L", "\(local):\(far)", "my-macbook"])
    }

    @Test func noElementIsAReverseForwardOrAnythingOutsideTheClosedSet() throws {
        for args in [try RemoteTunnelArguments.tunnel(spec: spec, localSocket: local, farSocket: far), try RemoteTunnelArguments.discovery(spec: spec)] {
            #expect(!args.contains { $0 == "-R" || $0.hasPrefix("-R") })
            #expect(!args.contains("-A") && !args.contains("-X") && !args.contains("-Y") && !args.contains("-D"))
            // Every `-o` is followed by a name in the closed set, and the only flags are -N, -T, -o and -L (`--json` is the far herdr's own word, after the alias).
            var i = 0
            while i < args.count {
                if args[i] == "-o" { #expect(RemoteTunnelArguments.optionNames.contains(args[i + 1].split(separator: "=")[0].description)); i += 2; continue }
                if args[i] == "-L" { i += 2; continue }
                if args[i].hasPrefix("-") { #expect(["-N", "-T", "--json"].contains(args[i])) }
                i += 1
            }
        }
    }

    @Test func theOptionNamesAreTheContractsSetPlusTheUnlink() {
        let contract: Set = ["BatchMode", "StrictHostKeyChecking", "ForwardAgent", "ForwardX11", "ExitOnForwardFailure", "ServerAliveInterval", "ServerAliveCountMax", "ConnectTimeout"]
        #expect(Set(RemoteTunnelArguments.sharedOptions.map(\.name)) == contract)
        // The tunnel adds its own: the unlink, and four that keep the child the only owner of its forward whatever the alias's ssh config says (connection sharing, a local command).
        #expect(Set(RemoteTunnelArguments.optionNames) == contract.union(["StreamLocalBindUnlink", "ControlMaster", "ControlPath", "ControlPersist", "PermitLocalCommand"]))
        let extras = Dictionary(uniqueKeysWithValues: RemoteTunnelArguments.tunnelOptions.map { ($0.name, $0.value) })
        #expect(extras["ControlMaster"] == "no" && extras["ControlPath"] == "none" && extras["ControlPersist"] == "no" && extras["PermitLocalCommand"] == "no")
        let byName = Dictionary(uniqueKeysWithValues: RemoteTunnelArguments.sharedOptions.map { ($0.name, $0.value) })
        #expect(byName["BatchMode"] == "yes" && byName["StrictHostKeyChecking"] == "yes" && byName["ForwardAgent"] == "no" && byName["ForwardX11"] == "no")
    }

    @Test func theDiscoveryCommandUsesTheSameOptionsAndForwardsNothing() throws {
        let args = try RemoteTunnelArguments.discovery(spec: spec)
        #expect(args == ["-T",
                         "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ForwardAgent=no", "-o", "ForwardX11=no",
                         "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=3", "-o", "ConnectTimeout=8",
                         "-o", "StreamLocalBindUnlink=yes",
                         "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "ControlPersist=no", "-o", "PermitLocalCommand=no",
                         "my-macbook", "herdr", "session", "list", "--json"])
        #expect(!args.contains("-L") && !args.contains("-N"))
        var withBin = spec; withBin.farHerdrBin = "/opt/homebrew/bin/herdr"
        #expect(try RemoteTunnelArguments.discovery(spec: withBin).suffix(4).first == "/opt/homebrew/bin/herdr")
    }

    // MARK: refusals

    private static let hostile = ["-oProxyCommand=x", "a b", "a;b", "a\nb", "$(x)", "`x`", "a|b", "a&b", "a'b", "a\"b", "a\\b", "a*b", "a>b", "", "-", "a:b"]

    @Test func everyBadAliasIsRefusedAndBuildsNothing() {
        for bad in Self.hostile + ["-leading", String(repeating: "a", count: 65)] {
            let s = RemoteMachineSpec(id: "mbp", alias: bad, farSession: "work")
            #expect(s.problem != nil, "alias \(bad.debugDescription)")
            #expect(throws: RemoteTunnelRefusal.self) { try RemoteTunnelArguments.tunnel(spec: s, localSocket: local, farSocket: far) }
            #expect(throws: RemoteTunnelRefusal.self) { try RemoteTunnelArguments.discovery(spec: s) }
        }
        #expect(RemoteMachineSpec(id: "mbp", alias: String(repeating: "a", count: 64), farSession: "work").problem == nil)
        #expect(RemoteMachineSpec(id: "mbp", alias: "user@host.example-1_x", farSession: "work").problem == nil)
    }

    @Test func everyBadFarSessionIsRefused() {
        for bad in Self.hostile + ["-h", String(repeating: "a", count: 65)] {
            #expect(RemoteMachineSpec(id: "mbp", alias: "m", farSession: bad).problem != nil, "session \(bad.debugDescription)")
        }
        #expect(RemoteMachineSpec(id: "mbp", alias: "m", farSession: "demo.2-b_c").problem == nil)
    }

    @Test func everyBadMachineIdIsRefused() {
        for bad in ["", "Mbp", "1mbp", "-mbp", "m_b", "m b", "mbp;x", String(repeating: "a", count: 17), "mbp\n"] {
            #expect(RemoteMachineSpec(id: bad, alias: "m", farSession: "w").problem != nil, "id \(bad.debugDescription)")
        }
        #expect(RemoteMachineSpec(id: "a", alias: "m", farSession: "w").problem == nil)
        #expect(RemoteMachineSpec(id: String(repeating: "a", count: 16), alias: "m", farSession: "w").problem == nil)
    }

    @Test func farPathsMustBeAbsoluteAndPlain() throws {
        for bad in ["relative/herdr.sock", "", "/a b/herdr.sock", "/a;b", "/a\nb", "/$(x)", "/`x`", "/a:b", "/a'b", "/" + String(repeating: "a", count: 201), "~/x"] {
            #expect(!RemoteTunnel.validFarPath(bad), "path \(bad.debugDescription)")
            var s = spec; s.farSocket = bad
            #expect(s.problem != nil)
            #expect(throws: RemoteTunnelRefusal.self) { try RemoteTunnelArguments.tunnel(spec: spec, localSocket: local, farSocket: bad) }
            var b = spec; b.farHerdrBin = bad
            #expect(b.problem != nil)
        }
        #expect(RemoteTunnel.validFarPath("/Users/x/.config/herdr/sessions/work/herdr.sock"))
    }

    @Test func aTrailingNewlineOrAnyControlCharacterIsRefusedEverywhere() {
        // ICU's `$` matches before a final newline, so each validator also refuses control characters on its own.
        for bad in ["host\n", "host\r", "ho\tst", "host\u{7f}", "\nhost"] {
            #expect(!RemoteTunnel.validAlias(bad), "alias \(bad.debugDescription)")
            #expect(!RemoteTunnel.validFarSession(bad), "session \(bad.debugDescription)")
            #expect(!RemoteTunnel.validID(bad), "id \(bad.debugDescription)")
        }
        #expect(!RemoteTunnel.validFarPath("/far/herdr.sock\n") && !RemoteTunnel.validLocalSocket("/tmp/c/herdr.sock\n"))
        #expect(RemoteMachineSpec(id: "mbp", alias: "host\n", farSession: "work").problem != nil)
        #expect(RemoteMachineSpec(id: "mbp", alias: "host", farSession: "work", farSocket: "/far/herdr.sock\n").problem != nil)
        if case .success = RemoteMachineSpec.parse(flag: "mbp=host:work:/far/herdr.sock\n") { Issue.record("a far socket with a newline was accepted") }
    }

    @Test func theLocalSocketIsAtMostAHundredBytesAndHasNoColon() throws {
        let ok = "/tmp/c/" + String(repeating: "a", count: 93)       // 7 + 93 = 100 bytes
        #expect(ok.utf8.count == 100 && RemoteTunnel.validLocalSocket(ok))
        #expect(!RemoteTunnel.validLocalSocket(ok + "a"))
        #expect(RemoteTunnel.validLocalSocket("/Users/x/Library/Application Support/Conn/tunnels/mbp-0a1b2c/herdr.sock"))
        for bad in ["relative.sock", "/tmp/a:b/herdr.sock", "/tmp/a\nb", "/tmp/$(x)/s", ""] { #expect(!RemoteTunnel.validLocalSocket(bad), "local \(bad.debugDescription)") }
        #expect(throws: RemoteTunnelRefusal.self) { try RemoteTunnelArguments.tunnel(spec: spec, localSocket: ok + "a", farSocket: far) }
    }

    // MARK: the flag

    @Test func theFlagValueParsesIntoASpecOrARefusal() throws {
        let a = try RemoteMachineSpec.parse(flag: "mbp=my-macbook:work").get()
        #expect(a == RemoteMachineSpec(id: "mbp", alias: "my-macbook", farSession: "work"))
        let b = try RemoteMachineSpec.parse(flag: "mbp=me@host:work:/Users/x/.config/herdr/sessions/work/herdr.sock").get()
        #expect(b.alias == "me@host" && b.farSocket == "/Users/x/.config/herdr/sessions/work/herdr.sock")
        for bad in ["", "mbp", "mbp=", "=a:b", "mbp=a", "mbp=a:b:c:d", "mbp=-a:b", "Mbp=a:b", "mbp=a:-b", "mbp=a:b:rel", "mbp=a b:c"] {
            if case .success = RemoteMachineSpec.parse(flag: bad) { Issue.record("accepted \(bad.debugDescription)") }
        }
    }

    // MARK: the far socket answer

    @Test func theFarSocketComesFromTheSessionListAndMustPassThePathRule() {
        let list = #"{"result":{"sessions":[{"name":"default","default":true,"running":false,"socket_path":"/h/herdr.sock"},{"name":"work","default":false,"running":true,"session_dir":"/h/sessions/work","socket_path":"/h/sessions/work/herdr.sock"},{"name":"idle","running":false,"socket_path":"/h/sessions/idle/herdr.sock"},{"name":"odd","running":true,"socket_path":"/h/a b/herdr.sock"}]}}"#
        #expect(RemoteTunnelArguments.farSocket(fromSessionList: Data(list.utf8), session: "work") == "/h/sessions/work/herdr.sock")
        #expect(RemoteTunnelArguments.farSocket(fromSessionList: Data(list.utf8), session: "idle") == nil)      // stopped
        #expect(RemoteTunnelArguments.farSocket(fromSessionList: Data(list.utf8), session: "odd") == nil)       // a path with a space
        #expect(RemoteTunnelArguments.farSocket(fromSessionList: Data(list.utf8), session: "none") == nil)
        #expect(RemoteTunnelArguments.farSocket(fromSessionList: Data("not json".utf8), session: "work") == nil)
        #expect(RemoteTunnelArguments.farSocket(fromSessionList: Data(#"{"sessions":[{"name":"work","running":true,"socket_path":"/h/w.sock"}]}"#.utf8), session: "work") == "/h/w.sock")
    }

    // MARK: the folder

    @Test func theSocketLivesUnderApplicationSupportUnlessThePathIsTooLong() throws {
        let p = try RemoteTunnelPlace.make(machine: "mbp", instance: "0a1b2c", support: "/Users/x/Library/Application Support", uid: 501)
        #expect(p.directory == "/Users/x/Library/Application Support/Conn/tunnels" && p.session == "mbp-0a1b2c")
        #expect(p.socketPath == "/Users/x/Library/Application Support/Conn/tunnels/mbp-0a1b2c/herdr.sock")
        #expect(HerdrEndpoint.validSession(p.session))
        let long = try RemoteTunnelPlace.make(machine: "mbp", instance: "0a1b2c", support: "/Users/" + String(repeating: "x", count: 60) + "/Library/Application Support", uid: 501)
        #expect(long.directory == "/tmp/conn-501" && long.socketPath == "/tmp/conn-501/mbp-0a1b2c/herdr.sock")
        #expect(long.socketPath.utf8.count <= 100)
        let widest = try RemoteTunnelPlace.make(machine: String(repeating: "a", count: 16), instance: "ffffff", support: String(repeating: "/x", count: 60), uid: 4_294_967_295)
        #expect(widest.socketPath.utf8.count <= 100)
        #expect(throws: RemoteTunnelRefusal.self) { try RemoteTunnelPlace.make(machine: "Bad", instance: "0a1b2c", support: "/s", uid: 1) }
        #expect(throws: RemoteTunnelRefusal.self) { try RemoteTunnelPlace.make(machine: "mbp", instance: "xyz", support: "/s", uid: 1) }
    }

    @Test func aSocketPathNamesAPlaceOnlyInTheShapesMakeBuilds() throws {
        // A support folder given with a trailing slash (`CONN_STATE_DIR=/x/`) leaves `//` in the path `make` builds.
        for support in ["/Users/x/Library/Application Support", "/s/state/", "/Users/" + String(repeating: "x", count: 60) + "/Library/Application Support"] {
            let made = try RemoteTunnelPlace.make(machine: "my-mbp", instance: "0a1b2c", support: support, uid: 501)
            #expect(RemoteTunnelPlace.of(socketPath: made.socketPath, uid: 501) == made)
        }
        for path in ["/Users/x/.config/herdr/sessions/work-0a1b2c/herdr.sock",      // Herdr's own folder
                     "/tmp/conn-502/mbp-0a1b2c/herdr.sock",                        // another user's short folder
                     "/s/Conn/tunnels/mbp/herdr.sock",                             // no instance id
                     "/s/Conn/tunnels/mbp-0a1b2/herdr.sock",
                     "/s/Conn/tunnels/Mbp-0a1b2c/herdr.sock",
                     "/s/Conn/tunnels/mbp-0a1b2c/other.sock",
                     "/s/Conn/tunnels/../mbp-0a1b2c/herdr.sock",
                     "/s/Conn/tunnels//mbp-0a1b2c/herdr.sock",
                     "s/Conn/tunnels/mbp-0a1b2c/herdr.sock",
                     "/herdr.sock", ""] {
            #expect(RemoteTunnelPlace.of(socketPath: path, uid: 501) == nil, "\(path)")
        }
    }

    @Test func instanceIdsAreSixHexDigitsAndDiffer() {
        let ids = Set((0..<50).map { _ in RemoteTunnelPlace.newInstanceID() })
        #expect(ids.allSatisfy { $0.range(of: "^[0-9a-f]{6}$", options: .regularExpression) != nil })
        #expect(ids.count > 40)
    }

    // MARK: the classifier

    @Test func theClassifierIsAClosedTable() {
        typealias C = RemoteStderrClass
        #expect(C.classify(["user@host: Permission denied (publickey,password)."]) == .signInNeeded)
        #expect(C.classify(["Received disconnect from 1.2.3.4 port 22:2: Too many authentication failures"]) == .signInNeeded)
        #expect(C.classify(["No more authentication methods to try."]) == .signInNeeded)
        #expect(C.classify(["No ED25519 host key is known for h and you have requested strict checking.", "Host key verification failed."]) == .hostKeyProblem)
        #expect(C.classify(["@@@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @@@", "Permission denied"]) == .hostKeyProblem)   // a changed key wins over a sign-in line
        #expect(C.classify(["channel 2: open failed: connect failed: No such file or directory"]) == .farSocketMissing)
        #expect(C.classify(["ssh: connect to host h port 22: Operation timed out"]) == .other("ssh: connect to host h port 22: Operation timed out"))
        #expect(C.classify([]) == .other(""))
        #expect(C.classify(["", "  "]) == .other(""))
    }

    @Test func staleChannelLinesDoNotDecideWhyTheProcessEnded() {
        typealias C = RemoteStderrClass
        let channel = "channel 7: open failed: connect failed: No such file or directory"
        // A live tunnel prints one such line for every refused connection; when ssh then ends for another reason, that reason decides.
        #expect(C.classify([channel, channel, "Timeout, server h not responding."]) == .other("Timeout, server h not responding."))
        #expect(C.classify([channel, "user@h: Permission denied (publickey)."]) == .signInNeeded)
        // The far socket refusing the far user is not "Herdr is not running there", and not a sign-in need either.
        #expect(C.classify(["channel 2: open failed: connect failed: Permission denied"]) == .other("channel 2: open failed: connect failed: Permission denied"))
        #expect(C.classify([channel]) == .farSocketMissing)
    }

    @Test func anUnknownLineIsSanitisedAndCapped() {
        let nasty = "boom\u{1b}[31m red \u{0}\u{7}\n" + String(repeating: "x", count: 400)
        guard case .other(let detail) = RemoteStderrClass.classify(["first", nasty]) else { Issue.record("not other"); return }
        #expect(detail.count <= 120)
        #expect(!detail.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f })
        #expect(RemoteTunnel.sanitize("a\t\tb\n\nc") == "a b c")
    }

    // MARK: the states and their words

    @Test func onlyAnAnsweringTunnelIsUpAndOnlyAFailureOffersReconnect() {
        let since = Date(timeIntervalSince1970: 0)
        let all: [RemoteTunnelState] = [.connecting, .up(RemoteHerdrInfo()), .signInNeeded, .hostKeyProblem, .herdrNotRunning, .notReachable(since: since, detail: "x"), .unknownReply, .refused("bad")]
        #expect(all.filter(\.isUp).count == 1)
        #expect(all.filter(\.offersReconnect).count == 6)
        #expect(!RemoteTunnelState.connecting.offersReconnect && !RemoteTunnelState.up(RemoteHerdrInfo()).offersReconnect)
    }

    @Test func theStatusLineReadsAsPlainWords() {
        let utc = TimeZone(identifier: "UTC")!
        func line(_ s: RemoteTunnelState, sending: Bool = false) -> String { RemoteStatusText.line(id: "mbp", state: s, alias: "my-macbook", sending: sending, timeZone: utc) }
        #expect(line(.up(RemoteHerdrInfo())) == "mbp \u{00b7} tunnel up \u{00b7} Herdr sending: off")
        #expect(line(.up(RemoteHerdrInfo(version: "0.9.5")), sending: true) == "mbp \u{00b7} tunnel up (Herdr 0.9.5) \u{00b7} Herdr sending: on")
        #expect(line(.connecting) == "mbp \u{00b7} connecting \u{00b7} Herdr sending: off")
        #expect(line(.signInNeeded).contains("sign-in needed") && line(.signInNeeded).contains("ssh my-macbook"))
        #expect(line(.hostKeyProblem).contains("never accepts a key"))
        #expect(line(.herdrNotRunning) == "mbp \u{00b7} Herdr is not running there \u{00b7} Herdr sending: off")
        #expect(line(.notReachable(since: Date(timeIntervalSince1970: 3600 * 14 + 60 * 32), detail: "timed out")) == "mbp \u{00b7} not reachable since 14:32 (timed out) \u{00b7} Herdr sending: off")
        #expect(line(.notReachable(since: Date(timeIntervalSince1970: 0), detail: "")).contains("not reachable since 00:00") && !line(.notReachable(since: Date(timeIntervalSince1970: 0), detail: "")).contains("()"))
        #expect(line(.unknownReply).contains("shape Conn does not know"))
        #expect(line(.refused("bad alias")).contains("not started: bad alias"))
    }

    @Test func aPingReplyIsReadTolerantly() {
        let full = RemoteHerdrInfo(pingResult: ["type": "pong", "version": "0.9.5", "protocol": 22, "endpoint_protocol_generation": 1])
        #expect(full == RemoteHerdrInfo(version: "0.9.5", protocolVersion: 22, endpointGeneration: 1))
        #expect(RemoteHerdrInfo(pingResult: ["type": "pong"]) == RemoteHerdrInfo())
        #expect(RemoteHerdrInfo(pingResult: ["version": 5, "protocol": "x"]) == RemoteHerdrInfo())
    }

    // MARK: which program plays ssh

    @Test func theRealSshStartsOnlyForAPersonsOwnLaunch() throws {
        let own = try RemoteSSHChoice.resolve(scripted: false, standIn: nil).get()
        #expect(own == RemoteSSHChoice(executable: "/usr/bin/ssh", keepAgent: true))
        // A stray CONN_REMOTE_SSH never swaps the program in a person's own launch.
        #expect(try RemoteSSHChoice.resolve(scripted: false, standIn: "/tmp/evil", isExecutable: { _ in true }).get().executable == "/usr/bin/ssh")
    }

    @Test func aScriptedLaunchWithoutTheStandInRefusesToStartATunnel() throws {
        for standIn in [nil, "", "relative/ssh", "/not/executable"] {
            if case .success(let c) = RemoteSSHChoice.resolve(scripted: true, standIn: standIn, isExecutable: { _ in false }) { Issue.record("scripted launch got \(c)") }
        }
        let ok = try RemoteSSHChoice.resolve(scripted: true, standIn: "/repo/tools/fake-ssh-relay.py", isExecutable: { $0 == "/repo/tools/fake-ssh-relay.py" }).get()
        #expect(ok == RemoteSSHChoice(executable: "/repo/tools/fake-ssh-relay.py", keepAgent: false))
        if case .failure(let why) = RemoteSSHChoice.resolve(scripted: true, standIn: nil) { #expect(why.reason.contains("CONN_REMOTE_SSH")) }
    }
}
