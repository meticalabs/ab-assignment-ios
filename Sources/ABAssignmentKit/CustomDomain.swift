import Foundation

enum CustomDomain {
    private static let schemeSeparator = "://"
    private static let https = "https"
    private static let http = "http"
    private static let minPort = 1
    private static let maxPort = 65_535
    private static let allowedHostCharacters = Set("abcdefghijklmnopqrstuvwxyz0123456789-.".utf8)

    static func customBaseURL(raw: String) throws(ABAssignment.CustomDomainError) -> String? {
        if TextRules.isNullOrWhiteSpace(raw) {
            return nil
        }
        return try normalize(raw)
    }

    static func normalize(_ raw: String) throws(ABAssignment.CustomDomainError) -> String {
        let trimmed = TextRules.trim(raw)
        if trimmed.isEmpty {
            throw ABAssignment.CustomDomainError("customDomain must not be blank")
        }
        if trimmed.utf16.contains(where: TextRules.isWhiteSpace) {
            throw ABAssignment.CustomDomainError("customDomain must not contain whitespace: '" + raw + "'")
        }
        if trimmed.utf16.contains(where: { $0 > 0x7F }) {
            throw ABAssignment.CustomDomainError("customDomain must be ASCII only: '" + raw + "'")
        }

        let withScheme = trimmed.contains(schemeSeparator) ? trimmed : https + schemeSeparator + trimmed
        guard let uriScheme = DotNetURI.scheme(of: Array(withScheme.utf8)) else {
            throw ABAssignment.CustomDomainError("customDomain is not a valid host: '" + raw + "'")
        }
        if uriScheme != https && uriScheme != http {
            throw ABAssignment.CustomDomainError(
                "customDomain scheme must be https or http, was '" + uriScheme + "': '" + raw + "'")
        }

        let (authority, rest) = authorityAndRest(withScheme)
        if authority.contains("@") {
            throw ABAssignment.CustomDomainError("customDomain must not contain credentials: '" + raw + "'")
        }
        let colon = authority.lastIndex(of: ":")
        let portText = colon.map { String(authority[authority.index(after: $0)...]) } ?? ""
        let hasExplicitPort = !portText.isEmpty && portText.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
        var host = String(colon.map { authority[..<$0] } ?? authority[...]).lowercased()
        while host.hasSuffix(".") {
            host.removeLast()
        }
        if host.isEmpty {
            throw ABAssignment.CustomDomainError("customDomain has no valid host: '" + raw + "'")
        }
        if !host.utf8.allSatisfy(allowedHostCharacters.contains) {
            throw ABAssignment.CustomDomainError("customDomain host contains invalid characters: '" + raw + "'")
        }
        if host.hasPrefix(".") {
            throw ABAssignment.CustomDomainError("customDomain host must not start with a dot: '" + raw + "'")
        }
        if host.contains("..") {
            throw ABAssignment.CustomDomainError("customDomain host must not contain an empty label: '" + raw + "'")
        }

        let beforeFragment = rest.prefix { $0 != "#" }
        if beforeFragment.contains("?") {
            throw ABAssignment.CustomDomainError("customDomain must not contain a query string: '" + raw + "'")
        }
        if rest.contains("#") {
            throw ABAssignment.CustomDomainError("customDomain must not contain a fragment: '" + raw + "'")
        }
        if !rest.isEmpty && rest != "/" {
            throw ABAssignment.CustomDomainError(
                "customDomain must not contain a path, was '" + rest + "': '" + raw + "'")
        }

        guard hasExplicitPort else {
            return uriScheme + schemeSeparator + host
        }
        guard let port = Int(portText) else {
            preconditionFailure("DotNetURI accepted a port above 65535: \(portText)")
        }
        if port < minPort || port > maxPort {
            throw ABAssignment.CustomDomainError(
                "customDomain port must be between " + String(minPort) + " and " + String(maxPort) + ", was "
                    + String(port) + ": '" + raw + "'")
        }
        return uriScheme + schemeSeparator + host + ":" + String(port)
    }

