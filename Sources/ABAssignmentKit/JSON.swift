import Foundation

struct OrderedFields<Value> {
    private(set) var entries: [(key: String, value: Value)] = []

    init() {}

    var count: Int { entries.count }

    subscript(key: String) -> Value? {
        entries.first { TextRules.ordinalEquals($0.key, key) }?.value
    }

    func containsKey(_ key: String) -> Bool {
        entries.contains { TextRules.ordinalEquals($0.key, key) }
    }

    mutating func set(_ value: Value, forKey key: String) {
        if let index = entries.firstIndex(where: { TextRules.ordinalEquals($0.key, key) }) {
            entries[index].value = value
        } else {
            entries.append((key: key, value: value))
        }
    }

    mutating func add(_ value: Value, forKey key: String) {
        precondition(!containsKey(key), "An item with the same key has already been added: \(key)")
        entries.append((key: key, value: value))
    }
}

extension OrderedFields: ExpressibleByDictionaryLiteral {
    init(dictionaryLiteral elements: (String, Value)...) {
        for (key, value) in elements {
            add(value, forKey: key)
        }
    }
}

extension OrderedFields: Sendable where Value: Sendable {}

extension OrderedFields: Equatable where Value: Equatable {
    static func == (lhs: OrderedFields, rhs: OrderedFields) -> Bool {
        lhs.entries.elementsEqual(rhs.entries) { TextRules.ordinalEquals($0.key, $1.key) && $0.value == $1.value }
    }
}

typealias JSONObject = OrderedFields<JSONValue>

enum JSONValue: Sendable, Equatable {
    case null
    case bool(Bool)
    case number(JSONNumber)
    case string(String)
    case array([JSONValue])
    case object(JSONObject)
}

struct JSONError: Error, Equatable {
    let message: String
}

struct JSONNumberConversionError: Error, Equatable {
    let raw: String
}

struct JSONNumber: Sendable, Equatable {
    let raw: String

    init(raw: String) {
        self.raw = raw
    }

    init(_ value: Int64) {
        raw = String(value)
    }

    init(_ value: Double) {
        let text = DotNetDouble.roundTripText(value)
        // Json.Write keeps a decimal point on whole numbers so a double reads back as a double, not a long.
        raw = text.contains(where: { $0 == "." || $0 == "E" || $0 == "e" }) ? text : text + ".0"
    }

    func toLongOrDouble() throws(JSONNumberConversionError) -> ABAssignment.EventValue {
        let isInteger = !raw.contains { $0 == "." || $0 == "e" || $0 == "E" }
        if isInteger, let value = Int64(raw) {
            return .integer(value)
        }
        guard let value = DotNetDouble.parse(jsonNumber: raw) else {
            throw JSONNumberConversionError(raw: raw)
        }
        return .double(value)
    }
}

enum DotNetDouble {
    private struct NumberBuffer {
        var isNegative = false
        var digits: [UInt8] = []
        var scale = 0
    }

    private static let maxBufferedDigits = 50

