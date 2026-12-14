import Foundation
import Testing

@testable import ABAssignmentKit

struct TextRulesTests {
    private static let dotNetWhiteSpace: [UInt16] = [
        0x0009, 0x000A, 0x000B, 0x000C, 0x000D, 0x0020, 0x0085, 0x00A0, 0x1680,
        0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200A,
        0x2028, 0x2029, 0x202F, 0x205F, 0x3000,
    ]

    private static let notWhiteSpace: [UInt16] = [0x200B, 0x180E, 0xFEFF, 0x2060, 0x0000, 0x001F, 0x0041, 0x00AD]

    private static func text(_ unit: UInt16) throws -> String {
        String(try #require(Unicode.Scalar(unit)))
    }

    @Test(arguments: dotNetWhiteSpace)
    func dotNetWhiteSpaceIsTrimmedAndBlank(unit: UInt16) throws {
        let space = try Self.text(unit)
        #expect(TextRules.isWhiteSpace(unit))
        #expect(TextRules.trim(space + "a" + space + "b" + space) == "a" + space + "b")
        #expect(TextRules.isNullOrWhiteSpace(space))
        #expect(TextRules.isNullOrWhiteSpace(space + space))
    }

    @Test(arguments: notWhiteSpace)
    func otherCodePointsAreNotWhiteSpace(unit: UInt16) throws {
        let character = try Self.text(unit)
        #expect(!TextRules.isWhiteSpace(unit))
        #expect(TextRules.trim(character) == character)
        #expect(!TextRules.isNullOrWhiteSpace(character))
    }

    @Test func wholeSetMatchesDotNetCharIsWhiteSpace() {
        let set = (0...0xFFFF).compactMap { UInt16(exactly: $0) }.filter(TextRules.isWhiteSpace)
        #expect(set == Self.dotNetWhiteSpace)
    }

    @Test func nullEmptyAndBlankChecks() {
        #expect(TextRules.isNullOrEmpty(nil))
        #expect(TextRules.isNullOrEmpty(""))
        #expect(!TextRules.isNullOrEmpty(" "))
        #expect(TextRules.isNullOrWhiteSpace(nil))
        #expect(TextRules.isNullOrWhiteSpace(""))
        #expect(TextRules.isNullOrWhiteSpace(" \t\r\n\u{A0}\u{3000}"))
        #expect(!TextRules.isNullOrWhiteSpace(" a "))
        #expect(TextRules.trim("  \n ") == "")
    }

    @Test func lengthsCountUTF16Units() {
        #expect(TextRules.utf16Length("") == 0)
        #expect(TextRules.utf16Length("abc") == 3)
        #expect(TextRules.utf16Length("\u{E9}") == 1)
        #expect(TextRules.utf16Length("e\u{301}") == 2)
        #expect(TextRules.utf16Length("\u{1F600}") == 2)
        #expect(TextRules.utf16Length("\u{1F469}\u{200D}\u{1F469}\u{200D}\u{1F467}") == 8)
    }

    @Test(arguments: [
        ("a\u{1F600}b", 0, ""),
        ("a\u{1F600}b", 1, "a"),
        ("a\u{1F600}b", 2, "a\u{FFFD}"),
        ("a\u{1F600}b", 3, "a\u{1F600}"),
        ("a\u{1F600}b", 4, "a\u{1F600}b"),
        ("a\u{1F600}b", 10, "a\u{1F600}b"),
        ("e\u{301}x", 1, "e"),
        ("\u{1F469}\u{200D}\u{1F469}", 3, "\u{1F469}\u{200D}"),
        ("\u{1F469}\u{200D}\u{1F469}", 4, "\u{1F469}\u{200D}\u{FFFD}"),
    ])
    func prefixCutsUTF16UnitsAndALoneSurrogateBecomesReplacement(text: String, length: Int, expected: String) {
        let prefix = TextRules.utf16Prefix(text, length: length)
        #expect(TextRules.ordinalEquals(prefix, expected))
        #expect(TextRules.utf16Length(prefix) == min(length, TextRules.utf16Length(text)))
    }

    @Test func ordinalComparisonUsesUTF16UnitsNotCanonicalEquivalence() {
        #expect("\u{E9}" == "e\u{301}")
        #expect(!TextRules.ordinalEquals("\u{E9}", "e\u{301}"))
        #expect(TextRules.ordinalEquals("abc", "abc"))
        #expect(TextRules.ordinalLess("Z", "a"))
        #expect(TextRules.ordinalLess("a", "aa"))
        #expect(!TextRules.ordinalLess("a", "a"))
        #expect(TextRules.ordinalLess("\u{1F600}", "\u{FF5A}"))
        #expect(TextRules.ordinalLess("\u{FF5A}", "\u{FFFF}"))
        #expect(TextRules.ordinalLess("\u{1D538}", "\u{1F600}"))
    }

    @Test(arguments: [
        ("", ""),
        ("AZaz09-_.~", "AZaz09-_.~"),
        ("a b+c*d", "a%20b%2Bc%2Ad"),
        ("!#$&'()*+,/:;=?@[]", "%21%23%24%26%27%28%29%2A%2B%2C%2F%3A%3B%3D%3F%40%5B%5D"),
        ("%", "%25"),
        ("\u{E9}", "%C3%A9"),
        ("\u{1F600}", "%F0%9F%98%80"),
        ("\u{0}\u{7F}", "%00%7F"),
        (" a ", "%20a%20"),
    ])
    func escapeDataStringKeepsOnlyUnreserved(text: String, expected: String) {
        #expect(TextRules.escapeDataString(text) == expected)
    }

    @Test(arguments: [
        ("", ""),
        ("AZaz09-_.*", "AZaz09-_.*"),
        ("~", "%7E"),
        ("a b", "a%20b"),
        ("  trimmed\u{3000}", "trimmed"),
        ("\u{200B}x", "%E2%80%8Bx"),
        ("\u{E9}", "%C3%A9"),
        ("a+b/c?d=e&f", "a%2Bb%2Fc%3Fd%3De%26f"),
    ])
    func encodeQueryValueTrimsAndKeepsOnlyQuerySafe(text: String, expected: String) {
        #expect(TextRules.encodeQueryValue(text) == expected)
    }

    @Test func customIdsAreSortedByOrdinalAndEscaped() {
        let ids: OrderedFields<String> = ["player": "p 1", "Device": "d,1", "\u{E9}": "x", "a=b": ""]
        #expect(TextRules.encodeCustomIds(ids) == "Device=d%2C1,a%3Db=,player=p%201,%C3%A9=x")
        #expect(TextRules.encodeCustomIds([:]) == "")
    }

    @Test func cappedCustomIdsKeepOnlyWholePairs() {
        let ids: OrderedFields<String> = ["a": "1234", "b": "12345678", "c": "12"]
        let all = TextRules.encodeCustomIds(ids, maxLength: 100)
        #expect(all.encoded == TextRules.encodeCustomIds(ids))
        #expect(all.leftOutSources.isEmpty)
        let exact = TextRules.encodeCustomIds(ids, maxLength: 17)
        #expect(exact.encoded == "a=1234,b=12345678", "exactly the limit")
        #expect(exact.leftOutSources == ["c"])
        let skipped = TextRules.encodeCustomIds(ids, maxLength: 16)
        #expect(skipped.encoded == "a=1234,c=12", "b does not fit, c still does")
        #expect(skipped.leftOutSources == ["b"])
        let escaped = TextRules.encodeCustomIds(["a": "x,y"], maxLength: 6)
        #expect(escaped.encoded == "", "escaping counts towards the limit")
        #expect(escaped.leftOutSources == ["a"])
        #expect(TextRules.encodeCustomIds([:], maxLength: 10).encoded == "")
    }

    @Test func guidFormatsAreLowercase() throws {
        let uuid = try #require(UUID(uuidString: "6C0F2B0E-9D6A-4F7F-8A0C-1D2E3F405162"))
        #expect(TextRules.guidN(uuid) == "6c0f2b0e9d6a4f7f8a0c1d2e3f405162")
        #expect(TextRules.guidD(uuid) == "6c0f2b0e-9d6a-4f7f-8a0c-1d2e3f405162")
    }

    @Test func asciiCodeUnits() {
        #expect(UInt16(ascii: "A") == 0x41)
        #expect(UInt16(ascii: "~") == 0x7E)
    }
}
