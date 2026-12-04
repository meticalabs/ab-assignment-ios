import Foundation
import Testing

@testable import ABAssignmentKit

@Suite struct UTCTimeTests {
    @Test(arguments: [
        (1_796_206_536.3999, Int64(1_796_206_536_399)),
        (1_796_206_536.395, Int64(1_796_206_536_395)),
        (1_796_255_999.9996, Int64(1_796_255_999_999)),
        (0.0, Int64(0)),
    ])
    func millisecondsTruncateAsInCSharp(seconds: Double, expected: Int64) {
        #expect(UTCTime.unixMilliseconds(Date(timeIntervalSince1970: seconds)) == expected)
    }

    @Test func theLastHalfMillisecondOfADayStaysInThatDay() {
        let justBeforeMidnight = Date(timeIntervalSince1970: 1_796_255_999.9996)
        #expect(UTCTime.date(justBeforeMidnight) == "2026-12-02")
        #expect(UTCTime.timestamp(justBeforeMidnight) == "2026-12-02T23:59:59Z")
    }
}
