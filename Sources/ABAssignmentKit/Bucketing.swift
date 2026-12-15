import CryptoKit
import Foundation

enum Bucketing {
    static let bucketCount = 10_000

    static func bucket(bucketingExperimentId: String, userId: String) -> Int {
        let hash = SHA256.hash(data: Data((bucketingExperimentId + ":" + userId).utf8))
        let value = hash.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return Int(value % UInt64(bucketCount))
    }

    static func group(bucket: Int, meticaPercentageBasisPoints: Int) -> ABAssignment.Group {
        bucket < meticaPercentageBasisPoints ? .metica : .baseline
    }
}
