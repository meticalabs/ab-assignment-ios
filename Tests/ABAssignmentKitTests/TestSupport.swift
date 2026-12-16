import Foundation
import Testing

@testable import ABAssignmentKit

/// Every test that uses the process-wide engine or the log handler runs inside this suite, one at a time.
@Suite(.serialized) struct SharedEngineSuite {}

struct InvalidOperationException: Error, CustomStringConvertible {
    let description: String
}

@MainActor
final class FakeStore: KeyValueStore {
    var values: [String: String] = [:]
    var failKey: String?

    func string(forKey key: String) throws -> String? {
        if key == failKey {
            throw InvalidOperationException(description: "storage failure")
        }
        return values[key]
    }

    func set(_ value: String, forKey key: String) {
        values[key] = value
    }

    func delete(forKey key: String) {
        values[key] = nil
    }

    func save() {}
}

@MainActor
final class FakeClock: AssignmentClock {
    private(set) var utcMilliseconds: Int64
    private(set) var elapsedMilliseconds: Int64 = 0

    init(utc: String) {
        utcMilliseconds = Self.milliseconds(utc)
    }

    var utcNow: Date { Date(timeIntervalSince1970: Double(utcMilliseconds) / 1000) }

    func setUtc(_ utc: String) {
        utcMilliseconds = Self.milliseconds(utc)
    }

    func advance(milliseconds: Int64) {
        utcMilliseconds += milliseconds
        elapsedMilliseconds += milliseconds
    }

    func advance(seconds: Int64) {
        advance(milliseconds: seconds * 1000)
    }

    func advance(minutes: Int64) {
        advance(seconds: minutes * 60)
    }

    func advance(hours: Int64) {
        advance(minutes: hours * 60)
    }

    func advance(days: Int64) {
        advance(hours: days * 24)
    }

    private static func milliseconds(_ utc: String) -> Int64 {
        guard let date = ISO8601DateFormatter().date(from: utc) else {
            preconditionFailure("not an ISO 8601 UTC time: " + utc)
        }
        return Int64(date.timeIntervalSince1970) * 1000
    }
}

@MainActor
final class FakeRequest {
    let url: String
    let apiKey: String
    let body: String
    private let complete: @MainActor (IngestResponse) -> Void
    private(set) var isFinished = false

    init(url: String, apiKey: String, body: String, complete: @escaping @MainActor (IngestResponse) -> Void) {
        self.url = url
        self.apiKey = apiKey
        self.body = body
        self.complete = complete
    }

    var events: [JSONValue] {
        guard case .object(let root) = try? JSON.parse(body), case .array(let events) = root["events"] else {
            Issue.record("request body has no events array: \(body)")
            return []
        }
        return events
    }

    func answer(_ status: Int) {
        finish(.status(status))
    }

    func fail(timedOut: Bool = false) {
        finish(timedOut ? .timedOut : .error("network down"))
    }

    func finish(_ response: IngestResponse) {
        precondition(!isFinished, "a request is answered once")
        isFinished = true
        complete(response)
    }

    func drop() {
        isFinished = true
    }
}

@MainActor
final class FakeTransport: IngestTransport {
    var requests: [FakeRequest] = []
    var autoStatus: Int? = 202

    var last: FakeRequest {
        guard let last = requests.last else {
            preconditionFailure("no request was sent")
        }
        return last
    }

    var pending: [FakeRequest] { requests.filter { !$0.isFinished } }

    var allEvents: [JSONValue] { requests.flatMap(\.events) }

    nonisolated func post(
        url: URL, apiKey: String, body: Data, completion: @escaping @MainActor @Sendable (IngestResponse) -> Void
    ) {
        MainActor.assumeIsolated {
            let request = FakeRequest(
                url: url.absoluteString, apiKey: apiKey, body: String(decoding: body, as: UTF8.self),
                complete: completion)
            requests.append(request)
            if let autoStatus {
                request.answer(autoStatus)
            }
        }
    }
}

