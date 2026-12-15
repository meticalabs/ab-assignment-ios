import Foundation
import Testing

struct ParityFixture: Decodable, Sendable {
    struct BucketingEntry: Decodable, Sendable {
        let experimentId: String
        let userId: String
        let bucket: Int
    }

    struct GroupForEntry: Decodable, Sendable {
        let bucket: Int
        let basisPoints: Int
        let group: String
    }

    struct ConfigEntry: Decodable, Sendable {
        let raw: String?
        let valid: Bool
        let experimentId: String?
        let bucketingExperimentId: String?
        let meticaPercentageBasisPoints: Int?
        let enabled: Bool?
        let error: String?
    }

    struct CustomIdsEncodingEntry: Decodable, Sendable {
        let pairs: [[String]]
        let encoded: String
        let omittedSources: [String]
    }

    struct QueryEncodingEntry: Decodable, Sendable {
        let input: String?
        let encoded: String
    }

    struct CapEntry: Decodable, Sendable {
        let input: String
        let inputUtf16Length: Int
        let output: String?
        let outputUtf16: [UInt16]
        let outputUtf8Hex: String
    }

    struct EventTypeEntry: Decodable, Sendable {
        let name: String?
        let valid: Bool
        let error: String?
    }

    struct CustomDomainEntry: Decodable, Sendable {
        let function: String
        let raw: String?
        let defaultBaseUrl: String?
        let result: String?
        let error: String?
    }

    struct JSONRoundTripEntry: Decodable, Sendable {
        let text: String
        let ok: Bool
        let written: String?
        let error: String?
    }

    let bucketing: [BucketingEntry]?
    let groupFor: [GroupForEntry]?
    let config: [ConfigEntry]?
    let customIdsEncoding: [CustomIdsEncodingEntry]?
    let queryEncoding: [QueryEncodingEntry]?
    let cap: [CapEntry]?
    let eventType: [EventTypeEntry]?
    let customDomain: [CustomDomainEntry]?
    let jsonRoundtrip: [JSONRoundTripEntry]?

    private static let loaded = Result { () throws -> ParityFixture in
        guard
            let url = Bundle.module.url(forResource: "parity-fixture", withExtension: "json", subdirectory: "Fixtures")
        else {
            throw CocoaError(.fileNoSuchFile)
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(ParityFixture.self, from: Data(contentsOf: url))
    }

    static func section<Entry>(
        _ section: KeyPath<ParityFixture, [Entry]?>, sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> [Entry] {
        let entries = try #require(
            try loaded.get()[keyPath: section], "section missing", sourceLocation: sourceLocation)
        try #require(!entries.isEmpty, "section empty", sourceLocation: sourceLocation)
        return entries
    }
}
