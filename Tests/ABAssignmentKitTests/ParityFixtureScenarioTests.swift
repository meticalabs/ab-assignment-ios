import Foundation
import Testing

@testable import ABAssignmentKit

extension SharedEngineSuite {
    /// Replays the engine sessions and the engine-bound vector sections of the parity fixture recorded by Unity.
    @MainActor
    @Suite struct ParityFixtureScenarioTests {
        private nonisolated static let mainActorOnly =
            "@MainActor member on iOS: the compiler refuses the call off the main thread, so Unity's log-and-ignore "
            + "path has no Swift counterpart"

        /// Inner ops of `off_main_thread` steps that are not replayed, with the reason.
        nonisolated static let offMainThreadExclusions: [String: String] = [
            "current": mainActorOnly,
            "user_id": mainActorOnly,
            "initialize": mainActorOnly,
            "set_consent_status": mainActorOnly,
            "add_custom_user_id": mainActorOnly,
            "report_custom_id": mainActorOnly,
            "set_assignment_mode": mainActorOnly,
            "report_client_assignment": mainActorOnly,
            "report_remote_config": mainActorOnly,
            "report_ads_init": mainActorOnly,
            "set_debug_override": mainActorOnly,
            "add_listener": mainActorOnly,
            "remove_listener": mainActorOnly,
            "tick": mainActorOnly,
            "pause": mainActorOnly,
            "resume": mainActorOnly,
            "flush": mainActorOnly,
        ]

        private static let fixture = Result { () throws -> JSONValue in
            guard
                let url = Bundle.module.url(
                    forResource: "parity-fixture", withExtension: "json", subdirectory: "Fixtures")
            else {
                throw CocoaError(.fileNoSuchFile)
            }
            return try JSON.parse(String(decoding: Data(contentsOf: url), as: UTF8.self))
        }

        private static func section(_ name: String) throws -> [JSONValue] {
            let entries = try #require(try fixture.get()[name]?.arrayValue, "section \(name) missing")
            try #require(!entries.isEmpty, "section \(name) empty")
            return entries
        }

        // MARK: scenarios

        @Test func everyScenarioMatchesUnity() throws {
            var replayed = 0
            var passed = 0
            var stepsCompared = 0
            var excludedByOp: [String: Int] = [:]
            for scenario in try Self.section("scenarios") {
                let name = scenario["name"]?.string ?? "?"
                #if !DEBUG
                    if scenario["requires_debug_build"]?.boolValue == true {
                        Issue.record("\(name) needs a DEBUG build: the debug override is compiled out")
                        continue
                    }
                #endif
                let replay = ScenarioReplay(scenario)
                replay.run()
                replayed += 1
                stepsCompared += replay.stepsCompared
                excludedByOp.merge(replay.excludedByOp, uniquingKeysWith: +)
                if replay.mismatches.isEmpty {
                    passed += 1
                } else {
                    Issue.record(Comment(rawValue: "scenario \(name):\n" + replay.mismatches.joined(separator: "\n")))
                }
            }
            let excluded = excludedByOp.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }
            print(
                "Scenario replay: \(passed)/\(replayed) scenarios passed, \(stepsCompared) steps compared, "
                    + "\(excludedByOp.values.reduce(0, +)) off_main_thread steps excluded (\(excluded.joined(separator: ", ")))"
            )
            #expect(replayed == 104)
        }

        @Test func exclusionTableNamesOnlyOffMainThreadOpsOfTheFixture() throws {
            var innerOps = Set<String>()
            for scenario in try Self.section("scenarios") {
                for step in scenario["steps"]?.arrayValue ?? [] where step["step"]?["op"]?.string == "off_main_thread" {
                    innerOps.insert(try #require(step["step"]?["step"]?["op"]?.string))
                }
            }
            for op in Self.offMainThreadExclusions.keys {
                #expect(innerOps.contains(op), "excluded op \(op) is not an off_main_thread op of the fixture")
            }
            #expect(
                innerOps.subtracting(Self.offMainThreadExclusions.keys)
                    == ["tag_placement", "try_get_current", "is_valid_config"])
        }

