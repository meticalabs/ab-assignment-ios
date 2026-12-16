import Testing

@testable import ABAssignmentKit

struct AssignmentConfigTests {
    private static let game = "studio_mygame-20261016-"

    private static func config(_ experimentId: String, _ percentage: String) -> String {
        "{\"experiment_id\":\"" + experimentId + "\",\"metica_percentage\":" + percentage + ",\"enabled\":true}"
    }

    @Test(arguments: [
        ("\(game)50", "50", 5000),
        ("\(game)0", "0", 0),
        ("\(game)100", "100", 10000),
        ("\(game)12.5", "12.5", 1250),
        ("\(game)0.05", "0.05", 5),
        ("com.studio.mygame-20261016-50", "50", 5000),
    ])
    func acceptsValidExperimentIds(experimentId: String, percentage: String, expectedBasisPoints: Int) throws {
        let parsed = try AssignmentConfig.parse(Self.config(experimentId, percentage))
        #expect(parsed.experimentId == experimentId)
        #expect(parsed.meticaPercentageBasisPoints == expectedBasisPoints)
        #expect(parsed.enabled)
    }

    @Test(arguments: [
        ("Com.studio.mygame-20261016-50", "50"),
        ("com-studio-20261016-50", "50"),
        ("\(game)050", "50"),
        ("\(game)50.0", "50"),
        ("\(game)12.50", "12.5"),
        ("\(game)100.5", "100"),
        ("studio_mygame-20261332-50", "50"),
        ("studio_mygame-20260230-50", "50"),
        ("\(game)50", "90"),
        ("studio_mygame_2026_10", "50"),
        ("studio_game_2026_10", "50"),
        ("", "50"),
    ])
    func rejectsInvalidExperimentIds(experimentId: String, percentage: String) {
        #expect(throws: ABAssignment.ConfigError.self) {
            try AssignmentConfig.parse(Self.config(experimentId, percentage))
        }
    }

    @Test func rejectsGameSegmentLongerThan64Characters() throws {
        let id = String(repeating: "a", count: 65) + "-20261016-50"
        #expect(id.utf16.count == 77)
        #expect(throws: ABAssignment.ConfigError.self) { try AssignmentConfig.parse(Self.config(id, "50")) }
        let longest = String(repeating: "a", count: 64) + "-20261016-0.05"
        #expect(longest.utf16.count == 78)
        #expect(try AssignmentConfig.parse(Self.config(longest, "0.05")).meticaPercentageBasisPoints == 5)
    }

    @Test func rejectsTrailingNewlineInId() {
        #expect(throws: ABAssignment.ConfigError.self) {
            try AssignmentConfig.parse(Self.config(Self.game + "50\\n", "50"))
        }
    }

    @Test func acceptsUnknownExtraFields() throws {
        let json =
            "{\"experiment_id\":\"" + Self.game + "50\",\"metica_percentage\":50,\"enabled\":false,"
            + "\"future_field\":{\"nested\":[1,2,{\"x\":null}]},\"other\":\"x\"}"
        #expect(try AssignmentConfig.parse(json).enabled == false)
    }

    @Test func bucketingExperimentIdDefaultsToTheExperimentId() throws {
        #expect(
            try AssignmentConfig.parse(Self.config(Self.game + "50", "50")).bucketingExperimentId == Self.game + "50")
    }

    @Test func acceptsBucketingExperimentIdOfAnEarlierExperiment() throws {
        let json =
            "{\"experiment_id\":\"studio_mygame-20261020-90\",\"metica_percentage\":90,\"enabled\":true,"
            + "\"bucketing_experiment_id\":\"" + Self.game + "50\"}"
        let parsed = try AssignmentConfig.parse(json)
        #expect(parsed.experimentId == "studio_mygame-20261020-90")
        #expect(parsed.bucketingExperimentId == Self.game + "50")
        #expect(parsed.meticaPercentageBasisPoints == 9000)
    }

    @Test(
        arguments: [
            (
                "studio_mygame-20261016",
                "bucketing_experiment_id \"studio_mygame-20261016\" does not match "
                    + "<game-applovin-id>-<YYYYMMDD>-<metica_percentage>"
            ),
            ("studio_mygame-20261332-50", "bucketing_experiment_id datestamp \"20261332\" is not a real calendar date"),
        ] as [(String, String)])
    func invalidBucketingExperimentIdErrorNamesTheField(bucketingId: String, expectedError: String) {
        let json =
            "{\"experiment_id\":\"" + Self.game + "90\",\"metica_percentage\":90,\"enabled\":true,"
            + "\"bucketing_experiment_id\":\"" + bucketingId + "\"}"
        #expect(throws: ABAssignment.ConfigError(expectedError)) { try AssignmentConfig.parse(json) }
    }

    @Test(arguments: [
        "{\"experiment_id\":\"\(game)90\",\"metica_percentage\":90,\"enabled\":true,\"bucketing_experiment_id\":50}",
        "{\"experiment_id\":\"\(game)90\",\"metica_percentage\":90,\"enabled\":true,\"bucketing_experiment_id\":null}",
        "{\"experiment_id\":\"\(game)90\",\"metica_percentage\":90,\"enabled\":true,\"bucketing_experiment_id\":\"\"}",
        "{\"experiment_id\":\"\(game)90\",\"metica_percentage\":90,\"enabled\":true,\"bucketing_experiment_id\":\"studio_mygame-20261016\"}",
        "{\"metica_percentage\":50,\"enabled\":true}",
        "{\"experiment_id\":\"\(game)50\",\"enabled\":true}",
        "{\"experiment_id\":\"\(game)50\",\"metica_percentage\":50}",
        "{\"experiment_id\":50,\"metica_percentage\":50,\"enabled\":true}",
        "{\"experiment_id\":\"\(game)50\",\"metica_percentage\":\"50\",\"enabled\":true}",
        "{\"experiment_id\":\"\(game)50\",\"metica_percentage\":50,\"enabled\":\"true\"}",
        "{\"experiment_id\":\"\(game)50\",\"metica_percentage\":50,\"enabled\":1}",
        "{\"experiment_id\":\"\(game)100\",\"metica_percentage\":100.5,\"enabled\":true}",
        "{\"experiment_id\":\"\(game)0\",\"metica_percentage\":-1,\"enabled\":true}",
        "{\"experiment_id\":\"\(game)12.5\",\"metica_percentage\":12.501,\"enabled\":true}",
        "{\"experiment_id\":\"\(game)50\",\"experiment_id\":\"\(game)50\",\"metica_percentage\":50,\"enabled\":true}",
        "[1,2]",
        "{\"experiment_id\":",
        "{\"experiment_id\":\"\(game)50\",\"metica_percentage\":50,\"enabled\":true} x",
        "",
    ])
    func rejectsInvalidValues(json: String) {
        #expect(throws: ABAssignment.ConfigError.self) { try AssignmentConfig.parse(json) }
    }

    @Test(
        arguments: [
            (nil, "config value is empty"),
            ("", "config value is empty"),
            ("x", "config value is not valid JSON: unexpected character 'x' at position 0"),
            ("[1,2]", "config value is not a JSON object"),
            ("{}", "experiment_id is missing"),
            ("{\"experiment_id\":1}", "experiment_id is not a string"),
            ("{\"experiment_id\":\"x\"}", "metica_percentage is missing"),
            ("{\"experiment_id\":\"x\",\"metica_percentage\":null}", "metica_percentage is not a number"),
            ("{\"experiment_id\":\"x\",\"metica_percentage\":50}", "enabled is missing"),
            ("{\"experiment_id\":\"x\",\"metica_percentage\":50,\"enabled\":0}", "enabled is not a bool"),
            (
                "{\"experiment_id\":\"x\",\"metica_percentage\":50,\"enabled\":true}",
                "experiment_id \"x\" does not match <game-applovin-id>-<YYYYMMDD>-<metica_percentage>"
            ),
            (config("g-20260230-50", "50"), "experiment_id datestamp \"20260230\" is not a real calendar date"),
            (
                config("g-20261016-50", "90"),
                "the percentage segment of experiment_id \"g-20261016-50\" does not equal metica_percentage 90"
            ),
        ] as [(String?, String)])
    func reportsTheFirstProblemInUnityOrder(json: String?, expectedError: String) {
        #expect(throws: ABAssignment.ConfigError(expectedError)) { try AssignmentConfig.parse(json) }
    }

    @Test func acceptsEquivalentNumberForms() throws {
        #expect(try AssignmentConfig.parse(Self.config(Self.game + "50", "50.00")).meticaPercentageBasisPoints == 5000)
        #expect(try AssignmentConfig.parse(Self.config(Self.game + "50", "5e1")).meticaPercentageBasisPoints == 5000)
    }

    @Test(arguments: [
        ("0", "1e-29", 0),
        ("0", "1e-400", 0),
        ("50", "50.00000000000000000000000000001", 5000),
        ("0", "-0", 0),
        ("0", "-0.0", 0),
        ("100", "100.00", 10000),
        ("0.05", "5e-2", 5),
        ("12.5", "0.125e2", 1250),
        ("50", "49.999999999999999999999999999999", 5000),
        ("100", "99.999999999999999999999999999999", 10000),
        ("99.99", "99.99", 9999),
        ("0.01", "0.01", 1),
        ("50", "5E+1", 5000),
    ])
    func percentageFollowsDotNetDecimalRounding(idPercentage: String, percentage: String, basisPoints: Int) throws {
        let parsed = try AssignmentConfig.parse(Self.config(Self.game + idPercentage, percentage))
        #expect(parsed.meticaPercentageBasisPoints == basisPoints)
    }

    @Test(arguments: [
        ("0", "1e-28", "metica_percentage 1e-28 has more than two decimals"),
        (
            "50", "50.0000000000000000000000001",
            "metica_percentage 50.0000000000000000000000001 has more than two decimals"
        ),
        ("100", "1E28", "metica_percentage 1E28 is not between 0 and 100"),
        ("100", "1E29", "metica_percentage 1E29 is out of range"),
        ("100", "100.001", "metica_percentage 100.001 is not between 0 and 100"),
        ("0", "-0.001", "metica_percentage -0.001 is not between 0 and 100"),
        (
            "0", "0.004999999999999999999999999999",
            "metica_percentage 0.004999999999999999999999999999 has more than two decimals"
        ),
    ])
    func percentageRejectionsFollowDotNetDecimal(idPercentage: String, percentage: String, expectedError: String) {
        #expect(throws: ABAssignment.ConfigError(expectedError)) {
            try AssignmentConfig.parse(Self.config(Self.game + idPercentage, percentage))
        }
    }

    @Test func numbersOutsideTheConfigFieldsDoNotMatter() throws {
        let json = "{\"experiment_id\":\"" + Self.game + "50\",\"metica_percentage\":50,\"enabled\":true,\"x\":1e400}"
        #expect(try AssignmentConfig.parse(json).meticaPercentageBasisPoints == 5000)
    }

    @Test(arguments: [
        ("g-20240229-50", true),
        ("g-20230229-50", false),
        ("g-21000229-50", false),
        ("g-20000229-50", true),
        ("g-00010101-50", true),
        ("g-00000101-50", false),
        ("g-99991231-50", true),
        ("g-20261131-50", false),
        ("g-20261231-50", true),
        ("g-20261300-50", false),
        ("g-20261000-50", false),
    ])
    func datestampMustBeARealGregorianDate(experimentId: String, isValid: Bool) {
        #expect(
            (try? AssignmentConfig.experimentIdBasisPoints(experimentId, field: AssignmentConfig.experimentIdField))
                == (isValid ? 5000 : nil))
    }

    @Test func publicValidatorMatchesInternalRules() throws {
        #expect(throws: Never.self) { try AssignmentConfig.parse(Self.config(Self.game + "50", "50")) }
        do {
            _ = try AssignmentConfig.parse(Self.config(Self.game + "50", "90"))
            Issue.record("a percentage segment that differs from metica_percentage was accepted")
        } catch {
            #expect(error.description.contains("does not equal"))
        }
    }

    @Test func wholeDoublesKeepTheirTypeThroughJson() throws {
        #expect(JSON.write(.number(JSONNumber(50.0))) == "50.0")
        #expect(JSON.write(.number(JSONNumber(12.5))) == "12.5")
        guard case .number(let parsed) = try JSON.parse(JSON.write(.number(JSONNumber(50.0)))) else {
            Issue.record("50.0 did not read back as a number")
            return
        }
        #expect(try parsed.toLongOrDouble() == .double(50.0))
    }

    @Test func jsonRoundTripKeepsEscapes() throws {
        let text = JSON.write(
            .object([
                "s": .string("a\"b\\c\n\u{1}\u{E9}"),
                "b": .bool(true),
                "l": .number(JSONNumber(Int64(42))),
                "d": .number(JSONNumber(12.5)),
            ]))
        guard case .object(let fields) = try JSON.parse(text) else {
            Issue.record("the written object did not read back as an object")
            return
        }
        #expect(fields["s"] == .string("a\"b\\c\n\u{1}\u{E9}"))
        #expect(fields["b"] == .bool(true))
        guard case .number(let long) = fields["l"], case .number(let double) = fields["d"] else {
            Issue.record("numbers did not read back as numbers")
            return
        }
        #expect(try long.toLongOrDouble() == .integer(42))
        #expect(try double.toLongOrDouble() == .double(12.5))
    }
}