    private static let powersOfTen: [UInt64] = [
        0xa000_0000_0000_0000, 0xc800_0000_0000_0000, 0xfa00_0000_0000_0000, 0x9c40_0000_0000_0000,
        0xc350_0000_0000_0000, 0xf424_0000_0000_0000, 0x9896_8000_0000_0000, 0xbebc_2000_0000_0000,
        0xee6b_2800_0000_0000, 0x9502_f900_0000_0000, 0xba43_b740_0000_0000, 0xe8d4_a510_0000_0000,
        0x9184_e72a_0000_0000, 0xb5e6_20f4_8000_0000, 0xe35f_a931_a000_0000,
        0xcccc_cccc_cccc_cccd, 0xa3d7_0a3d_70a3_d70b, 0x8312_6e97_8d4f_df3c, 0xd1b7_1758_e219_652e,
        0xa7c5_ac47_1b47_8425, 0x8637_bd05_af6c_69b7, 0xd6bf_94d5_e57a_42be, 0xabcc_7711_8461_ceff,
        0x8970_5f41_36b4_a599, 0xdbe6_fece_bded_d5c2, 0xafeb_ff0b_cb24_ab02, 0x8cbc_cc09_6f50_88cf,
        0xe12e_1342_4bb4_0e18, 0xb424_dc35_095c_d813, 0x901d_7cf7_3ab0_acdc,
    ]
    private static let powersOfTenExponents: [Int] = [4, 7, 10, 14, 17, 20, 24, 27, 30, 34, 37, 40, 44, 47, 50]
    private static let powersOfTenBy16: [UInt64] = [
        0x8e1b_c9bf_0400_0000, 0x9dc5_ada8_2b70_b59e, 0xaf29_8d05_0e43_95d6, 0xc278_1f49_ffcf_a6d4,
        0xd7e7_7a8f_87da_f7fa, 0xefb3_ab16_c59b_14a0, 0x850f_adc0_9923_329c, 0x93ba_47c9_80e9_8cde,
        0xa402_b9c5_a8d3_a6e6, 0xb616_a12b_7fe6_17a8, 0xca28_a291_859b_bf90, 0xe070_f78d_3927_5566,
        0xf92e_0c35_3782_6140, 0x8a52_96ff_e33c_c92c, 0x9991_a6f3_d6bf_1762, 0xaa7e_ebfb_9df9_de8a,
        0xbd49_d14a_a79d_bc7e, 0xd226_fc19_5c6a_2f88, 0xe950_df20_247c_83f8, 0x8184_2f29_f2cc_e373,
        0x8fca_c257_558e_e4e2,
        0xe695_94be_c44d_e160, 0xcfb1_1ead_4539_94c3, 0xbb12_7c53_b17e_c165, 0xa87f_ea27_a539_e9b3,
        0x97c5_60ba_6b09_19b5, 0x88b4_02f7_fd75_53ab, 0xf643_35bc_f065_d3a0, 0xddd0_467c_64bc_e4c4,
        0xc7ca_ba6e_7c53_82ed, 0xb3f4_e093_db73_a0b7, 0xa217_27db_38cb_0053, 0x91ff_8377_5423_cc29,
        0x8380_dea9_3da4_bc82, 0xece5_3cec_4a31_4f00, 0xd560_5fcd_cf32_e217, 0xc031_4325_637a_1978,
        0xad1c_8eab_5ee4_3ba2, 0x9bec_ce62_836a_c5b0, 0x8c71_dcd9_ba0b_495c, 0xfd00_b897_4782_3938,
        0xe3e2_7a44_4d8d_991a,
    ]
    private static let powersOfTenBy16Exponents: [Int] = [
        54, 107, 160, 213, 266, 319, 373, 426, 479, 532, 585, 638, 691, 745, 798, 851, 904, 957, 1010, 1064, 1117,
    ]

    static func roundTripText(_ value: Double) -> String {
        precondition(value.isFinite, "JSON cannot hold NaN or Infinity")
        let fifteenDigits = number(value, precision: 15)
        if toDouble(fifteenDigits) == value {
            return general(fifteenDigits, precision: 15)
        }
        return general(number(value, precision: 17), precision: 17)
    }

    static func parse(jsonNumber text: String) -> Double? {
        var number = NumberBuffer()
        var significantDigits: [UInt8] = []
        var lastNonZeroCount = 0
        var seenNonZero = false
        var inFraction = false
        var bytes = Array(text.utf8)[...]
        if bytes.first == UInt8(ascii: "-") {
            number.isNegative = true
            bytes = bytes.dropFirst()
        }
        while let character = bytes.first, character != UInt8(ascii: "e"), character != UInt8(ascii: "E") {
            bytes = bytes.dropFirst()
            if character == UInt8(ascii: ".") {
                inFraction = true
                continue
            }
            let digit = character - UInt8(ascii: "0")
            if digit != 0 || seenNonZero {
                if significantDigits.count < maxBufferedDigits {
                    significantDigits.append(digit)
                    if digit != 0 {
                        lastNonZeroCount = significantDigits.count
                    }
                }
                if !inFraction {
                    number.scale += 1
                }
                seenNonZero = true
            } else if inFraction {
                number.scale -= 1
            }
        }
        number.digits = Array(significantDigits[..<lastNonZeroCount])
        if !bytes.isEmpty {
            number.scale += exponent(Array(bytes.dropFirst()))
        }
        let value = toDouble(number)
        guard value.isFinite else {
            return nil
        }
        return value == 0 ? 0 : value
    }

