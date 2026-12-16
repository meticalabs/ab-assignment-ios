import Foundation

struct AssignmentConfig: Equatable {
    static let experimentIdField = "experiment_id"
    static let meticaPercentageField = "metica_percentage"
    static let enabledField = "enabled"
    static let bucketingExperimentIdField = "bucketing_experiment_id"

    let experimentId: String
    let bucketingExperimentId: String
    let meticaPercentageBasisPoints: Int
    let enabled: Bool

    static func parse(_ json: String?) throws(ABAssignment.ConfigError) -> AssignmentConfig {
        guard let json, !json.isEmpty else {
            throw ABAssignment.ConfigError("config value is empty")
        }
        let root: JSONValue
        do {
            root = try JSON.parse(json)
        } catch {
            throw ABAssignment.ConfigError("config value is not valid JSON: " + error.message)
        }
        guard case .object(let fields) = root else {
            throw ABAssignment.ConfigError("config value is not a JSON object")
        }

        guard let idValue = fields[experimentIdField] else {
            throw ABAssignment.ConfigError(experimentIdField + " is missing")
        }
        guard case .string(let experimentId) = idValue else {
            throw ABAssignment.ConfigError(experimentIdField + " is not a string")
        }

        guard let percentageValue = fields[meticaPercentageField] else {
            throw ABAssignment.ConfigError(meticaPercentageField + " is missing")
        }
        guard case .number(let percentageNumber) = percentageValue else {
            throw ABAssignment.ConfigError(meticaPercentageField + " is not a number")
        }
        let percentageBasisPoints = try basisPoints(of: percentageNumber)

        guard let enabledValue = fields[enabledField] else {
            throw ABAssignment.ConfigError(enabledField + " is missing")
        }
        guard case .bool(let enabled) = enabledValue else {
            throw ABAssignment.ConfigError(enabledField + " is not a bool")
        }

        let idPercentageBasisPoints = try experimentIdBasisPoints(experimentId, field: experimentIdField)
        if idPercentageBasisPoints != percentageBasisPoints {
            throw ABAssignment.ConfigError(
                "the percentage segment of " + experimentIdField + " \"" + experimentId + "\" does not equal "
                    + meticaPercentageField + " " + percentageNumber.raw)
        }

        var bucketingExperimentId = experimentId
        if let bucketingValue = fields[bucketingExperimentIdField] {
            guard case .string(let bucketingId) = bucketingValue else {
                throw ABAssignment.ConfigError(bucketingExperimentIdField + " is not a string")
            }
            _ = try experimentIdBasisPoints(bucketingId, field: bucketingExperimentIdField)
            bucketingExperimentId = bucketingId
        }

        return AssignmentConfig(
            experimentId: experimentId, bucketingExperimentId: bucketingExperimentId,
            meticaPercentageBasisPoints: percentageBasisPoints, enabled: enabled)
    }

    /// Checks the experiment id rules and returns the percentage segment in basis points. `field` is the config field
    /// that holds the id; the error text names it.
    static func experimentIdBasisPoints(_ experimentId: String, field: String) throws(ABAssignment.ConfigError) -> Int {
        guard let match = ExperimentIdPattern.match(experimentId) else {
            throw ABAssignment.ConfigError(
                field + " \"" + experimentId
                    + "\" does not match <game-applovin-id>-<YYYYMMDD>-<metica_percentage>")
        }
        guard isCalendarDate(match.datestamp) else {
            throw ABAssignment.ConfigError(
                field + " datestamp \"" + match.datestamp + "\" is not a real calendar date")
        }
        return match.percentageBasisPoints
    }

    private static func basisPoints(of number: JSONNumber) throws(ABAssignment.ConfigError) -> Int {
        guard let percentage = DotNetDecimal(numberText: number.raw) else {
            throw ABAssignment.ConfigError(meticaPercentageField + " " + number.raw + " is out of range")
        }
        if percentage.isNegative || percentage.exceedsHundred {
            throw ABAssignment.ConfigError(meticaPercentageField + " " + number.raw + " is not between 0 and 100")
        }
        guard let basisPoints = percentage.wholeHundredths else {
            throw ABAssignment.ConfigError(meticaPercentageField + " " + number.raw + " has more than two decimals")
        }
        return basisPoints
    }

