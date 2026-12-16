import Foundation
import Testing

@testable import ABAssignmentKit

struct JSONTests {
    @Test(arguments: [
        ("{}", "{}"),
        ("[]", "[]"),
        (" \t\r\n[1]\r\n", "[1]"),
        ("{\"b\":1,\"a\":[true,false,null]}", "{\"b\":1,\"a\":[true,false,null]}"),
        ("{ \"b\" : 1 , \"a\" : { } }", "{\"b\":1,\"a\":{}}"),
        (
            "[1.5e3,-0,0.1,1E400,-0.0,123456789012345678901234567890]",
            "[1.5e3,-0,0.1,1E400,-0.0,123456789012345678901234567890]"
        ),
        ("\"\\b\\f\\n\\r\\t\\/\\\"\\\\\\u0041\"", "\"\\u0008\\u000c\\n\\r\\t/\\\"\\\\A\""),
        ("\"\u{2028}\u{7F}\u{E9}\"", "\"\u{2028}\u{7F}\u{E9}\""),
        ("\"\\u001f\\u0000\"", "\"\\u001f\\u0000\""),
        ("\"\\ud83d\\ude00\"", "\"\u{1F600}\""),
        ("\"\\uD83D\\uDE00\"", "\"\u{1F600}\""),
        ("\"\\ud800\"", "\"\u{FFFD}\""),
        ("true", "true"),
        ("null", "null"),
        ("-12", "-12"),
    ])
    func parseThenWriteRoundTrips(text: String, written: String) throws {
        #expect(JSON.write(try JSON.parse(text)) == written)
    }

    @Test(arguments: [
        ("", "unexpected end of input at position 0"),
        ("   ", "unexpected end of input at position 3"),
        ("x", "unexpected character 'x' at position 0"),
        ("{\"a\":1} x", "unexpected trailing characters at position 8"),
        ("01", "unexpected trailing characters at position 1"),
        ("{1:2}", "expected a string key at position 1"),
        ("{", "expected a string key at position 1"),
        ("{\"a\":1,}", "expected a string key at position 7"),
        ("{\"a\":1,\"a\":2}", "duplicate key \"a\" at position 12"),
        ("{\"a\":1 \"b\":2}", "expected ',' or '}' at position 7"),
        ("[1 2]", "expected ',' or ']' at position 3"),
        ("[", "unexpected end of input at position 1"),
        ("{\"a\":", "unexpected end of input at position 5"),
        ("[1,]", "unexpected character ']' at position 3"),
        ("\"abc", "unterminated string at position 4"),
        ("\"a\u{1}\"", "control character in string at position 3"),
        ("\"a\\", "unterminated escape at position 3"),
        ("\"\\u12\"", "truncated \\u escape at position 3"),
        ("\"\\u12G4\"", "invalid \\u escape at position 3"),
        ("\"\\x\"", "invalid escape '\\x' at position 3"),
        ("-", "invalid number at position 1"),
        ("-a", "invalid number at position 1"),
        ("1.", "invalid number at position 2"),
        ("1e", "invalid number at position 2"),
        ("tru", "invalid literal at position 0"),
        ("nul", "invalid literal at position 0"),
        ("{\"a\" 1}", "expected ':' at position 5"),
    ])
    func everyErrorBranchReportsUnityTextAndPosition(text: String, message: String) {
        #expect(throws: JSONError(message: message)) { try JSON.parse(text) }
    }

