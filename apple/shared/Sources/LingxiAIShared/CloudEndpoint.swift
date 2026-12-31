import Darwin
import Foundation

/// Use the same serialized URL for disclosure, consent and the actual request.
public struct CloudEndpoint: Equatable, Sendable {
    public enum ValidationError: Error { case invalidAddress, credentialInQuery }
    public static let defaultOrigin = "https://api.deepseek.com"
    public let origin: String
    public let completionsURL: URL
    public let modelsURL: URL?
    public var consentTarget: String { completionsURL.absoluteString }

    private static let credentialNames: Set<String> = [
        "key", "api_key", "apikey", "api-key", "token", "access_token", "secret", "password", "signature", "sig"
    ]

    public init(_ raw: String) throws {
        let text = raw.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        guard text.utf8.count <= 2048, text.utf8.allSatisfy({ (33...126).contains($0) }),
              !text.contains("\\"), let parts = URLComponents(string: text), parts.string == text,
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let rawHost = parts.percentEncodedHost?.lowercased(), !rawHost.contains("%"),
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              let host = Self.canonicalHost(rawHost),
              scheme == "https" || ["127.0.0.1", "[::1]"].contains(host) else {
            throw ValidationError.invalidAddress
        }
        let authority = text.dropFirst(scheme.count + 3).prefix { $0 != "/" && $0 != "?" }
        let suffix = authority.dropFirst(rawHost.count)
        guard authority.prefix(rawHost.count).lowercased() == rawHost,
              suffix.isEmpty || (suffix.first == ":" && suffix.dropFirst().allSatisfy(\.isNumber)
                  && (1...65535).contains(parts.port ?? 0)) else { throw ValidationError.invalidAddress }
        var origin = "\(scheme)://\(host)"
        if let port = parts.port, port != (scheme == "https" ? 443 : 80) { origin += ":\(port)" }
        self.origin = origin
        let query = parts.percentEncodedQuery ?? ""
        guard Self.validComponent(query, query: true), Self.validComponent(parts.percentEncodedPath, query: false)
        else { throw ValidationError.invalidAddress }
        for item in query.split(whereSeparator: { $0 == "&" || $0 == ";" }) {
            let name = String(item.prefix { $0 != "=" })
            guard let decoded = name.removingPercentEncoding else { throw ValidationError.invalidAddress }
            if decoded.utf8.allSatisfy({ $0 < 128 }), Self.credentialNames.contains(decoded.lowercased()) { throw ValidationError.credentialInQuery }
        }
        let tail = parts.percentEncodedQuery == nil ? "" : "?" + query
        var path = parts.percentEncodedPath
        while path.last == "/" { path.removeLast() }
        for segment in path.dropFirst().split(separator: "/", omittingEmptySubsequences: false) where !path.isEmpty {
            let normalized = segment.lowercased().replacingOccurrences(of: "%2e", with: ".")
            guard !normalized.isEmpty, normalized != ".", normalized != ".." else { throw ValidationError.invalidAddress }
        }
        if path.isEmpty { path = "/v1" }
        if !path.hasSuffix("/chat/completions") { path += "/chat/completions" }
        let target = origin + path + tail
        guard target.utf8.count <= 2048, let url = URL(string: target), url.absoluteString == target else {
            throw ValidationError.invalidAddress
        }
        completionsURL = url
        modelsURL = URL(string: origin + path.dropLast("/chat/completions".count) + "/models" + tail)
    }

    public func matches(origin: String, target: String?) -> Bool {
        guard origin == self.origin else { return false }
        if let target { return target == consentTarget }
        return consentTarget == origin + "/v1/chat/completions" || consentTarget == origin + "/chat/completions"
    }

    private static func validComponent(_ text: String, query: Bool) -> Bool {
        var chars = text.makeIterator()
        while let char = chars.next() {
            if char == "%" {
                guard chars.next()?.isHexDigit == true, chars.next()?.isHexDigit == true else { return false }
            } else if !char.isLetter && !char.isNumber && !"-._~!$&'()*+,;=:@/".contains(char) && !(query && char == "?") {
                return false
            }
        }
        return true
    }

    private static func canonicalHost(_ host: String) -> String? {
        if host.hasPrefix("["), host.hasSuffix("]") {
            var address = in6_addr()
            guard inet_pton(AF_INET6, String(host.dropFirst().dropLast()), &address) == 1 else { return nil }
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &address, &buffer, socklen_t(buffer.count)) != nil else { return nil }
            let canonical = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            if withUnsafeBytes(of: address, { $0.prefix(10).allSatisfy { $0 == 0 } }) && canonical != "::1" { return nil }
            return "[\(canonical)]"
        }
        // URLSession cannot pin localhost DNS resolution to loopback.
        guard !host.isEmpty, host.count <= 253, host != "localhost" else { return nil }
        var address = in_addr()
        if inet_pton(AF_INET, host, &address) == 1,
           host.split(separator: ".").allSatisfy({ $0.count == 1 || $0.first != "0" }) { return host }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ label in
            (1...63).contains(label.count) && label.first != "-" && label.last != "-"
                && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }), !labels.allSatisfy({ label in
            label.allSatisfy(\.isNumber) || (label.hasPrefix("0x") && label.dropFirst(2).allSatisfy(\.isHexDigit))
        }) else { return nil }
        return host
    }
}

public enum CloudKeyUpdate: Sendable, Equatable {
    case keep, set(String), clear

    public func resolve(previous: String?, targetChanged: Bool) -> String? {
        switch self {
        case .keep: targetChanged ? nil : previous
        case .set(let value): value
        case .clear: nil
        }
    }
}
