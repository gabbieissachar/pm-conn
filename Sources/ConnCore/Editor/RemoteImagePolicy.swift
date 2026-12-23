// Which addresses Conn may fetch a remote picture of a markdown file from, after the person clicked Load on it (README "Markdown files in the Editor", Pictures).
// The placeholder names the host in the file; the fetch has to stay with that kind of address. Without this rule a file could name a public host that answers
// with a redirect to an address inside the person's own network (a router page, a cloud metadata address, a dev server on this Mac) and make Conn send
// a request there: no cookies, no credentials and only a picture is taken back, but the request itself is the harm. So every address, the first and each
// hop of a redirect, must be a public internet address: not a name that only means something on this computer or a private network, and not an address
// that any of its names resolves to in a loopback, link-local, private, shared (carrier-grade NAT), multicast, reserved or documentation range.
import Foundation
#if canImport(Darwin)
import Darwin
#endif

public enum RemoteImagePolicy {
    /// The addresses a host name resolves to, as raw bytes (4 for IPv4, 16 for IPv6); empty when it does not resolve. Tests give their own.
    public typealias Resolver = @Sendable (String) -> [[UInt8]]

    public enum Verdict: Equatable, Sendable {
        case allowed
        /// The reason, in words a person can read ("example.test is on this computer or a private network").
        case refused(String)
    }

    /// The system's own resolver (`getaddrinfo`). Blocks.
    public static let system: Resolver = { host in systemResolve(host) }

    /// `connectedAddressIsPublic` as a value to hand on.
    public static let connectedCheck: @Sendable (String) -> Bool = { connectedAddressIsPublic($0) }

    /// The most redirects one fetch follows.
    public static let maxRedirects = 5

    /// Names that mean something only on this computer or a private network, whatever they resolve to.
    private static let localSuffixes = [".localhost", ".local", ".localdomain", ".internal", ".lan", ".home.arpa", ".intranet", ".corp", ".home"]

    /// Whether Conn may fetch from `url`. Resolving the host can block, so call this off the main thread.
    public static func check(_ url: URL, resolve: Resolver = RemoteImagePolicy.system) -> Verdict {
        guard MarkdownLinks.remoteImageURL(url.absoluteString) != nil, var host = url.host?.lowercased() else { return .refused("it is not a web address Conn loads pictures from") }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        while host.hasSuffix(".") { host.removeLast() }
        let privateWords = "\(host) is on this computer or a private network"
        guard !host.isEmpty else { return .refused("the address has no host") }
        // A name that is not dotted (`nas`, `localhost`, and the whole-number forms of an address such as 2130706433) and the names a private network gives itself.
        guard host.contains(":") || host.contains(".") else { return .refused(privateWords) }
        if host == "localhost" || localSuffixes.contains(where: { host.hasSuffix($0) }) { return .refused(privateWords) }
        let addresses = resolve(host)
        guard !addresses.isEmpty else { return .refused("\(host) does not resolve to an address") }
        guard addresses.allSatisfy(isPublic) else { return .refused(privateWords) }
        return .allowed
    }

    /// Whether Conn may follow a redirect from `from` to `to`, `hops` being the number of redirects followed so far, this one included.
    public static func checkRedirect(from: URL, to: URL, hops: Int, resolve: Resolver = RemoteImagePolicy.system) -> Verdict {
        guard hops <= maxRedirects else { return .refused("it redirected more than \(maxRedirects) times") }
        if from.scheme?.lowercased() == "https", to.scheme?.lowercased() != "https" { return .refused("it redirected from https to http") }
        switch check(to, resolve: resolve) {
        case .allowed: return .allowed
        case .refused(let why): return .refused("it redirected to \(to.host ?? "another address"): \(why)")
        }
    }