    private static func exponent(_ text: [UInt8]) -> Int {
        var digits = text[...]
        let isNegative = digits.first == UInt8(ascii: "-")
        if digits.first == UInt8(ascii: "-") || digits.first == UInt8(ascii: "+") {
            digits = digits.dropFirst()
        }
        var exponent = 0
        for character in digits {
            exponent = exponent * 10 + Int(character - UInt8(ascii: "0"))
            if exponent > 1000 {
                exponent = 9999
                break
            }
        }
        return isNegative ? -exponent : exponent
    }

    private static func number(_ value: Double, precision: Int) -> NumberBuffer {
        if value.bitPattern == 0 {
            return NumberBuffer(isNegative: false, digits: [UInt8](repeating: 0, count: precision), scale: 0)
        }
        let scientific = String(format: "%.40e", value)
        let parts = scientific.split(separator: "e")
        guard parts.count == 2, let exponent = Int(parts[1]) else {
            preconditionFailure("unexpected %e output: \(scientific)")
        }
        let allDigits = parts[0].utf8.filter { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }
            .map { $0 - UInt8(ascii: "0") }
        var number = NumberBuffer(
            isNegative: value.sign == .minus, digits: Array(allDigits.prefix(precision)),
            scale: exponent == 0 ? 1 : exponent + 1)
        number.digits += [UInt8](repeating: 0, count: precision - number.digits.count)
        guard allDigits.count > precision, allDigits[precision] >= 5 else {
            return number
        }
        var index = precision - 1
        while number.digits[index] == 9 && index > 0 {
            number.digits[index] = 0
            index -= 1
        }
        if index == 0 && number.digits[index] == 9 {
            number.digits[index] = 1
            number.scale += 1
        } else {
            number.digits[index] += 1
        }
        return number
    }

    private static func general(_ number: NumberBuffer, precision: Int) -> String {
        var digits = number.digits
        while digits.last == 0 {
            digits.removeLast()
        }
        if digits.isEmpty {
            return "0"
        }
        var digitPosition = number.scale
        let isScientific = digitPosition > precision || digitPosition < -3
        if isScientific {
            digitPosition = 1
        }
        var text = number.isNegative ? "-" : ""
        var remaining = digits[...]
        if digitPosition > 0 {
            for _ in 0..<digitPosition {
                text += remaining.popFirst().map { String($0) } ?? "0"
            }
        } else {
            text += "0"
        }
        if !remaining.isEmpty || digitPosition < 0 {
            text += "." + String(repeating: "0", count: max(0, -digitPosition))
            text += remaining.map { String($0) }.joined()
        }
        if isScientific {
            let exponent = number.scale - 1
            let exponentDigits = String(exponent.magnitude)
            text += "E" + (exponent < 0 ? "-" : "+") + (exponentDigits.count < 2 ? "0" : "") + exponentDigits
        }
        return text
    }

