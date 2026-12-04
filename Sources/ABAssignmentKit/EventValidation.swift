import Foundation

typealias EventPayload = OrderedFields<ABAssignment.EventValue>

enum EventValidation {
    static let maxPayloadKeys = 100
    static let maxStringLength = 200
    static let truncationSuffix = "...[truncated]"

    static func validationError(eventName: String, payload: EventPayload, reservedKeys: Int) -> String? {
        guard isCamelCaseLetters(eventName) else {
            return "event name \"" + eventName + "\" is not camelCase letters only"
        }
        if payload.count + reservedKeys > maxPayloadKeys {
            return "payload has more than " + String(maxPayloadKeys) + " keys"
        }
        for (key, value) in payload.entries {
            if key.isEmpty {
                return "payload has an empty key"
            }
            if case .double(let number) = value, !number.isFinite {
                return "payload value " + key + " has unsupported type Double"
            }
        }
        return nil
    }

    static func cap(_ value: String) -> String {
        if TextRules.utf16Length(value) <= maxStringLength {
            return value
        }
        let keptLength = maxStringLength - TextRules.utf16Length(truncationSuffix)
        return TextRules.utf16Prefix(value, length: keptLength) + truncationSuffix
    }

    @discardableResult
    static func capStrings(_ values: inout EventPayload) -> Bool {
        var anyCut = false
        for (key, value) in values.entries {
            if case .string(let text) = value, TextRules.utf16Length(text) > maxStringLength {
                values.set(.string(cap(text)), forKey: key)
                anyCut = true
            }
        }
        return anyCut
    }

    private static func isCamelCaseLetters(_ name: String) -> Bool {
        let units = Array(name.utf16)
        guard let first = units.first, isLower(first) else {
            return false
        }
        return units.allSatisfy { isLower($0) || isUpper($0) }
    }

    private static func isLower(_ unit: UInt16) -> Bool {
        unit >= UInt16(ascii: "a") && unit <= UInt16(ascii: "z")
    }

    private static func isUpper(_ unit: UInt16) -> Bool {
        unit >= UInt16(ascii: "A") && unit <= UInt16(ascii: "Z")
    }
}