        @Test func placeholderMapBindsEachPlaceholderToOneValue() {
            let first = String(repeating: "a", count: 32)
            let second = String(repeating: "b", count: 32)
            var map = PlaceholderMap()
            var mismatches: [String] = []
            map.compare(
                .string("u=<user-1>&s=<session-1>"), .string("u=\(first)&s=\(second)"), at: "a", into: &mismatches)
            map.compare(.string("<user-1>"), .string(first), at: "b", into: &mismatches)
            #expect(mismatches.isEmpty)
            map.compare(.string("<user-1>"), .string(second), at: "c", into: &mismatches)
            map.compare(.string("<user-2>"), .string(first), at: "d", into: &mismatches)
            map.compare(.string("<event-1>"), .string(first), at: "e", into: &mismatches)
            map.compare(.object(["k": .null]), .object(["j": .null]), at: "f", into: &mismatches)
            map.compare(.number(JSONNumber(Int64(1))), .number(JSONNumber(1.0)), at: "g", into: &mismatches)
            #expect(mismatches.map { String($0.prefix(1)) } == ["c", "d", "e", "f", "g"])
        }

        // MARK: vectors

        @Test func tagPlacementVectors() throws {
            let configs = [
                "metica": "{\"experiment_id\":\"g-20261016-100\",\"metica_percentage\":100,\"enabled\":true}",
                "baseline": "{\"experiment_id\":\"g-20261016-0\",\"metica_percentage\":0,\"enabled\":true}",
            ]
            var count = 0
            for label in ["metica", "baseline", "unassigned"] {
                let store = FakeStore()
                store.values[AssignmentEngine.userIdKey] = "user-0"
                ABAssignment.resetForTests(
                    store: store, clock: FakeClock(utc: Harness.start), transport: FakeTransport(), platform: "android",
                    appVersion: Harness.version)
                if let config = configs[label] {
                    ABAssignment.reportRemoteConfig(.success, value: config, error: nil)
                }
                #expect(ABAssignment.current.label == label)
                for entry in try Self.section("tag_placement") where entry["label"]?.string == label {
                    let placement = entry["placement"]?.string
                    #expect(
                        ABAssignment.tagPlacement(placement) == entry["result"]?.string,
                        "placement \(placement ?? "nil")")
                    count += 1
                }
            }
            #expect(count == 84)
        }

        @Test func idCheckVectors() throws {
            let entries = try Self.section("id_check")
            for (index, entry) in entries.enumerated() {
                let input = try #require(entry["input"]?.string)
                #expect(input.utf16.count == entry["input_utf16_length"]?.int64.map(Int.init), "entry \(index)")
                let logs = LogCapture()
                logs.install()
                ABAssignment.resetForTests(
                    store: FakeStore(), clock: FakeClock(utc: Harness.start), transport: FakeTransport(),
                    platform: "android", appVersion: Harness.version)
                let sink = ListenerCapture()
                ABAssignment.addEventListener { [sink] name, payload in sink.record(name, payload) }
                ABAssignment.reportCustomId(input)
                #expect(!sink.named("upliftCustomIdMapping").isEmpty == entry["accepted"]?.boolValue, "entry \(index)")
                #expect(logs.errors.first == entry["error_log"]?.string, "entry \(index)")
            }
            #expect(entries.count == 40)
        }

        @Test func backoffVectors() throws {
            let entries = try Self.section("backoff")
            for entry in entries {
                let failedSends = try #require(entry["failed_sends"]?.int64)
                let jitter = try #require(entry["jitter"]?.doubleValue)
                #expect(
                    IngestSender.backoffMs(failedSends: Int(failedSends), jitter: jitter) == entry["ms"]?.int64,
                    "failed_sends \(failedSends) jitter \(jitter)")
            }
            #expect(entries.count == 123)
        }

        @Test func permanentFailureVectors() throws {
            let entries = try Self.section("permanent_failure")
            for entry in entries {
                let status = try #require(entry["status"]?.int64)
                #expect(
                    IngestSender.isPermanentFailure(Int(status)) == entry["permanent"]?.boolValue, "status \(status)")
            }
            #expect(entries.count == 43)
        }

        @Test func requestBodyVectors() throws {
            let entries = try Self.section("request_body")
            for (index, entry) in entries.enumerated() {
                var payload = JSONObject()
                for field in entry["fields"]?.arrayValue ?? [] {
                    payload.add(try Self.typedValue(field), forKey: try #require(field["key"]?.string))
                }
                let event = QueuedEvent(
                    name: try #require(entry["name"]?.string), eventId: try #require(entry["event_id"]?.string),
                    eventTimeMs: try #require(entry["event_time_ms"]?.int64),
                    userId: try #require(entry["user_id"]?.string), appVersion: entry["app_version"]?.string,
                    payload: payload)
                let appId = try #require(entry["app_id"]?.string)
                let platform = entry["platform"]?.string
                let consent = try #require(entry["consent_status"]?.string)
                let body = IngestSender.buildBody([event], appId: appId, platform: platform, consentStatus: consent)
                #expect(TextRules.ordinalEquals(body, try #require(entry["body"]?.string)), "entry \(index) body")

                let store = FakeStore()
                EventQueue(store: store).enqueue(event)
                let stored = try #require(store.values[EventQueue.storeKey])
                #expect(TextRules.ordinalEquals(stored, try #require(entry["stored_queue"]?.string)), "entry \(index)")

                let reloaded = EventQueue(store: store)
                try reloaded.load(newIdentity: { preconditionFailure("the stored event has its identity") })
                let afterQueue = IngestSender.buildBody(
                    reloaded.peekBatch(max: 10), appId: appId, platform: platform, consentStatus: consent)
                #expect(
                    TextRules.ordinalEquals(afterQueue, try #require(entry["body_after_queue"]?.string)),
                    "entry \(index) body after queue")
            }
            #expect(entries.count == 10)
        }

        private static func typedValue(_ field: JSONValue) throws -> JSONValue {
            let value = field["value"] ?? .null
            let text = value.string ?? ""
            switch field["type"]?.string {
            case "string":
                return .string(try #require(value.string))
            case "bool":
                guard case .bool = value else {
                    throw ReplayError("bool field without a bool value")
                }
                return value
            case "long":
                return .number(JSONNumber(try #require(Int64(text))))
            case "double":
                return .number(JSONNumber(try #require(Double(text))))
            case "null":
                return .null
            case let other:
                throw ReplayError("unknown field type \(other ?? "nil")")
            }
        }
    }
}

struct ReplayError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// Runs one fixture scenario through the public API and collects every difference from the Unity record.
@MainActor
final class ScenarioReplay {
    private let scenario: JSONValue
    private let store = FakeStore()
    private let clock: FakeClock
    private let transport = FakeTransport()
    private let platform: String?
    private var appVersion: String?
    private let logs = LogCapture()
    private var placeholders = PlaceholderMap()
    private var events: [(name: String, payload: EventPayload, extraListeners: [String])] = []
    private var listeners: [String: ABAssignment.EventListenerToken] = [:]

    private(set) var mismatches: [String] = []
    private(set) var stepsCompared = 0
    private(set) var excludedByOp: [String: Int] = [:]

    init(_ scenario: JSONValue) {
        self.scenario = scenario
        clock = FakeClock(utc: scenario["start_utc"]?.string ?? "")
        platform = scenario["platform"]?.string
        appVersion = scenario["app_version"]?.string
        for entry in scenario["initial_store"]?.objectValue?.entries ?? [] {
            store.values[entry.key] = entry.value.string
        }
        store.failKey = scenario["initial_fail_key"]?.string
        transport.autoStatus = scenario["auto_respond"]?.int64.map(Int.init)
    }

    func run() {
        logs.install()
        startProcess()
        for (index, record) in (scenario["steps"]?.arrayValue ?? []).enumerated() {
            guard let step = record["step"] else {
                mismatches.append("step \(index) has no op")
                return
            }
            if step["op"]?.string == "off_main_thread", let inner = step["step"]?["op"]?.string,
                SharedEngineSuite.ParityFixtureScenarioTests.offMainThreadExclusions[inner] != nil
            {
                excludedByOp[inner, default: 0] += 1
                continue
            }
            let logStart = logs.all.count
            let requestStart = transport.requests.count
            events.removeAll()
            let result: JSONValue
            do {
                result = try perform(step)
            } catch {
                mismatches.append("step \(index) \(JSON.write(step)): \(error)")
                return
            }
            stepsCompared += 1
            let actual: JSONObject = [
                "result": result,
                "events": .array(events.map(Self.eventJSON)),
                "requests": .array(transport.requests[requestStart...].map(Self.requestJSON)),
                "logs": .array(logs.all[logStart...].compactMap(Self.logJSON)),
            ]
            let expected: JSONObject = [
                "result": record["result"] ?? .null,
                "events": record["events"] ?? .null,
                "requests": record["requests"] ?? .null,
                "logs": .array((record["logs"]?.arrayValue ?? []).map(Self.expectedLogJSON)),
            ]
            let before = mismatches.count
            placeholders.compare(
                .object(expected), .object(actual), at: "step \(index) \(JSON.write(step))", into: &mismatches)
            if mismatches.count > before {
                return
            }
        }
        placeholders.compare(scenario["final_store"] ?? .null, storeJSON(), at: "final_store", into: &mismatches)
    }

    private func startProcess() {
        ABAssignment.resetForTests(
            store: store, clock: clock, transport: transport, platform: platform, appVersion: appVersion)
        listeners.removeAll()
        _ = ABAssignment.engine.addListener { [unowned self] name, payload in
            events.append((name: name, payload: payload, extraListeners: []))
        }
    }

    private func perform(_ step: JSONValue) throws -> JSONValue {
        switch step["op"]?.string {
        case "off_main_thread":
            return try performOffMainThread(try require(step["step"], "inner step"))
        case "initialize":
            return initialize(step)
        case "user_id":
            return .string(ABAssignment.userId)
        case "current":
            return Self.assignmentJSON(ABAssignment.current)
        case "try_get_current":
            return Self.tryGetCurrentJSON(ABAssignment.currentIfDecided)
        case "tag_placement":
            return .string(ABAssignment.tagPlacement(step["placement"]?.string))
        case "is_valid_config":
            return Self.validationJSON(step["json"]?.string ?? "")
        case "set_consent_status":
            ABAssignment.setConsentStatus(try Self.consentStatus(step["status"]?.string))
        case "add_custom_user_id":
            ABAssignment.addCustomUserId(source: step["source"]?.string ?? "", id: step["id"]?.string ?? "")
        case "report_custom_id":
            ABAssignment.reportCustomId(step["custom_id"]?.string ?? "", source: step["source"]?.string)
        case "set_assignment_mode":
            ABAssignment.setAssignmentMode(try Self.mode(step["mode"]?.string))
        case "report_client_assignment":
            ABAssignment.reportClientAssignment(
                group: try require(Self.group(step["group"]?.string), "group"),
                providerUserId: step["provider_user_id"]?.string, experimentId: step["experiment_id"]?.string)
        case "report_remote_config":
            ABAssignment.reportRemoteConfig(
                try Self.remoteConfigStatus(step["status"]?.string), value: step["value"]?.string,
                error: step["error"]?.string)
        case "report_ads_init":
            ABAssignment.reportAdsInit(
                try Self.adsInitStage(step["stage"]?.string), error: step["error"]?.string,
                meticaInternalGroup: step["metica_internal_group"]?.string,
                forcedHoldout: step["forced_holdout"]?.boolValue)
        case "set_debug_override":
            ABAssignment.setDebugOverride(Self.group(step["group"]?.string))
        case "add_listener":
            let id = try require(step["id"]?.string, "listener id")
            listeners[id] = ABAssignment.engine.addListener { [unowned self] _, _ in
                events[events.count - 1].extraListeners.append(id)
            }
        case "remove_listener":
            let id = try require(step["id"]?.string, "listener id")
            ABAssignment.removeEventListener(listeners[id] ?? ABAssignment.EventListenerToken(id: .max))
        case "advance":
            clock.advance(milliseconds: try require(step["ms"]?.int64, "ms"))
        case "tick":
            ABAssignment.engine.tick()
        case "pause":
            ABAssignment.engine.onApplicationPaused()
        case "resume":
            ABAssignment.engine.onApplicationResumed()
        case "flush":
            ABAssignment.engine.flushEvents()
        case "respond":
            try respond(step)
        case "set_auto_respond":
            transport.autoStatus = step["status"]?.int64.map(Int.init)
        case "set_app_version":
            appVersion = step["version"]?.string
        case "relaunch":
            for request in transport.pending {
                request.drop()
            }
            startProcess()
        case "snapshot_store":
            return storeJSON()
        case let other:
            throw ReplayError("unknown op \(other ?? "nil")")
        }
        return .null
    }

    private func performOffMainThread(_ inner: JSONValue) throws -> JSONValue {
        switch inner["op"]?.string {
        case "tag_placement":
            let placement = inner["placement"]?.string
            return .string(runOnNewThread { ABAssignment.tagPlacement(placement) })
        case "try_get_current":
            return Self.tryGetCurrentJSON(runOnNewThread { ABAssignment.currentIfDecided })
        case "is_valid_config":
            let json = inner["json"]?.string ?? ""
            return runOnNewThread { Self.validationJSON(json) }
        case let other:
            throw ReplayError("off_main_thread op \(other ?? "nil") is neither replayed nor excluded")
        }
    }

    private func initialize(_ step: JSONValue) -> JSONValue {
        let appId = step["app_id"]?.string ?? ""
        let apiKey = step["api_key"]?.string ?? ""
        let options: ABAssignment.Options
        if let customDomain = step["custom_domain"]?.string {
            do {
                options = try ABAssignment.Options(appId: appId, apiKey: apiKey, customDomain: customDomain)
            } catch {
                return .object(["threw": .string(String(describing: error))])
            }
        } else {
            options = ABAssignment.Options(appId: appId, apiKey: apiKey)
        }
        ABAssignment.initialize(options)
        return .object(["threw": .null])
    }

    private func respond(_ step: JSONValue) throws {
        let request = try require(transport.pending.first, "a pending request")
        if let status = step["status"]?.int64 {
            request.answer(Int(status))
        } else if step["timeout"]?.boolValue == true {
            request.finish(.timedOut)
        } else {
            request.finish(.error(try require(step["error"]?.string, "respond outcome")))
        }
    }

    private func storeJSON() -> JSONValue {
        var fields = JSONObject()
        for (key, value) in store.values.sorted(by: { TextRules.ordinalLess($0.key, $1.key) }) {
            fields.add(.string(value), forKey: key)
        }
        return .object(fields)
    }

    private func require<Value>(_ value: Value?, _ what: String) throws -> Value {
        guard let value else {
            throw ReplayError("missing \(what)")
        }
        return value
    }

    private static func eventJSON(_ event: (name: String, payload: EventPayload, extraListeners: [String])) -> JSONValue
    {
        var payload = JSONObject()
        for entry in event.payload.entries {
            payload.add(typedJSON(entry.value), forKey: entry.key)
        }
        return .object([
            "name": .string(event.name), "payload": .object(payload),
            "extra_listeners": .array(event.extraListeners.map(JSONValue.string)),
        ])
    }

    private static func typedJSON(_ value: ABAssignment.EventValue) -> JSONValue {
        switch value {
        case .string(let text):
            return .object(["type": .string("string"), "value": .string(text)])
        case .bool(let flag):
            return .object(["type": .string("bool"), "value": .bool(flag)])
        case .integer(let number):
            return .object(["type": .string("long"), "value": .number(JSONNumber(number))])
        case .double(let number):
            return .object(["type": .string("double"), "value": .number(JSONNumber(number))])
        }
    }

    private static func requestJSON(_ request: FakeRequest) -> JSONValue {
        .object(["url": .string(request.url), "api_key": .string(request.apiKey), "body": .string(request.body)])
    }

    private static func logJSON(_ line: (level: AssignmentLog.Level, text: String)) -> JSONValue? {
        switch line.level {
        case .info:
            return nil
        case .warning:
            return .object(["level": .string("warning"), "text": .string(line.text)])
        case .error:
            return .object(["level": .string("error"), "text": .string(line.text)])
        }
    }

    /// Unity logs the .NET exception's first line after the text; iOS logs "<Swift type name>: <message>".
    private static func expectedLogJSON(_ line: JSONValue) -> JSONValue {
        var text = line["text"]?.string ?? ""
        if let exception = line["exception"]?.string {
            text += exception.hasPrefix("System.") ? String(exception.dropFirst("System.".count)) : exception
        }
        return .object(["level": line["level"] ?? .null, "text": .string(text)])
    }

    private static func assignmentJSON(_ assignment: ABAssignment.Assignment) -> JSONValue {
        .object([
            "group": .string(assignment.group.label),
            "label": .string(assignment.label),
            "run_metica": .bool(assignment.runMetica),
            "enabled": .bool(assignment.enabled),
            "experiment_id": .string(assignment.experimentId),
            "metica_percentage_basis_points": .number(JSONNumber(Int64(assignment.meticaPercentageBasisPoints))),
            "bucket": .number(JSONNumber(Int64(assignment.bucket))),
            "user_id": .string(assignment.userId),
            "session_id": .string(assignment.sessionId),
            "config_source": .string(assignment.configSource.rawValue),
            "is_new_assignment": .bool(assignment.isNewAssignment),
        ])
    }

    private static func tryGetCurrentJSON(_ assignment: ABAssignment.Assignment?) -> JSONValue {
        .object(["found": .bool(assignment != nil), "current": assignment.map(assignmentJSON) ?? .null])
    }

    private nonisolated static func validationJSON(_ json: String) -> JSONValue {
        do {
            try ABAssignment.validateConfig(json)
            return .object(["valid": .bool(true), "error": .null])
        } catch {
            return .object(["valid": .bool(false), "error": .string(String(describing: error))])
        }
    }

    private static func consentStatus(_ text: String?) throws -> ABAssignment.ConsentStatus {
        switch text {
        case "unknown": return .unknown
        case "granted": return .granted
        case "denied": return .denied
        default: throw ReplayError("unknown consent status \(text ?? "nil")")
        }
    }

    private static func mode(_ text: String?) throws -> ABAssignment.Mode {
        switch text {
        case "automatic": return .automatic
        case "client_managed": return .clientManaged
        default: throw ReplayError("unknown mode \(text ?? "nil")")
        }
    }

    private static func group(_ text: String?) -> ABAssignment.Group? {
        switch text {
        case "metica": return .metica
        case "baseline": return .baseline
        case "unassigned": return .unassigned
        default: return nil
        }
    }

    private static func remoteConfigStatus(_ text: String?) throws -> ABAssignment.RemoteConfigStatus {
        switch text {
        case "success": return .success
        case "fetch_failed": return .fetchFailed
        case "activation_failed": return .activationFailed
        default: throw ReplayError("unknown remote config status \(text ?? "nil")")
        }
    }

    private static func adsInitStage(_ text: String?) throws -> ABAssignment.AdsInitStage {
        switch text {
        case "started": return .started
        case "succeeded": return .succeeded
        case "failed": return .failed
        case "skipped_low_memory": return .skippedLowMemory
        default: throw ReplayError("unknown ads init stage \(text ?? "nil")")
        }
    }
}

/// Binds each `<user-N>`, `<session-N>` and `<event-N>` placeholder to the first real value met in its position and
/// requires every later occurrence to be the same value, and different placeholders to be different values.
struct PlaceholderMap {
    private static let placeholder = try? NSRegularExpression(pattern: "<(user|session|event)-[0-9]+>")
    private static let hex32 = "([0-9a-f]{32})"
    private static let guidD = "([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})"

    private var valueByPlaceholder: [String: String] = [:]
    private var placeholderByValue: [String: String] = [:]

    mutating func compare(_ expected: JSONValue, _ actual: JSONValue, at path: String, into mismatches: inout [String])
    {
        switch (expected, actual) {
        case (.null, .null):
            return
        case (.bool(let lhs), .bool(let rhs)) where lhs == rhs:
            return
        case (.number(let lhs), .number(let rhs)) where Self.sameNumber(lhs, rhs):
            return
        case (.string(let lhs), .string(let rhs)):
            if !matches(expected: lhs, actual: rhs) {
                mismatches.append("\(path): expected \(JSON.write(expected)) got \(JSON.write(actual))")
            }
        case (.array(let lhs), .array(let rhs)) where lhs.count == rhs.count:
            for (index, pair) in zip(lhs, rhs).enumerated() {
                compare(pair.0, pair.1, at: "\(path)[\(index)]", into: &mismatches)
            }
        case (.object(let lhs), .object(let rhs))
        where lhs.entries.map(\.key).elementsEqual(rhs.entries.map(\.key), by: TextRules.ordinalEquals):
            for (left, right) in zip(lhs.entries, rhs.entries) {
                compare(left.value, right.value, at: "\(path).\(left.key)", into: &mismatches)
            }
        default:
            mismatches.append("\(path): expected \(JSON.write(expected)) got \(JSON.write(actual))")
        }
    }

    private static func sameNumber(_ lhs: JSONNumber, _ rhs: JSONNumber) -> Bool {
        switch (try? lhs.toLongOrDouble(), try? rhs.toLongOrDouble()) {
        case (.integer(let left), .integer(let right)):
            return left == right
        case (.double(let left), .double(let right)):
            return left.bitPattern == right.bitPattern
        default:
            return false
        }
    }

    private mutating func matches(expected: String, actual: String) -> Bool {
        guard let regex = Self.placeholder else {
            return false
        }
        let expectedText = expected as NSString
        let found = regex.matches(in: expected, range: NSRange(location: 0, length: expectedText.length))
        if found.isEmpty {
            return TextRules.ordinalEquals(expected, actual)
        }
        var pattern = "\\A"
        var unbound: [String] = []
        var cursor = 0
        for match in found {
            pattern += NSRegularExpression.escapedPattern(
                for: expectedText.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            let name = expectedText.substring(with: match.range)
            if let value = valueByPlaceholder[name] {
                pattern += NSRegularExpression.escapedPattern(for: value)
            } else {
                pattern += name.hasPrefix("<event-") ? Self.guidD : Self.hex32
                unbound.append(name)
            }
            cursor = match.range.location + match.range.length
        }
        pattern += NSRegularExpression.escapedPattern(for: expectedText.substring(from: cursor)) + "\\z"
        let actualText = actual as NSString
        guard let full = try? NSRegularExpression(pattern: pattern),
            let match = full.firstMatch(in: actual, range: NSRange(location: 0, length: actualText.length))
        else {
            return false
        }
        for (index, name) in unbound.enumerated() {
            let value = actualText.substring(with: match.range(at: index + 1))
            if let bound = valueByPlaceholder[name], bound != value {
                return false
            }
            if let owner = placeholderByValue[value], owner != name {
                return false
            }
            valueByPlaceholder[name] = value
            placeholderByValue[value] = name
        }
        return true
    }
}

extension JSONValue {
    var arrayValue: [JSONValue]? {
        guard case .array(let items) = self else {
            return nil
        }
        return items
    }

    var objectValue: JSONObject? {
        guard case .object(let fields) = self else {
            return nil
        }
        return fields
    }

    var boolValue: Bool? {
        guard case .bool(let flag) = self else {
            return nil
        }
        return flag
    }

    var doubleValue: Double? {
        guard case .number(let number) = self else {
            return nil
        }
        switch try? number.toLongOrDouble() {
        case .integer(let value):
            return Double(value)
        case .double(let value):
            return value
        default:
            return nil
        }
    }
}
