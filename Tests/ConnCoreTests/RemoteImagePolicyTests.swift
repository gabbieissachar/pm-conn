import Testing
import Foundation
@testable import ConnCore

/// Which addresses a remote picture of a markdown file may be fetched from, and which redirects are followed (README "Markdown files in the Editor", Pictures).
/// A literal address is resolved by the system without any network; a name is resolved by the stand-in each test gives, so nothing here reaches DNS.
@Suite("Remote picture addresses") struct RemoteImagePolicyTests {
    private static let publicV4: [UInt8] = [93, 184, 216, 34]
    /// A resolver for names: the table's entry, and nothing for a name it does not know.
    private func table(_ names: [String: [[UInt8]]]) -> RemoteImagePolicy.Resolver { { names[$0] ?? [] } }
    private func url(_ s: String) -> URL { URL(string: s)! }
    private func refused(_ v: RemoteImagePolicy.Verdict) -> Bool { if case .refused = v { return true }; return false }

    @Test func aPublicNameIsAllowedAndTheAddressesItResolvesToDecide() {
        let dns = table(["cdn.example.org": [Self.publicV4, [0x26, 0x06, 0x47, 0x00, 0x47, 0x00, 0, 0, 0, 0, 0, 0, 0, 0, 0x11, 0x11]]])
        #expect(RemoteImagePolicy.check(url("https://cdn.example.org/a.png"), resolve: dns) == .allowed)
        #expect(RemoteImagePolicy.check(url("http://CDN.example.org./a.png"), resolve: dns) == .allowed)
    }

    @Test func aNameThatResolvesToAPrivateAddressIsRefusedEvenWhenOtherAddressesAreFine() {
        let dns = table(["rebind.example": [Self.publicV4, [10, 0, 0, 5]], "metadata.example": [[169, 254, 169, 254]], "home.example": [[192, 168, 1, 1]], "lo.example": [[127, 0, 0, 1]],
                         "six.example": [[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]], "gone.example": []])
        for host in ["rebind", "metadata", "home", "lo", "six", "gone"] {
            #expect(refused(RemoteImagePolicy.check(url("https://\(host).example/a.png"), resolve: dns)), "\(host)")
        }
        guard case .refused(let why) = RemoteImagePolicy.check(url("https://lo.example/a.png"), resolve: dns) else { Issue.record("not refused"); return }
        #expect(why == "lo.example is on this computer or a private network")
    }

    @Test func namesThatOnlyMeanSomethingOnAPrivateNetworkAreRefusedWithoutAskingDNS() {
        let asked = Box()
        let dns: RemoteImagePolicy.Resolver = { host in asked.add(host); return [Self.publicV4] }
        for bad in ["http://localhost/a.png", "http://localhost./a.png", "http://app.localhost/a.png", "http://printer.local/a.png", "http://nas/a.png", "http://intranet/a.png",
                    "http://wiki.internal/a.png", "http://router.lan/a.png", "http://x.home.arpa/a.png", "http://2130706433/a.png", "http://017700000001/a.png"] {
            #expect(refused(RemoteImagePolicy.check(url(bad), resolve: dns)), "\(bad)")
        }
        #expect(asked.hosts.isEmpty)
    }

    @Test func literalAddressesInEveryPrivateRangeAreRefusedAndPublicOnesAreNot() {
        // Literals are resolved by the system with no network, so these run the real getaddrinfo path.
        for bad in ["127.0.0.1", "127.1.2.3", "0.0.0.0", "10.0.0.1", "10.255.255.255", "172.16.0.1", "172.31.255.255", "192.168.0.1", "169.254.169.254", "100.64.0.1", "100.127.255.255",
                    "192.0.2.1", "198.18.0.1", "198.51.100.7", "203.0.113.9", "224.0.0.1", "239.255.255.250", "240.0.0.1", "255.255.255.255",
                    "0x7f.1", "0x7f.0.0.1", "127.1", "[::1]", "[::]", "[fe80::1]", "[fd00::1]", "[fc00::1]", "[ff02::1]", "[::ffff:127.0.0.1]", "[::ffff:10.0.0.1]", "[::ffff:169.254.169.254]",
                    "[2001:db8::1]", "[2002:7f00:1::1]", "[64:ff9b::7f00:1]"] {
            #expect(refused(RemoteImagePolicy.check(url("http://\(bad)/a.png"))), "\(bad)")
        }
        for good in ["8.8.8.8", "1.1.1.1", "93.184.216.34", "172.15.255.255", "172.32.0.1", "100.63.255.255", "100.128.0.1", "169.253.1.1", "192.169.0.1", "198.20.0.1",
                     "[2606:4700:4700::1111]", "[::ffff:8.8.8.8]", "[64:ff9b::808:808]", "[2002:808:808::1]"] {
            #expect(RemoteImagePolicy.check(url("https://\(good)/a.png")) == .allowed, "\(good)")
        }
    }

