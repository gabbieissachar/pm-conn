import Testing
import Foundation
@testable import ConnCore

/// What a launch whose one endpoint is a remote machine starts with (`LaunchPlan.make(remote:)`, `HerdrEndpoint.remote`): never a Herdr client, and nothing that reaches for a local `herdr`.
@Suite("Remote launch") struct RemoteLaunchTests {
    @Test func aRemoteLaunchOpensOnTheAgentViewAndNeverAttachesAClient() {
        let own = LaunchPlan.make(requested: nil, scripted: false, opensFiles: false, agentViewEnabled: true, remote: true)
        #expect(own == LaunchPlan(mode: .agent, attachesClient: false))
        // Even with an explicit client view asked for, nothing attaches by itself.
        let asked = LaunchPlan.make(requested: .herdr, scripted: false, opensFiles: false, agentViewEnabled: true, remote: true)
        #expect(asked.mode == .herdr && !asked.attachesClient)
        // A launch without a remote machine is as it was.
        #expect(LaunchPlan.make(requested: nil, scripted: false, opensFiles: false, agentViewEnabled: false) == LaunchPlan(mode: .herdr, attachesClient: true))
        #expect(LaunchPlan.make(requested: nil, scripted: true, opensFiles: false, agentViewEnabled: true) == LaunchPlan(mode: .agent, attachesClient: false))
    }

    @Test func aRemoteEndpointHasNoLocalHerdrAndIsNeverAStandIn() {
        let place = RemoteTunnelPlace(directory: "/tmp/conn-501", session: "mbp-0a1b2c")
        let e = HerdrEndpoint.remote(machine: "mbp", place: place)
        #expect(e.isRemote && e.remoteMachine == "mbp")
        #expect(e.session == "mbp-0a1b2c" && e.socketDirectory == "/tmp/conn-501" && e.socketPath == "/tmp/conn-501/mbp-0a1b2c/herdr.sock")
        #expect(e.binaryPath == "")                       // never searched for: findBinary is not asked
        #expect(!e.isStandIn)
        #expect(!HerdrEndpoint(session: "work", socketDirectory: "/x", binaryPath: "").isRemote)
        // No `--write` can name the tunnel's session before it is made: sending is off by construction.
        #expect(!WritePolicy.parse("work,fake").allowsWrites(to: e.session))
    }
}