    private static func isCalendarDate(_ datestamp: String) -> Bool {
        let digits = datestamp.utf8.map { Int($0) - Int(UInt8(ascii: "0")) }
        let year = digits[0..<4].reduce(0) { $0 * 10 + $1 }
        let month = digits[4] * 10 + digits[5]
        let day = digits[6] * 10 + digits[7]
        guard (1...9999).contains(year), (1...12).contains(month), day >= 1 else {
            return false
        }
        let isLeapYear = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let daysInMonth = [31, isLeapYear ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return day <= daysInMonth[month - 1]
    }
}

private enum ExperimentIdPattern {
    struct Match {
        let datestamp: String
        let percentageBasisPoints: Int
    }

    static func match(_ experimentId: String) -> Match? {
        let units = Array(experimentId.utf16)
        guard let gameEnd = units.firstIndex(of: UInt16(ascii: "-")), (1...64).contains(gameEnd),
            units[..<gameEnd].allSatisfy(isGameCharacter)
        else {
            return nil
        }
        let dateStart = gameEnd + 1
        let dateEnd = dateStart + 8
        guard units.count > dateEnd, units[dateStart..<dateEnd].allSatisfy(isDigit),
            units[dateEnd] == UInt16(ascii: "-"),
            let basisPoints = canonicalPercentageBasisPoints(units[(dateEnd + 1)...])
        else {
            return nil
        }
        return Match(
            datestamp: String(decoding: units[dateStart..<dateEnd], as: UTF16.self),
            percentageBasisPoints: basisPoints)
    }

    private static func canonicalPercentageBasisPoints(_ segment: ArraySlice<UInt16>) -> Int? {
        let units = Array(segment)
        if units == Array("100".utf16) {
            return 10_000
        }
        let pointIndex = units.firstIndex(of: UInt16(ascii: ".")) ?? units.count
        let integerPart = units[..<pointIndex]
        guard (1...2).contains(integerPart.count), integerPart.allSatisfy(isDigit),
            integerPart.count == 1 || integerPart.first != UInt16(ascii: "0")
        else {
            return nil
        }
        var hundredths = [UInt16(ascii: "0"), UInt16(ascii: "0")]
        if pointIndex < units.count {
            let fraction = units[(pointIndex + 1)...]
            guard (1...2).contains(fraction.count), fraction.allSatisfy(isDigit),
                fraction.last != UInt16(ascii: "0")
            else {
                return nil
            }
            hundredths.replaceSubrange(0..<fraction.count, with: fraction)
        }
        return (integerPart + hundredths).reduce(0) { $0 * 10 + Int($1 - UInt16(ascii: "0")) }
    }

    private static func isGameCharacter(_ unit: UInt16) -> Bool {
        (unit >= UInt16(ascii: "a") && unit <= UInt16(ascii: "z")) || isDigit(unit) || unit == UInt16(ascii: ".")
            || unit == UInt16(ascii: "_")
    }

    private static func isDigit(_ unit: UInt16) -> Bool {
        unit >= UInt16(ascii: "0") && unit <= UInt16(ascii: "9")
    }
}

struct DotNetDecimal: Equatable {
    private static let maxBufferedDigits = 50
    private static let maxPrecision = 29
    private static let maxScale = 28
    private static let multiplyLimit = digits("7922816251426433759354395033")
    private static let mantissaOverflow = digits("79228162514264337593543950336")
    private static let mantissaAfterOverflow = digits("7922816251426433759354395034")

    let isNegative: Bool
    let mantissa: [UInt8]
    let scale: Int

    init(isNegative: Bool, mantissa: [UInt8], scale: Int) {
        self.isNegative = isNegative && !mantissa.isEmpty
        self.mantissa = mantissa
        self.scale = mantissa.isEmpty ? 0 : scale
    }

    init?(numberText: String) {
        let (isNegative, buffer, pointScale) = Self.numberBuffer(Array(numberText.utf8))
        guard let (mantissa, scale) = Self.toDecimal(buffer: buffer, scale: pointScale) else {
            return nil
        }
        self.init(isNegative: isNegative, mantissa: mantissa, scale: scale)
    }

    var exceedsHundred: Bool {
        Self.compare(mantissa, Self.digits("100" + String(repeating: "0", count: scale))) > 0
    }

    var wholeHundredths: Int? {
        var hundredths = mantissa
        if scale <= 2 {
            hundredths += [UInt8](repeating: 0, count: hundredths.isEmpty ? 0 : 2 - scale)
        } else {
            let dropped = scale - 2
            guard hundredths.count > dropped, hundredths.suffix(dropped).allSatisfy({ $0 == 0 }) else {
                return nil
            }
            hundredths.removeLast(dropped)
        }
        return hundredths.reduce(0) { $0 * 10 + Int($1) }
    }

