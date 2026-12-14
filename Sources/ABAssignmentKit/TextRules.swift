import Foundation

extension UInt16 {
    init(ascii scalar: Unicode.Scalar) {
        precondition(scalar.isASCII, "not an ASCII scalar: \(scalar)")
        self = UInt16(scalar.value)
    }
}

enum TextRules {
    static let dotNetWhiteSpace: Set<UInt16> = [
        0x0009, 0x000A, 0x000B, 0x000C, 0x000D, 0x0020, 0x0085, 0x00A0, 0x1680,
        0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200A,
        0x2028, 0x2029, 0x202F, 0x205F, 0x3000,
    ]

    static func isWhiteSpace(_ unit: UInt16) -> Bool {
        dotNetWhiteSpace.contains(unit)
    }

    static func utf16Length(_ text: String) -> Int {
        text.utf16.count
    }

    static func utf16Prefix(_ text: String, length: Int) -> String {
        String(decoding: text.utf16.prefix(length), as: UTF16.self)
    }

    static func isNullOrEmpty(_ text: String?) -> Bool {
        text?.isEmpty ?? true
    }

    static func isNullOrWhiteSpace(_ text: String?) -> Bool {
        guard let text else {
            return true
        }
        return text.utf16.allSatisfy(isWhiteSpace)
    }

    static func trim(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard let first = scalars.firstIndex(where: { !isWhiteSpace(scalar: $0) }),
            let last = scalars.lastIndex(where: { !isWhiteSpace(scalar: $0) })
        else {
            return ""
        }
        return String(scalars[first...last])
    }

    static func ordinalEquals(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf16.elementsEqual(rhs.utf16)
    }

    static func ordinalLess(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf16.lexicographicallyPrecedes(rhs.utf16)
    }

    static func escapeDataString(_ text: String) -> String {
        percentEncode(Array(text.utf8), keeping: isUnreserved)
    }

    static func encodeQueryValue(_ text: String) -> String {
        percentEncode(Array(trim(text).utf8), keeping: isQuerySafe)
    }

    static func encodeCustomIds(_ ids: OrderedFields<String>) -> String {
        encodedCustomIdPairs(ids).map(\.pair).joined(separator: ",")
    }

    /// Like `encodeCustomIds`, but keeps only whole pairs that fit in `maxLength` UTF-16 units; a pair that does not
    /// fit is left out, so a cut never leaves part of an id. Also returns the sources of the pairs left out.
    static func encodeCustomIds(
        _ ids: OrderedFields<String>, maxLength: Int
    ) -> (encoded: String, leftOutSources: [String]) {
        var encoded = ""
        var leftOutSources: [String] = []
        for (source, pair) in encodedCustomIdPairs(ids) {
            var joined = pair
            if !encoded.isEmpty {
                joined = encoded + "," + pair
            }
            if utf16Length(joined) <= maxLength {
                encoded = joined
            } else {
                leftOutSources.append(source)
            }
        }
        return (encoded, leftOutSources)
    }

    static func guidN(_ uuid: UUID) -> String {
        uuid.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    }

    static func guidD(_ uuid: UUID) -> String {
        uuid.uuidString.lowercased()
    }

    private static func encodedCustomIdPairs(_ ids: OrderedFields<String>) -> [(source: String, pair: String)] {
        ids.entries.sorted { ordinalLess($0.key, $1.key) }
            .map { (source: $0.key, pair: escapeDataString($0.key) + "=" + escapeDataString($0.value)) }
    }

    private static func isWhiteSpace(scalar: Unicode.Scalar) -> Bool {
        scalar.value <= 0xFFFF && isWhiteSpace(UInt16(scalar.value))
    }

    private static func isAlphanumericASCII(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
            || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
            || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
    }

    private static func isUnreserved(_ byte: UInt8) -> Bool {
        isAlphanumericASCII(byte) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_")
            || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "~")
    }

    private static func isQuerySafe(_ byte: UInt8) -> Bool {
        isAlphanumericASCII(byte) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_")
            || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "*")
    }

    private static func percentEncode(_ bytes: [UInt8], keeping isKept: (UInt8) -> Bool) -> String {
        let hexDigits = Array("0123456789ABCDEF".unicodeScalars)
        var result = String.UnicodeScalarView()
        for byte in bytes {
            if isKept(byte) {
                result.append(Unicode.Scalar(byte))
            } else {
                result.append("%")
                result.append(hexDigits[Int(byte >> 4)])
                result.append(hexDigits[Int(byte & 0x0F)])
            }
        }
        return String(result)
    }
}
