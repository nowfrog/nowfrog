import Foundation

/// Turns a host name into its addresses (getaddrinfo on the phone), as numeric strings ("93.184.216.34", "2606:2800::1").
/// An empty answer means "could not resolve": the request then fails on its own.
public protocol SavedHostResolving: Sendable {
    func addresses(of host: String) async -> [String]
}

/// Saved fetches what links point at from the phone, inside Andrea's home network. Links that arrive from Claude, and
/// every address a page or post leads to (images, stylesheets, media, redirects), must not reach that network:
/// no IP literals in any notation, no local names, no names that resolve to private, loopback, link-local, CGNAT or
/// unique-local addresses.
public enum SavedNetworkGuard {
    public struct Blocked: Error, Equatable, LocalizedError {
        public let host: String
        public var errorDescription: String? { "\(host) is on a private network or is not a public address" }
    }

    private static let localSuffixes = [".local", ".lan", ".home.arpa", ".internal", ".localhost", ".localdomain", ".intranet", ".home", ".corp"]

    /// A public http(s) URL whose host is a name (not an address) outside the local suffixes.
    public static func isAllowedWithoutResolving(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return false }
        return !isBlockedHostName(host)
    }

    /// True for IP literals in any notation, `localhost`, single-label names and the local suffixes.
    public static func isBlockedHostName(_ raw: String) -> Bool {
        var host = raw.lowercased()
        if host.hasPrefix("[") || host.contains(":") { return true }  // IPv6 literal
        while host.hasSuffix(".") { host.removeLast() }
        if host.isEmpty || host.contains("%") || host.contains("\\") { return true }
        if host.unicodeScalars.contains(where: { $0.value > 0x7e || $0.value <= 0x20 }) { return true }
        if ipv4Literal(host) != nil { return true }
        if host == "localhost" || !host.contains(".") { return true }
        return localSuffixes.contains { host.hasSuffix($0) }
    }

    /// Checks the host name, then every address it resolves to.
    public static func check(_ url: URL, resolver: SavedHostResolving?) async throws {
        guard isAllowedWithoutResolving(url), let host = url.host else { throw Blocked(host: url.host ?? url.absoluteString) }
        guard let resolver else { return }
        for address in await resolver.addresses(of: host) where isPrivateAddress(address) {
            throw Blocked(host: host)
        }
    }

    // MARK: Addresses

    /// An address that is not on the public internet (or that cannot be read: refused to be safe).
    public static func isPrivateAddress(_ address: String) -> Bool {
        var a = address.trimmingCharacters(in: .whitespaces).lowercased()
        if let zone = a.firstIndex(of: "%") { a = String(a[..<zone]) }
        a = a.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if a.contains(":") {
            guard let b = ipv6Bytes(a) else { return true }
            return isPrivateV6(b)
        }
        guard let b = strictIPv4(a) else { return true }
        return isPrivateV4(b)
    }

    static func isPrivateV4(_ b: [UInt8]) -> Bool {
        switch (b[0], b[1], b[2]) {
        case (0, _, _), (10, _, _), (127, _, _): return true
        case (100, 64...127, _): return true          // CGNAT
        case (169, 254, _): return true               // link-local
        case (172, 16...31, _): return true
        case (192, 168, _): return true
        case (192, 0, 0), (192, 0, 2): return true
        case (198, 18...19, _): return true           // benchmarking
        case (198, 51, 100), (203, 0, 113): return true
        default: return b[0] >= 224                   // multicast, reserved, broadcast
        }
    }

    static func isPrivateV6(_ b: [UInt8]) -> Bool {
        let firstTenZero = b[0..<10].allSatisfy { $0 == 0 }
        if firstTenZero && b[10] == 0xff && b[11] == 0xff { return isPrivateV4(Array(b[12..<16])) }  // ::ffff:a.b.c.d
        if b[0..<12].allSatisfy({ $0 == 0 }) { return true }  // ::, ::1, ::a.b.c.d
        if b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xff && b[3] == 0x9b { return isPrivateV4(Array(b[12..<16])) }  // NAT64
        if b[0] == 0x20 && b[1] == 0x02 { return isPrivateV4(Array(b[2..<6])) }  // 6to4
        if b[0] & 0xfe == 0xfc { return true }                  // unique local fc00::/7
        if b[0] == 0xfe && b[1] & 0xc0 == 0x80 { return true }  // link-local fe80::/10
        if b[0] == 0xfe && b[1] & 0xc0 == 0xc0 { return true }  // site-local fec0::/10
        if b[0] == 0xff { return true }                         // multicast
        if b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8 { return true }  // documentation
        return false
    }

    /// The four bytes of a host in any notation `inet_aton` (and so a browser) accepts: 127.0.0.1, 127.1, 2130706433,
    /// 0x7f000001, 0177.0.0.1, 0x7f.1 …
    static func ipv4Literal(_ host: String) -> [UInt8]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var numbers: [UInt64] = []
        for p in parts {
            guard let n = number(String(p)) else { return nil }
            numbers.append(n)
        }
        let last = numbers.removeLast()
        guard numbers.allSatisfy({ $0 <= 255 }) else { return nil }
        let remaining = 4 - numbers.count
        guard last < (UInt64(1) << (8 * UInt64(remaining))) else { return nil }
        var bytes = numbers.map { UInt8($0) }
        for i in (0..<remaining).reversed() { bytes.append(UInt8((last >> (8 * UInt64(i))) & 0xff)) }
        return bytes
    }

    private static func number(_ s: String) -> UInt64? {
        guard !s.isEmpty, s.count <= 40 else { return nil }
        let lower = s.lowercased()
        if lower.hasPrefix("0x") {
            let digits = lower.dropFirst(2)
            if digits.isEmpty { return 0 }
            return UInt64(digits, radix: 16)
        }
        if lower.count > 1 && lower.hasPrefix("0") { return UInt64(lower.dropFirst(), radix: 8) }
        return UInt64(lower, radix: 10)
    }

    private static func strictIPv4(_ s: String) -> [UInt8]? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var out: [UInt8] = []
        for p in parts {
            guard let n = UInt8(p) else { return nil }
            out.append(n)
        }
        return out
    }

    /// 16 bytes of an IPv6 address ("::" and a trailing dotted IPv4 allowed).
    static func ipv6Bytes(_ s: String) -> [UInt8]? {
        var text = s
        var tail: [UInt8] = []
        if let lastColon = text.lastIndex(of: ":"), text[text.index(after: lastColon)...].contains(".") {
            guard let v4 = strictIPv4(String(text[text.index(after: lastColon)...])) else { return nil }
            tail = v4
            let prefix = String(text[...lastColon])
            text = prefix.hasSuffix("::") ? prefix : String(prefix.dropLast())
        }
        let halves = text.components(separatedBy: "::")
        guard halves.count <= 2 else { return nil }
        func groups(_ h: String) -> [UInt16]? {
            if h.isEmpty { return [] }
            var out: [UInt16] = []
            for g in h.split(separator: ":", omittingEmptySubsequences: false) {
                guard (1...4).contains(g.count), let v = UInt16(g, radix: 16) else { return nil }
                out.append(v)
            }
            return out
        }
        guard let head = groups(halves[0]) else { return nil }
        let back = halves.count == 2 ? groups(halves[1]) : []
        guard let back else { return nil }
        let needed = 8 - tail.count / 2
        var all: [UInt16]
        if halves.count == 2 {
            guard head.count + back.count < needed else { return nil }
            all = head + Array(repeating: 0, count: needed - head.count - back.count) + back
        } else {
            guard head.count == needed else { return nil }
            all = head
        }
        var bytes: [UInt8] = []
        for g in all { bytes += [UInt8(g >> 8), UInt8(g & 0xff)] }
        return bytes + tail
    }
}