final class LogCapture: Sendable {
    private let lines = Locked<[(level: AssignmentLog.Level, text: String)]>([])

    func install() {
        AssignmentLog.handler.set { [self] level, text in lines.update { $0.append((level: level, text: text)) } }
    }

    var all: [(level: AssignmentLog.Level, text: String)] { lines.get() }
    var errors: [String] { all.filter { $0.level == .error }.map(\.text) }
    var warnings: [String] { all.filter { $0.level == .warning }.map(\.text) }

    func clear() {
        lines.set([])
    }
}

struct LoggedEvent {
    let name: String
    let payload: [String: ABAssignment.EventValue]
}

@MainActor
final class ListenerCapture {
    var sent: [LoggedEvent] = []

    func record(_ name: String, _ payload: [String: ABAssignment.EventValue]) {
        sent.append(LoggedEvent(name: name, payload: payload))
    }

    func named(_ name: String) -> [LoggedEvent] {
        sent.filter { $0.name == name }
    }
}

/// Fake storage, clock, listener, transport and captured logs. Each `startSession` is a new cold start over the same
/// storage; the first read of `current` decides the group.
@MainActor
final class Harness {
    static let experimentA = "studio_mygame-20261016-50"
    static let experimentB = "studio_mygame-20261020-90"
    static let start = "2026-10-16T10:00:00Z"
    static let appId = "testApp"
    static let apiKey = "test-api-key"
    static let version = "1.0.36"
    static let prodEvents = "https://api-global-gateway.prod-eu.metica.com/ingest/v1/events"
    static let relayEvents = "https://relay.prod-eu.metica.com/ingest/v1/events"

    var store = FakeStore()
    let clock = FakeClock(utc: start)
    let sink = ListenerCapture()
    let transport = FakeTransport()
    var platform: String? = "android"
    var appVersion: String? = version
    let logs = LogCapture()

    init() {
        logs.install()
    }

    var errors: [String] { logs.errors }
    var warnings: [String] { logs.warnings }

    static func config(_ experimentId: String, _ percentage: String, _ enabled: Bool) -> String {
        "{\"experiment_id\":\"" + experimentId + "\",\"metica_percentage\":" + percentage + ",\"enabled\":"
            + (enabled ? "true" : "false") + "}"
    }

    static func rampConfig(
        _ experimentId: String, _ percentage: String, _ bucketingExperimentId: String, enabled: Bool = true
    ) -> String {
        var enabledText = "false"
        if enabled {
            enabledText = "true"
        }
        return "{\"experiment_id\":\"" + experimentId + "\",\"metica_percentage\":" + percentage
            + ",\"enabled\":" + enabledText + ",\"bucketing_experiment_id\":\"" + bucketingExperimentId + "\"}"
    }

    static func configA(enabled: Bool = true) -> String {
        config(experimentA, "50", enabled)
    }

    static func configB(enabled: Bool = true) -> String {
        config(experimentB, "90", enabled)
    }

    /// A new process over the same storage, not initialized and without the listener.
    func newBareProcess() {
        ABAssignment.resetForTests(
            store: store, clock: clock, transport: transport, platform: platform, appVersion: appVersion)
    }

    /// A new process over the same storage, initialized with the listener subscribed. Nothing is decided yet.
    func newProcess() {
        newBareProcess()
        subscribeSink()
        ABAssignment.initialize(ABAssignment.Options(appId: Self.appId, apiKey: Self.apiKey))
    }

    func subscribeSink() {
        ABAssignment.addEventListener { [sink] name, payload in sink.record(name, payload) }
    }

    /// A new cold start: new process, optionally a valid value reported before the group is needed, then the first
    /// read of `current` decides the group.
    @discardableResult
    func startSession(_ remoteBeforeNeed: String? = nil) -> ABAssignment.Assignment {
        newProcess()
        if let remoteBeforeNeed {
            ABAssignment.reportRemoteConfig(.success, value: remoteBeforeNeed, error: nil)
        }
        return ABAssignment.current
    }

