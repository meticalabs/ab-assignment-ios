import Testing

@testable import ABAssignmentKit

struct EventValidationTests {
    private static func payload(keys: Int) -> EventPayload {
        var payload = EventPayload()
        for index in 0..<keys {
            payload.add(.integer(Int64(index)), forKey: "k\(index)")
        }
        return payload
    }

    @Test(arguments: ["upliftAssignment", "upliftAdsInit", "a", "abc", "aB", "aBC", "upliftAAssignment"])
    func camelCaseLetterNamesAreValid(name: String) {
        #expect(EventValidation.validationError(eventName: name, payload: [:], reservedKeys: 0) == nil)
    }

    @Test(arguments: [
        "", "ABC", "Uplift", "upliftAssignment2", "uplift_assignment", "uplift-assignment", "uplift assignment",
        "upliftAssignment\n", " upliftAssignment", "\u{E9}", "uplift\u{C9}vent", "\u{FF55}plift", "aB1",
    ])
    func otherNamesAreRejected(name: String) {
        #expect(
            EventValidation.validationError(eventName: name, payload: [:], reservedKeys: 0)
                == "event name \"" + name + "\" is not camelCase letters only")
    }

    @Test func keyLimitCountsReservedKeys() {
        #expect(
            EventValidation.validationError(eventName: "e", payload: Self.payload(keys: 100), reservedKeys: 0) == nil)
        #expect(
            EventValidation.validationError(eventName: "e", payload: Self.payload(keys: 99), reservedKeys: 1) == nil)
        #expect(
            EventValidation.validationError(eventName: "e", payload: Self.payload(keys: 100), reservedKeys: 1)
                == "payload has more than 100 keys")
        #expect(
            EventValidation.validationError(eventName: "e", payload: Self.payload(keys: 101), reservedKeys: 0)
                == "payload has more than 100 keys")
    }

    @Test func emptyKeyIsRejected() {
        #expect(
            EventValidation.validationError(
                eventName: "e", payload: ["a": .bool(true), "": .string("x")], reservedKeys: 0)
                == "payload has an empty key")
    }

    @Test(arguments: [Double.nan, Double.infinity, -Double.infinity])
    func nonFiniteDoublesAreRejected(value: Double) {
        #expect(
            EventValidation.validationError(
                eventName: "e", payload: ["ok": .double(1.5), "x": .double(value)], reservedKeys: 0)
                == "payload value x has unsupported type Double")
    }

    @Test func supportedValuesPass() {
        let payload: EventPayload = [
            "s": .string(""), "b": .bool(false), "i": .integer(Int64.min), "d": .double(-0.0),
            "big": .double(Double.greatestFiniteMagnitude),
        ]
        #expect(EventValidation.validationError(eventName: "e", payload: payload, reservedKeys: 0) == nil)
    }

    @Test func checksRunInUnityOrder() {
        var payload = Self.payload(keys: 101)
        payload.add(.double(.nan), forKey: "")
        #expect(
            EventValidation.validationError(eventName: "E", payload: payload, reservedKeys: 0)
                == "event name \"E\" is not camelCase letters only")
        #expect(
            EventValidation.validationError(eventName: "e", payload: payload, reservedKeys: 0)
                == "payload has more than 100 keys")
        #expect(
            EventValidation.validationError(eventName: "e", payload: ["": .double(.nan)], reservedKeys: 0)
                == "payload has an empty key")
        #expect(
            EventValidation.validationError(
                eventName: "e", payload: ["x": .double(.nan), "": .bool(true)], reservedKeys: 0)
                == "payload value x has unsupported type Double")
    }

    @Test(arguments: [0, 1, 199, 200])
    func shortStringsAreNotCapped(length: Int) {
        let text = String(repeating: "a", count: length)
        #expect(EventValidation.cap(text) == text)
    }

    @Test(arguments: [201, 500])
    func longStringsAreCutTo200UnitsWithSuffix(length: Int) {
        let capped = EventValidation.cap(String(repeating: "a", count: length))
        #expect(capped == String(repeating: "a", count: 186) + "...[truncated]")
        #expect(TextRules.utf16Length(capped) == 200)
    }

    @Test func capCountsUTF16UnitsAndReplacesASplitSurrogate() {
        let splitPair = String(repeating: "a", count: 185) + "\u{1F600}" + String(repeating: "b", count: 20)
        #expect(
            TextRules.ordinalEquals(
                EventValidation.cap(splitPair), String(repeating: "a", count: 185) + "\u{FFFD}...[truncated]"))
        let wholePair = String(repeating: "a", count: 184) + "\u{1F600}" + String(repeating: "b", count: 20)
        #expect(EventValidation.cap(wholePair) == String(repeating: "a", count: 184) + "\u{1F600}...[truncated]")
        let exactly200 = String(repeating: "\u{1F600}", count: 100)
        #expect(EventValidation.cap(exactly200) == exactly200)
    }

    @Test func capStringsCutsOnlyLongStringsInPlace() {
        let long = String(repeating: "x", count: 201)
        var values: EventPayload = [
            "a": .string(long), "b": .integer(1), "c": .string("short"), "d": .string(long), "e": .double(2.5),
        ]
        #expect(EventValidation.capStrings(&values))
        let capped = EventValidation.cap(long)
        let expected: EventPayload = [
            "a": .string(capped), "b": .integer(1), "c": .string("short"), "d": .string(capped), "e": .double(2.5),
        ]
        #expect(values == expected)
        #expect(!EventValidation.capStrings(&values))
        #expect(values == expected)
    }
}