    @Test func nestingIsLimitedTo64() throws {
        let deepestArray = String(repeating: "[", count: 64) + String(repeating: "]", count: 64)
        #expect(JSON.write(try JSON.parse(deepestArray)) == deepestArray)
        #expect(throws: JSONError(message: "nesting too deep at position 64")) {
            try JSON.parse(String(repeating: "[", count: 65) + String(repeating: "]", count: 65))
        }
        let deepestObject = String(repeating: "{\"a\":", count: 64) + "1" + String(repeating: "}", count: 64)
        #expect(JSON.write(try JSON.parse(deepestObject)) == deepestObject)
        #expect(throws: JSONError(message: "nesting too deep at position 320")) {
            try JSON.parse(String(repeating: "{\"a\":", count: 65) + "1" + String(repeating: "}", count: 65))
        }
    }

    @Test func objectsKeepInsertionOrder() throws {
        let text = "{\"z\":1,\"a\":2,\"\u{E9}\":3,\"e\u{301}\":4,\"A\":5}"
        guard case .object(let fields) = try JSON.parse(text) else {
            Issue.record("not an object")
            return
        }
        #expect(
            fields.entries.map(\.key).map { Array($0.unicodeScalars) } == [
                ["z"], ["a"], ["\u{E9}"], ["e", "\u{301}"], ["A"],
            ])
        #expect(JSON.write(.object(fields)) == text)
    }

    @Test func keysAreComparedByUTF16UnitsNotCanonicalEquivalence() throws {
        guard case .object(let fields) = try JSON.parse("{\"\u{E9}\":1,\"e\u{301}\":2}") else {
            Issue.record("not an object")
            return
        }
        #expect(fields.count == 2)
        #expect(fields["\u{E9}"] == .number(JSONNumber(raw: "1")))
        #expect(fields["e\u{301}"] == .number(JSONNumber(raw: "2")))
    }

    // Unity and Android compare keys by UTF-16 code units, so keys that differ only in lone surrogates are not duplicates.
    @Test func keysThatDifferOnlyInLoneSurrogatesAreNotDuplicates() throws {
        guard case .object(let fields) = try JSON.parse("{\"a\\ud800\":1,\"a\\ud801\":2}") else {
            Issue.record("not an object")
            return
        }
        #expect(fields.count == 1, "both keys become a\u{FFFD}; the first value is kept")
        #expect(fields["a\u{FFFD}"] == .number(JSONNumber(raw: "1")))
        #expect(throws: JSONError(message: "duplicate key \"a\u{FFFD}\" at position 24")) {
            try JSON.parse("{\"a\\ud800\":1,\"a\\ud800\":2}")
        }
        let config =
            "{\"experiment_id\":\"studio_mygame-20261016-50\",\"metica_percentage\":50,"
            + "\"enabled\":true,\"a\\ud800\":1,\"a\\ud801\":2}"
        #expect(try AssignmentConfig.parse(config).experimentId == "studio_mygame-20261016-50")
    }

    @Test func duplicateKeyIsReportedAfterItsValue() {
        #expect(throws: JSONError(message: "duplicate key \"a\" at position 18")) {
            try JSON.parse("{\"a\":1,\"a\":[1,2,3]}")
        }
        #expect(throws: JSONError(message: "expected ',' or ']' at position 14")) {
            try JSON.parse("{\"a\":1,\"a\":[1 2]}")
        }
    }

    @Test func orderedFieldsSetReplacesInPlaceAndAppendsNewKeys() {
        var fields: OrderedFields<Int> = ["a": 1, "b": 2]
        fields.set(3, forKey: "a")
        fields.set(4, forKey: "c")
        #expect(fields.entries.map(\.key) == ["a", "b", "c"])
        #expect(fields.entries.map(\.value) == [3, 2, 4])
        #expect(fields["a"] == 3)
        #expect(fields["missing"] == nil)
        #expect(fields.containsKey("c"))
    }

    @Test func writeEscapesLikeUnity() {
        let text = "\"\\/\n\r\t\u{8}\u{C}\u{0}\u{1F}\u{7F}\u{2028}\u{2029}<>&'\u{1F600}"
        #expect(
            JSON.write(.string(text))
                == "\"\\\"\\\\/\\n\\r\\t\\u0008\\u000c\\u0000\\u001f\u{7F}\u{2028}\u{2029}<>&'\u{1F600}\"")
    }

    @Test(arguments: [
        (50.0, "50.0"),
        (12.5, "12.5"),
        (1e21, "1E+21"),
        (1e-7, "1E-07"),
        (-0.0, "0.0"),
        (0.0, "0.0"),
        (0.1, "0.1"),
        (1.0 / 3.0, "0.33333333333333331"),
        (5e-324, "4.94065645841247E-324"),
        (1.7976931348623157e308, "1.7976931348623157E+308"),
        (1e15, "1E+15"),
        (1e16, "1E+16"),
        (123_456_789_012_345_680_000.0, "1.2345678901234568E+20"),
        (0.0001, "0.0001"),
        (0.00001, "1E-05"),
        (-1.5, "-1.5"),
        (9_007_199_254_740_992.0, "9007199254740992.0"),
        (1e20, "1E+20"),
        (100.0, "100.0"),
        (0.3, "0.3"),
        (2.2250738585072014e-308, "2.2250738585072014E-308"),
        (3.0000000000000004e-05, "3.0000000000000004E-05"),
    ])
    func doublesAreWrittenLikeMonoRoundTripFormat(value: Double, written: String) {
        #expect(JSON.write(.number(JSONNumber(value))) == written)
    }

    @Test func integersAreWrittenAsIs() {
        #expect(JSON.write(.number(JSONNumber(Int64.min))) == "-9223372036854775808")
        #expect(JSON.write(.number(JSONNumber(Int64(0)))) == "0")
    }

    @Test(arguments: [
        ("0", ABAssignment.EventValue.integer(0)),
        ("-0", .integer(0)),
        ("42", .integer(42)),
        ("-42", .integer(-42)),
        ("9223372036854775807", .integer(Int64.max)),
        ("-9223372036854775808", .integer(Int64.min)),
        ("9223372036854775808", .double(9_223_372_036_854_775_808.0)),
        ("-9223372036854775809", .double(-9_223_372_036_854_775_808.0)),
        ("1.0", .double(1.0)),
        ("1e2", .double(100.0)),
        ("1e-400", .double(0.0)),
        ("-1e-400", .double(0.0)),
        ("-0.0", .double(0.0)),
        ("50.0", .double(50.0)),
        ("0.1", .double(0.1)),
        ("12345678901234567890123", .double(Double(bitPattern: 0x4484_EA15_B273_B38A))),
    ])
    func toLongOrDoubleMatchesDotNet(raw: String, expected: ABAssignment.EventValue) throws {
        let value = try JSONNumber(raw: raw).toLongOrDouble()
        #expect(value == expected)
        if case .double(let number) = value, number == 0 {
            #expect(number.sign == .plus, "a negative zero reads back as positive zero")
        }
    }

    @Test(arguments: ["1E400", "-1e400"])
    func toLongOrDoubleThrowsOnOverflowLikeDotNet(raw: String) {
        #expect(throws: JSONNumberConversionError(raw: raw)) { try JSONNumber(raw: raw).toLongOrDouble() }
    }

    @Test func wholeDoublesReadBackAsDoubles() throws {
        let written = JSON.write(.array([.number(JSONNumber(50.0)), .number(JSONNumber(Int64(50)))]))
        #expect(written == "[50.0,50]")
        guard case .array(let items) = try JSON.parse(written), case .number(let double) = items.first,
            case .number(let long) = items.last
        else {
            Issue.record("not an array of numbers")
            return
        }
        #expect(try double.toLongOrDouble() == .double(50.0))
        #expect(try long.toLongOrDouble() == .integer(50))
    }
}