    private static func authorityAndRest(_ withScheme: String) -> (authority: String, rest: String) {
        guard let separator = withScheme.range(of: schemeSeparator) else {
            preconditionFailure("no scheme separator in \(withScheme)")
        }
        let afterScheme = withScheme[separator.upperBound...]
        guard let authorityEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) else {
            return (String(afterScheme), "")
        }
        return (String(afterScheme[..<authorityEnd]), String(afterScheme[authorityEnd...]))
    }
}

// Mirrors Mono Uri.TryCreate by text rules, since URLComponents parsing differs between iOS versions.
private enum DotNetURI {
    private static let maxHostLength = 256
    // Mono rejects a URI string of 0xFFF0 (65,520) characters or more.
    private static let maxURILength = 0xFFF0
    private static let schemesThatNeedAHost: Set<String> = [
        "http", "https", "ws", "wss", "ftp", "gopher", "telnet", "nntp", "net.tcp", "net.pipe",
    ]
    private static let schemesWithoutHostRules: Set<String> = ["mailto", "news"]

    static func scheme(of text: [UInt8]) -> String? {
        guard text.count < maxURILength, let colon = text.firstIndex(of: UInt8(ascii: ":")), colon > 0,
            isAlpha(text[0]),
            text[..<colon].allSatisfy(isSchemeCharacter)
        else {
            return nil
        }
        let scheme = String(decoding: text[..<colon], as: UTF8.self).lowercased()
        let afterColon = text[(colon + 1)...]
        if colon == 1 {
            return afterColon.first == UInt8(ascii: "/") ? "file" : nil
        }
        let needsHost = schemesThatNeedAHost.contains(scheme)
        guard afterColon.starts(with: "//".utf8) else {
            return needsHost ? nil : scheme
        }
        let authority = afterColon.dropFirst(2).prefix {
            $0 != UInt8(ascii: "/") && $0 != UInt8(ascii: "?") && $0 != UInt8(ascii: "#")
        }
        if authority.isEmpty {
            return needsHost ? nil : scheme
        }
        if schemesWithoutHostRules.contains(scheme) || isValidAuthority(Array(authority)) {
            return scheme
        }
        return nil
    }

    private static func isValidAuthority(_ authority: [UInt8]) -> Bool {
        let firstAt = authority.firstIndex(of: UInt8(ascii: "@"))
        if authority.first == UInt8(ascii: "[") {
            guard let firstAt else {
                return isBracketedHost(authority)
            }
            let host = Array(authority[(firstAt + 1)...])
            return host.isEmpty || isHostAndPort(host)
        }
        if authority.contains(UInt8(ascii: "\\")) {
            return false
        }
        return isHostAndPort(Array(firstAt.map { authority[($0 + 1)...] } ?? authority[...]))
    }

    private static func isHostAndPort(_ hostAndPort: [UInt8]) -> Bool {
        if hostAndPort.first == UInt8(ascii: "[") {
            return isBracketedHost(hostAndPort)
        }
        if hostAndPort.contains(UInt8(ascii: "@")) || hostAndPort.contains(UInt8(ascii: "\\")) {
            return false
        }
        guard let colon = hostAndPort.firstIndex(of: UInt8(ascii: ":")) else {
            return isDNSName(hostAndPort)
        }
        return isDNSName(Array(hostAndPort[..<colon])) && isPort(Array(hostAndPort[(colon + 1)...]))
    }

    private static func isBracketedHost(_ hostAndPort: [UInt8]) -> Bool {
        guard let close = hostAndPort.firstIndex(of: UInt8(ascii: "]")), isIPv6Literal(Array(hostAndPort[1..<close]))
        else {
            return false
        }
        let afterLiteral = hostAndPort[(close + 1)...]
        if afterLiteral.first == UInt8(ascii: ":") {
            return isPort(Array(afterLiteral.dropFirst()))
        }
        return afterLiteral.first != UInt8(ascii: "\\")
    }