    private static func toDouble(_ number: NumberBuffer) -> Double {
        let digits = number.digits.drop { $0 == 0 }
        if digits.isEmpty {
            return 0
        }
        let total = number.digits.count
        var remaining = digits.count
        var count = min(remaining, 9)
        remaining -= count
        var mantissa = UInt64(digitsToInt(digits.prefix(count)))
        if remaining > 0 {
            count = min(remaining, 9)
            remaining -= count
            let multiplier = UInt32(
                truncatingIfNeeded: powersOfTen[count - 1] >> (64 - powersOfTenExponents[count - 1]))
            mantissa =
                UInt64(UInt32(truncatingIfNeeded: mantissa)) &* UInt64(multiplier)
                &+ UInt64(digitsToInt(digits.dropFirst(9).prefix(count)))
        }
        let scale = number.scale - (total - remaining)
        let absoluteScale = abs(scale)
        if absoluteScale >= 22 * 16 {
            let infinityOrZero: Double = scale > 0 ? .infinity : 0
            return number.isNegative ? -infinityOrZero : infinityOrZero
        }

        var exponent = 64
        for shift in [32, 16, 8, 4, 2, 1] where mantissa & ~(UInt64.max >> shift) == 0 {
            mantissa <<= UInt64(shift)
            exponent -= shift
        }

        let smallIndex = absoluteScale & 15
        if smallIndex != 0 {
            let multiplierExponent = powersOfTenExponents[smallIndex - 1]
            exponent += scale < 0 ? -multiplierExponent + 1 : multiplierExponent
            let multiplier = powersOfTen[smallIndex + (scale < 0 ? 15 : 0) - 1]
            mantissa = multiplyLossy(mantissa, multiplier, exponent: &exponent)
        }
        let largeIndex = absoluteScale >> 4
        if largeIndex != 0 {
            let multiplierExponent = powersOfTenBy16Exponents[largeIndex - 1]
            exponent += scale < 0 ? -multiplierExponent + 1 : multiplierExponent
            let multiplier = powersOfTenBy16[largeIndex + (scale < 0 ? 21 : 0) - 1]
            mantissa = multiplyLossy(mantissa, multiplier, exponent: &exponent)
        }

        if mantissa & (1 << 10) != 0 {
            var rounded = mantissa &+ ((1 << 10) - 1) &+ ((mantissa >> 11) & 1)
            if rounded < mantissa {
                rounded = (rounded >> 1) | 0x8000_0000_0000_0000
                exponent += 1
            }
            mantissa = rounded
        }

        exponent += 0x3FE
        var bits: UInt64
        if exponent <= 0 {
            if exponent == -52 && mantissa >= 0x8000_0000_0000_0058 {
                bits = 1
            } else if exponent <= -52 {
                bits = 0
            } else {
                bits = mantissa >> UInt64(-exponent + 11 + 1)
            }
        } else if exponent >= 0x7FF {
            bits = 0x7FF0_0000_0000_0000
        } else {
            bits = (UInt64(exponent) << 52) &+ ((mantissa >> 11) & 0x000F_FFFF_FFFF_FFFF)
        }
        if number.isNegative {
            bits |= 0x8000_0000_0000_0000
        }
        return Double(bitPattern: bits)
    }

    private static func digitsToInt(_ digits: ArraySlice<UInt8>) -> UInt32 {
        digits.reduce(UInt32(0)) { $0 &* 10 &+ UInt32($1) }
    }

    private static func multiplyLossy(_ lhs: UInt64, _ rhs: UInt64, exponent: inout Int) -> UInt64 {
        let lhsHigh = lhs >> 32
        let lhsLow = lhs & 0xFFFF_FFFF
        let rhsHigh = rhs >> 32
        let rhsLow = rhs & 0xFFFF_FFFF
        var product = (lhsHigh &* rhsHigh) &+ ((lhsHigh &* rhsLow) >> 32) &+ ((lhsLow &* rhsHigh) >> 32)
        if product & 0x8000_0000_0000_0000 == 0 {
            product <<= 1
            exponent -= 1
        }
        return product
    }
}

enum JSON {
    static let maxDepth = 64

    static func parse(_ text: String) throws(JSONError) -> JSONValue {
        var parser = Parser(units: Array(text.utf16))
        return try parser.parseDocument()
    }

    enum StringEscaping {
        case package
        case newtonsoft
    }

    static func write(_ value: JSONValue, escaping: StringEscaping = .package) -> String {
        var output = ""
        write(value, escaping: escaping, to: &output)
        return output
    }

    private static func write(_ value: JSONValue, escaping: StringEscaping, to output: inout String) {
        switch value {
        case .null:
            output += "null"
        case .bool(let flag):
            output += flag ? "true" : "false"
        case .number(let number):
            output += number.raw
        case .string(let text):
            writeString(text, escaping: escaping, to: &output)
        case .object(let object):
            output += "{"
            for (index, entry) in object.entries.enumerated() {
                if index > 0 {
                    output += ","
                }
                writeString(entry.key, escaping: escaping, to: &output)
                output += ":"
                write(entry.value, escaping: escaping, to: &output)
            }
            output += "}"
        case .array(let items):
            output += "["
            for (index, item) in items.enumerated() {
                if index > 0 {
                    output += ","
                }
                write(item, escaping: escaping, to: &output)
            }
            output += "]"
        }
    }