    /// Whether an address (4 or 16 bytes) is a public internet address.
    public static func isPublic(_ b: [UInt8]) -> Bool {
        if b.count == 4 {
            let (a, c) = (b[0], b[1])
            switch a {
            case 0, 10, 127: return false                                // this network, private, loopback
            case 100: return !(c >= 64 && c <= 127)                      // shared address space (carrier-grade NAT)
            case 169: return c != 254                                    // link local, the cloud metadata address
            case 172: return !(c >= 16 && c <= 31)                       // private
            case 192:
                if c == 168 { return false }                             // private
                if c == 0 && b[2] == 0 { return false }                  // protocol assignments
                if c == 0 && b[2] == 2 { return false }                  // documentation
                if c == 88 && b[2] == 99 { return false }                // 6to4 relay
                return true
            case 198:
                if c == 18 || c == 19 { return false }                   // benchmarking
                if c == 51 && b[2] == 100 { return false }               // documentation
                return true
            case 203: return !(c == 0 && b[2] == 113)                    // documentation
            case 224...255: return false                                 // multicast, reserved and the broadcast address
            default: return true
            }
        }
        guard b.count == 16 else { return false }
        let head10 = b[0..<10].allSatisfy { $0 == 0 }
        if head10, b[10] == 0xFF, b[11] == 0xFF { return isPublic(Array(b[12..<16])) }                  // IPv4 mapped
        if b[0] == 0, b[1] == 0x64, b[2] == 0xFF, b[3] == 0x9B, b[4..<12].allSatisfy({ $0 == 0 }) { return isPublic(Array(b[12..<16])) } // NAT64 (64:ff9b::/96)
        if b[0] == 0x20, b[1] == 0x02 { return isPublic(Array(b[2..<6])) }                              // 6to4 carries an IPv4 address
        guard b[0] & 0xE0 == 0x20 else { return false }                                                 // only global unicast (2000::/3) is public
        if b[0] == 0x20, b[1] == 0x01, b[2] == 0x0D, b[3] == 0xB8 { return false }                      // documentation
        if b[0] == 0x20, b[1] == 0x01, b[2] == 0x00, b[3] == 0x00 { return false }                      // Teredo
        if b[0] == 0x3F, b[1] == 0xFF, b[2] & 0xF0 == 0 { return false }                                // documentation (3fff::/20)
        return true
    }

    /// Whether the address a connection actually landed on (`URLSessionTaskTransactionMetrics.remoteAddress`: "93.184.216.34", "2606:4700::1111", "fe80::1%en0") is a public internet address.
    /// What does not read as an address is not public. This is the second look, after the connection, at what `check` judged by name: a name that answered with a public address
    /// to Conn and with another to the connection (DNS rebinding) is caught here, though only after the request has gone.
    public static func connectedAddressIsPublic(_ address: String) -> Bool {
        let bare = address.split(separator: "%", maxSplits: 1).first.map(String.init) ?? address
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET, bare, &v4) == 1 { return isPublic(withUnsafeBytes(of: v4) { Array($0) }) }
        if inet_pton(AF_INET6, bare, &v6) == 1 { return isPublic(withUnsafeBytes(of: v6) { Array($0) }) }
        return false
    }

    /// The addresses `host` resolves to, as the system resolves it (the whole-number and hexadecimal forms of an IPv4 address included). Blocks.
    public static func systemResolve(_ host: String) -> [[UInt8]] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var found: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &found) == 0, let first = found else { return [] }
        defer { freeaddrinfo(first) }
        var out: [[UInt8]] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let entry = cursor {
            if let sa = entry.pointee.ai_addr {
                if entry.pointee.ai_family == AF_INET {
                    sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { p in out.append(withUnsafeBytes(of: p.pointee.sin_addr) { Array($0) }) }
                } else if entry.pointee.ai_family == AF_INET6 {
                    sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { p in out.append(withUnsafeBytes(of: p.pointee.sin6_addr) { Array($0) }) }
                }
            }
            cursor = entry.pointee.ai_next
        }
        return out
    }
}