    /// Writes a remote value to the cache, as if a previous session had received it.
    func cacheConfig(_ json: String) {
        store.values[AssignmentEngine.configKey] = JSON.write(
            .object(["value": .string(json), "received_at_utc": .string("2026-10-15T00:00:00Z")]))
    }

    @discardableResult
    func startSessionCached(_ json: String) -> ABAssignment.Assignment {
        cacheConfig(json)
        return startSession()
    }

    func setUserId(_ userId: String) {
        store.values[AssignmentEngine.userIdKey] = userId
    }

    static func findUserId(_ experimentId: String, _ basisPoints: Int, _ wanted: ABAssignment.Group) -> String {
        for index in 0..<100_000 {
            let userId = "user-" + String(index)
            let bucket = Bucketing.bucket(bucketingExperimentId: experimentId, userId: userId)
            if Bucketing.group(bucket: bucket, meticaPercentageBasisPoints: basisPoints) == wanted {
                return userId
            }
        }
        preconditionFailure("no user id found")
    }

    static func findRampUserId(_ at50: ABAssignment.Group, _ at90: ABAssignment.Group) -> String {
        for index in 0..<100_000 {
            let userId = "user-" + String(index)
            let bucket = Bucketing.bucket(bucketingExperimentId: experimentA, userId: userId)
            if Bucketing.group(bucket: bucket, meticaPercentageBasisPoints: 5000) == at50
                && Bucketing.group(bucket: bucket, meticaPercentageBasisPoints: 9000) == at90
            {
                return userId
            }
        }
        preconditionFailure("no user id found")
    }

    func assignments() -> [LoggedEvent] { sink.named(AssignmentEngine.assignmentEvent) }
    func configFetches() -> [LoggedEvent] { sink.named(AssignmentEngine.configFetchEvent) }
    func adsInits() -> [LoggedEvent] { sink.named(AssignmentEngine.adsInitEvent) }
    func mappings() -> [LoggedEvent] { sink.named(AssignmentEngine.customIdMappingEvent) }

    func sentNamed(_ name: String) -> [JSONValue] {
        transport.allEvents.filter { $0["eventType"]?.string == name }
    }

    func storedQueue() -> [JSONValue] {
        guard let stored = store.values[EventQueue.storeKey] else {
            return []
        }
        guard case .array(let items) = try? JSON.parse(stored) else {
            Issue.record("stored queue is not a JSON array: \(stored)")
            return []
        }
        return items
    }

    func tick() {
        ABAssignment.engine.tick()
    }

    func resume() {
        ABAssignment.engine.onApplicationResumed()
    }

    func pause() {
        ABAssignment.engine.onApplicationPaused()
    }

    func flush() {
        ABAssignment.engine.flushEvents()
    }
}

extension JSONValue {
    subscript(key: String) -> JSONValue? {
        guard case .object(let fields) = self else {
            return nil
        }
        return fields[key]
    }

    var string: String? {
        guard case .string(let text) = self else {
            return nil
        }
        return text
    }

    var int64: Int64? {
        guard case .number(let number) = self, case .integer(let value) = try? number.toLongOrDouble() else {
            return nil
        }
        return value
    }

    var keys: [String] {
        guard case .object(let fields) = self else {
            return []
        }
        return fields.entries.map(\.key)
    }
}

/// Runs `body` on a new thread and waits for it, as the Unity tests do with `new Thread(...).Join()`.
func runOnNewThread<Result: Sendable>(_ body: @escaping @Sendable () -> Result) -> Result {
    let result = Locked<Result?>(nil)
    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
        result.set(body())
        done.signal()
    }
    thread.start()
    done.wait()
    guard let value = result.get() else {
        preconditionFailure("the thread produced no result")
    }
    return value
}