    private static func numberBuffer(_ text: [UInt8]) -> (isNegative: Bool, buffer: [UInt8], scale: Int) {
        var index = 0
        let isNegative = text.first == UInt8(ascii: "-")
        if isNegative {
            index += 1
        }
        var buffer: [UInt8] = []
        var scale = 0
        var seenNonZero = false
        var inFraction = false
        while index < text.count, text[index] != UInt8(ascii: "e"), text[index] != UInt8(ascii: "E") {
            let character = text[index]
            index += 1
            if character == UInt8(ascii: ".") {
                inFraction = true
                continue
            }
            let digit = character - UInt8(ascii: "0")
            if digit != 0 || seenNonZero {
                if buffer.count < maxBufferedDigits {
                    buffer.append(digit)
                }
                if !inFraction {
                    scale += 1
                }
                seenNonZero = true
            } else if inFraction {
                scale -= 1
            }
        }
        guard index < text.count else {
            return (isNegative, buffer, scale)
        }
        index += 1
        let isNegativeExponent = text[index] == UInt8(ascii: "-")
        if text[index] == UInt8(ascii: "-") || text[index] == UInt8(ascii: "+") {
            index += 1
        }
        var exponent = 0
        for character in text[index...] {
            exponent = exponent * 10 + Int(character - UInt8(ascii: "0"))
            if exponent > 1000 {
                exponent = 9999
                break
            }
        }
        return (isNegative, buffer, scale + (isNegativeExponent ? -exponent : exponent))
    }

    private static func toDecimal(buffer: [UInt8], scale: Int) -> (mantissa: [UInt8], scale: Int)? {
        if buffer.isEmpty {
            return ([], 0)
        }
        var exponent = scale
        if exponent > maxPrecision {
            return nil
        }
        var mantissa: [UInt8] = []
        var position = 0
        func next() -> UInt8? { position < buffer.count ? buffer[position] : nil }
        while exponent > 0 || (next() != nil && exponent > -maxScale) {
            let comparison = compare(mantissa, multiplyLimit)
            guard comparison < 0 || (comparison == 0 && (next() ?? 0) <= 5) else {
                break
            }
            let digit = next() ?? 0
            if next() != nil {
                position += 1
            }
            if !mantissa.isEmpty || digit != 0 {
                mantissa.append(digit)
            }
            exponent -= 1
        }
        if let roundingDigit = next(), roundingDigit >= 5, shouldRoundUp(buffer: buffer, at: position) {
            mantissa = increment(mantissa)
            if mantissa == mantissaOverflow {
                mantissa = mantissaAfterOverflow
                exponent += 1
            }
        }
        if exponent > 0 {
            return nil
        }
        if exponent <= -maxPrecision {
            return ([], 0)
        }
        return (mantissa, -exponent)
    }

    // .NET Framework's NumberBufferToDecimal: half-even, judged from the previous digit and at most 20 more digits.
    private static func shouldRoundUp(buffer: [UInt8], at position: Int) -> Bool {
        let previousDigitIsEven = position == 0 || buffer[position - 1] % 2 == 0
        guard buffer[position] == 5, previousDigitIsEven else {
            return true
        }
        var index = position + 1
        var remainingLookahead = 20
        while index < buffer.count, buffer[index] == 0, remainingLookahead != 0 {
            index += 1
            remainingLookahead -= 1
        }
        return index != buffer.count && remainingLookahead != 0
    }

    private static func increment(_ number: [UInt8]) -> [UInt8] {
        var result = number
        var index = result.count - 1
        while index >= 0 {
            if result[index] < 9 {
                result[index] += 1
                return result
            }
            result[index] = 0
            index -= 1
        }
        return [1] + result
    }

    private static func compare(_ lhs: [UInt8], _ rhs: [UInt8]) -> Int {
        if lhs.count != rhs.count {
            return lhs.count < rhs.count ? -1 : 1
        }
        for (left, right) in zip(lhs, rhs) where left != right {
            return left < right ? -1 : 1
        }
        return 0
    }

    private static func digits(_ text: String) -> [UInt8] {
        text.utf8.map { $0 - UInt8(ascii: "0") }
    }
}
