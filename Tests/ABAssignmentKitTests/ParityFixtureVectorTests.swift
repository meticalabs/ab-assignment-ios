import Foundation
import Testing

@testable import ABAssignmentKit

struct ParityFixtureVectorTests {
    private static let replacementCharacter: UInt16 = 0xFFFD

    // A Swift String holds Unity's lone surrogate as U+FFFD, so UTF-16 is compared with that mapping, UTF-8 exactly.
    private static let capLoneSurrogateExclusions: [Int: String] = [
        8: "186-unit cut splits a surrogate pair (207 units in)",
        19: "186-unit cut splits a surrogate pair (213 units in)",
    ]

    @Test func bucketing() throws {
        for (index, entry) in try ParityFixture.section(\.bucketing).enumerated() {
            #expect(
                Bucketing.bucket(bucketingExperimentId: entry.experimentId, userId: entry.userId) == entry.bucket,
                "entry \(index)")
        }
    }

    @Test func groupFor() throws {
        for (index, entry) in try ParityFixture.section(\.groupFor).enumerated() {
            let group = Bucketing.group(bucket: entry.bucket, meticaPercentageBasisPoints: entry.basisPoints)
            #expect(group.label == entry.group, "entry \(index)")
        }
    }

    @Test func config() throws {
        for (index, entry) in try ParityFixture.section(\.config).enumerated() {
            do {
                let config = try AssignmentConfig.parse(entry.raw)
                #expect(entry.valid, "entry \(index)")
                #expect(sameUnits(config.experimentId, entry.experimentId), "entry \(index)")
                #expect(sameUnits(config.bucketingExperimentId, entry.bucketingExperimentId), "entry \(index)")
                #expect(config.meticaPercentageBasisPoints == entry.meticaPercentageBasisPoints, "entry \(index)")
                #expect(config.enabled == entry.enabled, "entry \(index)")
            } catch {
                #expect(!entry.valid, "entry \(index)")
                #expect(sameUnits(error.description, entry.error), "entry \(index)")
            }
        }
    }

    @Test func customIdsEncoding() throws {
        for (index, entry) in try ParityFixture.section(\.customIdsEncoding).enumerated() {
            var ids = OrderedFields<String>()
            for pair in entry.pairs {
                try #require(pair.count == 2, "entry \(index)")
                ids.add(pair[1], forKey: pair[0])
            }
            let result = TextRules.encodeCustomIds(ids)
            #expect(result.encoded == entry.encoded, "entry \(index)")
            #expect(result.leftOutSources == entry.omittedSources, "entry \(index)")
        }
    }

    @Test func queryEncoding() throws {
        for (index, entry) in try ParityFixture.section(\.queryEncoding).enumerated() {
            #expect(TextRules.encodeQueryValue(entry.input ?? "") == entry.encoded, "entry \(index)")
        }
    }

    @Test func cap() throws {
        let entries = try ParityFixture.section(\.cap)
        let loneSurrogateEntries = Set(entries.indices.filter { entries[$0].output == nil })
        #expect(loneSurrogateEntries == Set(Self.capLoneSurrogateExclusions.keys))
        for (index, entry) in entries.enumerated() {
            #expect(TextRules.utf16Length(entry.input) == entry.inputUtf16Length, "entry \(index)")
            let output = EventValidation.cap(entry.input)
            #expect(hex(output.utf8) == entry.outputUtf8Hex, "entry \(index)")
            if let expected = entry.output {
                #expect(TextRules.ordinalEquals(output, expected), "entry \(index)")
                #expect(Array(output.utf16) == entry.outputUtf16, "entry \(index)")
            } else {
                let expectedUnits = entry.outputUtf16.map { UTF16.isSurrogate($0) ? Self.replacementCharacter : $0 }
                #expect(Array(output.utf16) == expectedUnits, "entry \(index)")
            }
        }
    }

    @Test func eventType() throws {
        for (index, entry) in try ParityFixture.section(\.eventType).enumerated() {
            let error = EventValidation.validationError(eventName: entry.name ?? "", payload: [:], reservedKeys: 0)
            #expect(sameUnits(error, entry.error), "entry \(index)")
            #expect((error == nil) == entry.valid, "entry \(index)")
        }
    }

    @Test func customDomain() throws {
        let entries = try ParityFixture.section(\.customDomain)
        #expect(Set(entries.map(\.function)) == ["normalize", "resolve_base_url"])
        for (index, entry) in entries.enumerated() {
            let outcome: Result<String, ABAssignment.CustomDomainError>
            switch entry.function {
            case "normalize":
                let raw = try #require(entry.raw, "entry \(index)")
                outcome = Result { () throws(ABAssignment.CustomDomainError) in try CustomDomain.normalize(raw) }
            case "resolve_base_url":
                let defaultBaseURL = try #require(entry.defaultBaseUrl, "entry \(index)")
                outcome = Result { () throws(ABAssignment.CustomDomainError) in
                    try CustomDomain.customBaseURL(raw: entry.raw ?? "") ?? defaultBaseURL
                }
            default:
                Issue.record("entry \(index): unknown function \(entry.function)")
                continue
            }
            switch outcome {
            case .success(let result):
                #expect(sameUnits(result, entry.result), "entry \(index)")
                #expect(entry.error == nil, "entry \(index)")
            case .failure(let error):
                #expect(sameUnits(error.description, entry.error), "entry \(index)")
                #expect(entry.result == nil, "entry \(index)")
            }
        }
    }

    @Test func jsonRoundTrip() throws {
        for (index, entry) in try ParityFixture.section(\.jsonRoundtrip).enumerated() {
            do {
                let written = JSON.write(try JSON.parse(entry.text))
                #expect(entry.ok, "entry \(index)")
                #expect(sameUnits(written, entry.written), "entry \(index)")
            } catch {
                #expect(!entry.ok, "entry \(index)")
                #expect(sameUnits(error.message, entry.error), "entry \(index)")
            }
        }
    }

    private func sameUnits(_ actual: String?, _ expected: String?) -> Bool {
        guard let actual, let expected else {
            return actual == nil && expected == nil
        }
        return TextRules.ordinalEquals(actual, expected)
    }

    private func hex(_ bytes: String.UTF8View) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}