    private static func writeString(_ text: String, escaping: StringEscaping, to output: inout String) {
        output += "\""
        for scalar in text.unicodeScalars {
            switch (scalar, escaping) {
            case ("\"", _):
                output += "\\\""
            case ("\\", _):
                output += "\\\\"
            case ("\n", _):
                output += "\\n"
            case ("\r", _):
                output += "\\r"
            case ("\t", _):
                output += "\\t"
            case ("\u{8}", .newtonsoft):
                output += "\\b"
            case ("\u{C}", .newtonsoft):
                output += "\\f"
            case ("\u{85}", .newtonsoft), ("\u{2028}", .newtonsoft), ("\u{2029}", .newtonsoft):
                writeUnicodeEscape(scalar, to: &output)
            default:
                if scalar.value < 0x20 {
                    writeUnicodeEscape(scalar, to: &output)
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        output += "\""
    }

    private static func writeUnicodeEscape(_ scalar: Unicode.Scalar, to output: inout String) {
        let hex = String(scalar.value, radix: 16)
        output += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
    }
}

private struct Parser {
    let units: [UInt16]
    var index = 0
    var depth = 0

    init(units: [UInt16]) {
        self.units = units
    }

    mutating func parseDocument() throws(JSONError) -> JSONValue {
        let value = try parseValue()
        skipWhitespace()
        if index != units.count {
            throw fail("unexpected trailing characters")
        }
        return value
    }

    private mutating func parseValue() throws(JSONError) -> JSONValue {
        skipWhitespace()
        if index >= units.count {
            throw fail("unexpected end of input")
        }
        let unit = units[index]
        switch unit {
        case UInt16(ascii: "{"):
            return .object(try parseObject())
        case UInt16(ascii: "["):
            return .array(try parseArray())
        case UInt16(ascii: "\""):
            return .string(try parseString())
        case UInt16(ascii: "t"):
            try expectLiteral("true")
            return .bool(true)
        case UInt16(ascii: "f"):
            try expectLiteral("false")
            return .bool(false)
        case UInt16(ascii: "n"):
            try expectLiteral("null")
            return .null
        default:
            if unit == UInt16(ascii: "-") || isDigit(unit) {
                return .number(try parseNumber())
            }
            throw fail("unexpected character '" + text([unit]) + "'")
        }
    }

    private mutating func parseObject() throws(JSONError) -> JSONObject {
        try enterNested()
        index += 1
        var result = JSONObject()
        var keyUnits = Set<[UInt16]>()
        skipWhitespace()
        if peek() == UInt16(ascii: "}") {
            index += 1
            depth -= 1
            return result
        }
        while true {
            skipWhitespace()
            if peek() != UInt16(ascii: "\"") {
                throw fail("expected a string key")
            }
            let units = try parseStringUnits()
            let key = text(units)
            skipWhitespace()
            try expect(":")
            let value = try parseValue()
            // Judged on the UTF-16 code units, as in Unity: keys that differ only in lone surrogates are different keys,
            // although both become U+FFFD in a Swift String.
            if !keyUnits.insert(units).inserted {
                throw fail("duplicate key \"" + key + "\"")
            }
            // Two different keys give the same String only through lone surrogates. No field the library reads has one,
            // so the first value is kept.
            if !result.containsKey(key) {
                result.add(value, forKey: key)
            }
            skipWhitespace()
            let next = peek()
            if next == UInt16(ascii: ",") {
                index += 1
                continue
            }
            if next == UInt16(ascii: "}") {
                index += 1
                depth -= 1
                return result
            }
            throw fail("expected ',' or '}'")
        }
    }

    private mutating func parseArray() throws(JSONError) -> [JSONValue] {
        try enterNested()
        index += 1
        var result: [JSONValue] = []
        skipWhitespace()
        if peek() == UInt16(ascii: "]") {
            index += 1
            depth -= 1
            return result
        }
        while true {
            result.append(try parseValue())
            skipWhitespace()
            let next = peek()
            if next == UInt16(ascii: ",") {
                index += 1
                continue
            }
            if next == UInt16(ascii: "]") {
                index += 1
                depth -= 1
                return result
            }
            throw fail("expected ',' or ']'")
        }
    }

    private mutating func parseString() throws(JSONError) -> String {
        text(try parseStringUnits())
    }

    private mutating func parseStringUnits() throws(JSONError) -> [UInt16] {
        index += 1
        var result: [UInt16] = []
        while true {
            if index >= units.count {
                throw fail("unterminated string")
            }
            let unit = units[index]
            index += 1
            if unit == UInt16(ascii: "\"") {
                return result
            }
            if unit < 0x20 {
                throw fail("control character in string")
            }
            if unit != UInt16(ascii: "\\") {
                result.append(unit)
                continue
            }
            if index >= units.count {
                throw fail("unterminated escape")
            }
            let escaped = units[index]
            index += 1
            switch escaped {
            case UInt16(ascii: "\""), UInt16(ascii: "\\"), UInt16(ascii: "/"):
                result.append(escaped)
            case UInt16(ascii: "b"):
                result.append(0x08)
            case UInt16(ascii: "f"):
                result.append(0x0C)
            case UInt16(ascii: "n"):
                result.append(0x0A)
            case UInt16(ascii: "r"):
                result.append(0x0D)
            case UInt16(ascii: "t"):
                result.append(0x09)
            case UInt16(ascii: "u"):
                if index + 4 > units.count {
                    throw fail("truncated \\u escape")
                }
                guard let code = hexValue(units[index..<index + 4]) else {
                    throw fail("invalid \\u escape")
                }
                result.append(code)
                index += 4
            default:
                throw fail("invalid escape '\\" + text([escaped]) + "'")
            }
        }
    }

    private mutating func parseNumber() throws(JSONError) -> JSONNumber {
        let start = index
        if peek() == UInt16(ascii: "-") {
            index += 1
        }
        if peek() == UInt16(ascii: "0") {
            index += 1
        } else if isDigit(peek()) {
            readDigits()
        } else {
            throw fail("invalid number")
        }
        if peek() == UInt16(ascii: ".") {
            index += 1
            if !isDigit(peek()) {
                throw fail("invalid number")
            }
            readDigits()
        }
        if peek() == UInt16(ascii: "e") || peek() == UInt16(ascii: "E") {
            index += 1
            if peek() == UInt16(ascii: "+") || peek() == UInt16(ascii: "-") {
                index += 1
            }
            if !isDigit(peek()) {
                throw fail("invalid number")
            }
            readDigits()
        }
        return JSONNumber(raw: text(Array(units[start..<index])))
    }

    private mutating func readDigits() {
        while isDigit(peek()) {
            index += 1
        }
    }

    private func isDigit(_ unit: UInt16) -> Bool {
        unit >= UInt16(ascii: "0") && unit <= UInt16(ascii: "9")
    }

    private func hexValue(_ digits: ArraySlice<UInt16>) -> UInt16? {
        var value: UInt16 = 0
        for unit in digits {
            guard unit < 0x80, let digit = Character(Unicode.Scalar(UInt8(unit))).hexDigitValue else {
                return nil
            }
            value = value << 4 | UInt16(digit)
        }
        return value
    }

    private mutating func expectLiteral(_ literal: String) throws(JSONError) {
        let literalUnits = Array(literal.utf16)
        guard index + literalUnits.count <= units.count,
            units[index..<index + literalUnits.count].elementsEqual(literalUnits)
        else {
            throw fail("invalid literal")
        }
        index += literalUnits.count
    }

    private mutating func expect(_ expected: Unicode.Scalar) throws(JSONError) {
        if peek() != UInt16(ascii: expected) {
            throw fail("expected '\(expected)'")
        }
        index += 1
    }

    private func peek() -> UInt16 {
        index < units.count ? units[index] : 0
    }

    private mutating func skipWhitespace() {
        while index < units.count {
            let unit = units[index]
            if unit != UInt16(ascii: " ") && unit != UInt16(ascii: "\t") && unit != UInt16(ascii: "\n")
                && unit != UInt16(ascii: "\r")
            {
                return
            }
            index += 1
        }
    }

    private mutating func enterNested() throws(JSONError) {
        depth += 1
        if depth > JSON.maxDepth {
            throw fail("nesting too deep")
        }
    }

    private func text(_ codeUnits: [UInt16]) -> String {
        // A lone surrogate cannot live in a Swift String; it becomes U+FFFD, as .NET writes it in UTF-8.
        String(decoding: codeUnits, as: UTF16.self)
    }

    private func fail(_ message: String) -> JSONError {
        JSONError(message: message + " at position " + String(index))
    }
}