    // A strict domain name (every label at most 63 characters) has no length limit in Mono; the UNC-name rule allows
    // longer labels, but at most 256 characters in all.
    private static func isDNSName(_ host: [UInt8]) -> Bool {
        isStrictDomainName(host) || (host.count <= maxHostLength && isUNCName(host))
    }

    private static func isStrictDomainName(_ host: [UInt8]) -> Bool {
        var labels = host.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        if labels.count > 1 && labels.last?.isEmpty == true {
            labels.removeLast()
        }
        return labels.allSatisfy { label in
            guard let first = label.first, label.count <= 63, isAlpha(first) || isDigit(first) else {
                return false
            }
            return label.allSatisfy { isAlpha($0) || isDigit($0) || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") }
        }
    }

    // UncNameHelper.IsValid: the first segment may start with '-' or '_' but must not be all digits.
    private static func isUNCName(_ host: [UInt8]) -> Bool {
        var index = 0
        var isValidShortName = false
        while index < host.count {
            let character = host[index]
            index += 1
            if character == UInt8(ascii: ".") {
                break
            }
            if isAlpha(character) || character == UInt8(ascii: "-") || character == UInt8(ascii: "_") {
                isValidShortName = true
            } else if !isDigit(character) {
                return false
            }
        }
        if !isValidShortName {
            return false
        }
        while index < host.count {
            let character = host[index]
            if character == UInt8(ascii: ".") {
                if !isValidShortName || host[index - 1] == UInt8(ascii: ".") {
                    return false
                }
                isValidShortName = false
            } else if character == UInt8(ascii: "-") || character == UInt8(ascii: "_") {
                if !isValidShortName {
                    return false
                }
            } else if isAlpha(character) || isDigit(character) {
                isValidShortName = true
            } else {
                return false
            }
            index += 1
        }
        return isValidShortName || host.last == UInt8(ascii: ".")
    }

    private static func isPort(_ text: [UInt8]) -> Bool {
        guard text.allSatisfy(isDigit) else {
            return false
        }
        let significant = text.drop { $0 == UInt8(ascii: "0") }
        guard significant.count <= 5 else {
            return false
        }
        return significant.reduce(0) { $0 * 10 + Int($1 - UInt8(ascii: "0")) } <= 65_535
    }

    private static func isIPv6Literal(_ literal: [UInt8]) -> Bool {
        let zoneParts = literal.split(separator: UInt8(ascii: "%"), maxSplits: 1, omittingEmptySubsequences: false)
        if zoneParts.count == 2 && zoneParts[1].isEmpty {
            return false
        }
        let address = String(decoding: zoneParts[0], as: UTF8.self)
        let halves = address.components(separatedBy: "::")
        guard halves.count <= 2 else {
            return false
        }
        var groupCount = 0
        for (halfIndex, half) in halves.enumerated() where !half.isEmpty {
            let pieces = half.split(separator: ":", omittingEmptySubsequences: false)
            for (pieceIndex, piece) in pieces.enumerated() {
                let isLastPiece = halfIndex == halves.count - 1 && pieceIndex == pieces.count - 1
                if isLastPiece && piece.contains(".") {
                    guard isIPv4DottedQuad(piece) else {
                        return false
                    }
                    groupCount += 2
                } else {
                    guard (1...4).contains(piece.count), piece.allSatisfy(\.isHexDigit) else {
                        return false
                    }
                    groupCount += 1
                }
            }
        }
        return halves.count == 2 ? groupCount <= 7 : groupCount == 8
    }

    private static func isIPv4DottedQuad(_ text: Substring) -> Bool {
        let octets = text.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4
            && octets.allSatisfy { octet in
                (1...3).contains(octet.count) && octet.utf8.allSatisfy(isDigit)
                    && Int(octet).map { $0 <= 255 } == true
            }
    }

    private static func isSchemeCharacter(_ byte: UInt8) -> Bool {
        isAlpha(byte) || isDigit(byte) || byte == UInt8(ascii: "+") || byte == UInt8(ascii: "-")
            || byte == UInt8(ascii: ".")
    }

    private static func isAlpha(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
            || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
    }
}
