import Testing

@testable import ABAssignmentKit

struct BucketingTests {
    private static let readmeVectors: [(String, String, Int)] = [
        ("studio_mygame-20261016-50", "user-0", 465),
        ("studio_mygame-20261016-50", "user-1", 253),
        ("studio_mygame-20261016-50", "user-2", 2694),
        ("studio_mygame-20261016-50", "6c0f2b0e9d6a4f7f8a0c1d2e3f405162", 4221),
        ("studio_mygame-20261016-12.5", "user-0", 5302),
        ("studio_mygame-20261016-12.5", "user-1", 4056),
        ("studio_mygame-20261016-12.5", "6c0f2b0e9d6a4f7f8a0c1d2e3f405162", 7512),
        ("studio_mygame-20261016-90", "user-0", 6572),
        ("studio_mygame-20261016-90", "user-2", 9362),
        ("studio_mygame-20261016-90", "6c0f2b0e9d6a4f7f8a0c1d2e3f405162", 4386),
    ]

    @Test(arguments: readmeVectors)
    func matchesPublishedTestVectors(experimentId: String, userId: String, expectedBucket: Int) {
        #expect(Bucketing.bucket(bucketingExperimentId: experimentId, userId: userId) == expectedBucket)
    }

    @Test(arguments: [
        ("studio_mygame-20261016-50", 5000),
        ("studio_mygame-20261016-10", 1000),
        ("studio_mygame-20261016-90", 9000),
    ])
    func splitIsWithinOnePointAndUniform(experimentId: String, percentageBasisPoints: Int) {
        let users = 100_000
        var metica = 0
        var ranges = [Int](repeating: 0, count: 100)
        for index in 0..<users {
            let bucket = Bucketing.bucket(bucketingExperimentId: experimentId, userId: "user-\(index)")
            ranges[bucket / 100] += 1
            if Bucketing.group(bucket: bucket, meticaPercentageBasisPoints: percentageBasisPoints) == .metica {
                metica += 1
            }
        }
        let share = 100.0 * Double(metica) / Double(users)
        #expect(abs(share - Double(percentageBasisPoints) / 100.0) <= 1.0)

        // 148.23 is the chi-square critical value for p = 0.001 at 99 degrees of freedom.
        let expected = Double(users) / 100.0
        let chiSquare = ranges.reduce(0.0) { $0 + (Double($1) - expected) * (Double($1) - expected) / expected }
        #expect(chiSquare < 148.23)
    }

    @Test func edgesOfTheSplit() {
        #expect(Bucketing.group(bucket: 0, meticaPercentageBasisPoints: 0) == .baseline, "0% puts bucket 0 in Baseline")
        #expect(
            Bucketing.group(bucket: 9999, meticaPercentageBasisPoints: 10000) == .metica, "100% puts 9999 in Metica")
        #expect(Bucketing.group(bucket: 1249, meticaPercentageBasisPoints: 1250) == .metica, "12.5%: 1249 is Metica")
        #expect(
            Bucketing.group(bucket: 1250, meticaPercentageBasisPoints: 1250) == .baseline, "12.5%: 1250 is Baseline")
        #expect(Bucketing.group(bucket: 4999, meticaPercentageBasisPoints: 5000) == .metica, "50%: 4999 is Metica")
        #expect(Bucketing.group(bucket: 5000, meticaPercentageBasisPoints: 5000) == .baseline, "50%: 5000 is Baseline")
    }

    @Test func zeroAndHundredPercentAssignEveryone() {
        for index in 0..<1000 {
            let user = "user-\(index)"
            let zeroBucket = Bucketing.bucket(bucketingExperimentId: "g-20261016-0", userId: user)
            let hundredBucket = Bucketing.bucket(bucketingExperimentId: "g-20261016-100", userId: user)
            #expect(Bucketing.group(bucket: zeroBucket, meticaPercentageBasisPoints: 0) == .baseline)
            #expect(Bucketing.group(bucket: hundredBucket, meticaPercentageBasisPoints: 10000) == .metica)
        }
    }

    @Test func bucketHashesTheUTF8OfExperimentIdColonUserId() {
        #expect(
            Bucketing.bucket(bucketingExperimentId: "a:b", userId: "c")
                == Bucketing.bucket(bucketingExperimentId: "a", userId: "b:c"))
        #expect(
            Bucketing.bucket(bucketingExperimentId: "g-20261016-50", userId: "\u{E9}")
                != Bucketing.bucket(bucketingExperimentId: "g-20261016-50", userId: "e\u{301}"))
        for index in 0..<1000 {
            #expect(
                (0..<Bucketing.bucketCount).contains(
                    Bucketing.bucket(bucketingExperimentId: "x", userId: "user-\(index)")))
        }
    }

    @Test func percentageChangeFullIdSaltRedrawsEveryoneSaltWithoutPercentageMovesOnlyThresholdBuckets() {
        let oldId = "studio_mygame-20261016-50"
        let newId = "studio_mygame-20261016-90"
        let saltWithoutPercentage = "studio_mygame-20261016"
        var fullIdMeticaToBaseline = 0
        var shortSaltMeticaToBaseline = 0
        var shortSaltMoved = 0
        for index in 0..<10_000 {
            let user = "user-\(index)"
            let fullIdOld = Bucketing.group(
                bucket: Bucketing.bucket(bucketingExperimentId: oldId, userId: user), meticaPercentageBasisPoints: 5000)
            let fullIdNew = Bucketing.group(
                bucket: Bucketing.bucket(bucketingExperimentId: newId, userId: user), meticaPercentageBasisPoints: 9000)
            if fullIdOld == .metica && fullIdNew == .baseline {
                fullIdMeticaToBaseline += 1
            }
            let shortSaltBucket = Bucketing.bucket(bucketingExperimentId: saltWithoutPercentage, userId: user)
            let shortSaltOld = Bucketing.group(bucket: shortSaltBucket, meticaPercentageBasisPoints: 5000)
            let shortSaltNew = Bucketing.group(bucket: shortSaltBucket, meticaPercentageBasisPoints: 9000)
            if shortSaltOld == .metica && shortSaltNew == .baseline {
                shortSaltMeticaToBaseline += 1
            }
            if shortSaltOld != shortSaltNew {
                shortSaltMoved += 1
                #expect((5000..<9000).contains(shortSaltBucket), "only buckets between the thresholds move")
            }
        }
        #expect(shortSaltMeticaToBaseline == 0, "a salt without the percentage never moves Metica to Baseline")
        #expect(shortSaltMoved > 0)
        #expect(fullIdMeticaToBaseline > 300, "about 10% of the old Metica half lands in Baseline")
    }
}