    @Test func addressesAreJudgedByTheirBytes() {
        #expect(!RemoteImagePolicy.isPublic([]) && !RemoteImagePolicy.isPublic([1, 2, 3]) && !RemoteImagePolicy.isPublic(Array(repeating: 0x20, count: 15)))
        #expect(RemoteImagePolicy.isPublic([8, 8, 8, 8]) && !RemoteImagePolicy.isPublic([127, 0, 0, 1]))
        #expect(!RemoteImagePolicy.isPublic([0x3F, 0xFF, 0x01] + Array(repeating: 0, count: 13)))
        #expect(RemoteImagePolicy.isPublic([0x3F, 0xFE] + Array(repeating: 0, count: 13) + [1]))
    }

    @Test func theAddressAConnectionLandedOnIsJudgedAsItIsReported() {
        for good in ["8.8.8.8", "93.184.216.34", "2606:4700:4700::1111", "::ffff:8.8.8.8"] { #expect(RemoteImagePolicy.connectedAddressIsPublic(good), "\(good)") }
        for bad in ["127.0.0.1", "10.1.2.3", "169.254.169.254", "100.64.0.9", "::1", "fe80::1%en0", "fd00::7", "::ffff:10.0.0.1", "", "example.com", "999.1.1.1", "8.8.8.8.8"] {
            #expect(!RemoteImagePolicy.connectedAddressIsPublic(bad), "\(bad)")
        }
    }

    @Test func onlyHttpAndHttpsWithoutCredentialsAreFetched() {
        let dns = table(["cdn.example.org": [Self.publicV4]])
        for bad in ["ftp://cdn.example.org/a.png", "file:///etc/passwd", "https://user:pw@cdn.example.org/a.png", "https://user@cdn.example.org/a.png", "javascript:alert(1)", "https://"] {
            if let u = URL(string: bad) { #expect(refused(RemoteImagePolicy.check(u, resolve: dns)), "\(bad)") }
        }
    }

    @Test func aRedirectIsFollowedOnlyToAnotherPublicAddress() {
        let dns = table(["a.example": [Self.publicV4], "b.example": [[8, 8, 4, 4]], "lo.example": [[127, 0, 0, 1]]])
        let secure = url("https://a.example/p.png"), plain = url("http://a.example/p.png")
        #expect(RemoteImagePolicy.checkRedirect(from: secure, to: url("https://b.example/q.png"), hops: 1, resolve: dns) == .allowed)
        #expect(RemoteImagePolicy.checkRedirect(from: plain, to: url("https://b.example/q.png"), hops: 1, resolve: dns) == .allowed)
        #expect(RemoteImagePolicy.checkRedirect(from: plain, to: url("http://b.example/q.png"), hops: 1, resolve: dns) == .allowed)
        // From an http address, so it is the target's address that refuses each of these and not the step down from https.
        for bad in ["http://127.0.0.1:8768/x", "http://localhost:8768/x", "http://lo.example/x", "http://169.254.169.254/latest/meta-data/", "http://[::1]/x", "http://10.0.0.1/x",
                    "http://b.example:80@127.0.0.1/x", "http://user:pw@b.example/x", "ftp://b.example/x"] {
            #expect(refused(RemoteImagePolicy.checkRedirect(from: plain, to: url(bad), hops: 1, resolve: dns)), "\(bad)")
        }
        // And from https to an https address in a private range.
        for bad in ["https://127.0.0.1/x", "https://lo.example/x", "https://192.168.0.1/x"] {
            #expect(refused(RemoteImagePolicy.checkRedirect(from: secure, to: url(bad), hops: 1, resolve: dns)), "\(bad)")
        }
        guard case .refused(let why) = RemoteImagePolicy.checkRedirect(from: plain, to: url("http://169.254.169.254/x"), hops: 1, resolve: dns) else { Issue.record("not refused"); return }
        #expect(why.hasPrefix("it redirected to 169.254.169.254: "))
    }

    @Test func aRedirectFromHttpsToHttpAndAChainOfMoreThanFiveAreRefused() {
        let dns = table(["a.example": [Self.publicV4], "b.example": [[8, 8, 4, 4]]])
        #expect(refused(RemoteImagePolicy.checkRedirect(from: url("https://a.example/p"), to: url("http://b.example/q"), hops: 1, resolve: dns)))
        #expect(RemoteImagePolicy.checkRedirect(from: url("https://a.example/p"), to: url("https://b.example/q"), hops: RemoteImagePolicy.maxRedirects, resolve: dns) == .allowed)
        #expect(refused(RemoteImagePolicy.checkRedirect(from: url("https://a.example/p"), to: url("https://b.example/q"), hops: RemoteImagePolicy.maxRedirects + 1, resolve: dns)))
    }

    @Test func aRemotePlaceholderShowsTheWholeAddressAsItsTooltipWithoutAUserName() throws {
        let r = try MarkdownFixtures.render("![a](https://cdn.example.org/path/a.png?x=1) ![b](https://user:secret@host.example/b.png)")
        #expect(r.html.contains(#"title="https://cdn.example.org/path/a.png?x=1""#))
        #expect(r.html.contains(#"title="https://host.example/b.png""#))
        #expect(!r.html.contains(#"title="https://user"#))
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [String] = []
        func add(_ h: String) { lock.lock(); seen.append(h); lock.unlock() }
        var hosts: [String] { lock.lock(); defer { lock.unlock() }; return seen }
    }
}
