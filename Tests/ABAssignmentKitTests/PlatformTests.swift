import Foundation
import Testing
import UIKit

@testable import ABAssignmentKit

func withDefaultsSuite<Result>(_ body: (UserDefaults) throws -> Result) throws -> Result {
    let name = "com.metica.abassignment.tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    return try body(defaults)
}

/// `UserDefaultsStore` over a dedicated suite.
@MainActor
@Suite struct UserDefaultsStoreTests {
    @Test func storesReadsAndDeletesStrings() throws {
        try withDefaultsSuite { defaults in
            let store = UserDefaultsStore(defaults: defaults)
            #expect(store.string(forKey: "k") == nil)
            store.set("v\u{0}\u{2028}😀", forKey: "k")
            store.save()
            #expect(store.string(forKey: "k") == "v\u{0}\u{2028}😀")
            #expect(UserDefaultsStore(defaults: defaults).string(forKey: "k") == "v\u{0}\u{2028}😀")
            store.delete(forKey: "k")
            #expect(store.string(forKey: "k") == nil)
            store.delete(forKey: "missing")
        }
    }

    @Test func writesLandInTheGivenSuiteOnly() throws {
        try withDefaultsSuite { defaults in
            UserDefaultsStore(defaults: defaults).set("v", forKey: "metica_assignment_test_key")
            #expect(defaults.string(forKey: "metica_assignment_test_key") == "v")
            #expect(UserDefaults.standard.object(forKey: "metica_assignment_test_key") == nil)
        }
    }
}

/// The app version the production engine reads.
@Suite struct AppVersionTests {
    private static func bundle(infoPlist: [String: String]) throws -> Bundle {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString + ".bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
        try data.write(to: directory.appendingPathComponent("Info.plist"))
        return try #require(Bundle(url: directory))
    }

    @Test func readsTheShortVersionStringNotTheBuildNumber() throws {
        let bundle = try Self.bundle(infoPlist: ["CFBundleShortVersionString": "3.4.5", "CFBundleVersion": "678"])
        #expect(ABAssignment.appVersion(of: bundle) == "3.4.5")
    }

    @Test func isNilWithoutAShortVersionString() throws {
        let bundle = try Self.bundle(infoPlist: ["CFBundleVersion": "678"])
        #expect(ABAssignment.appVersion(of: bundle) == nil)
    }
}

final class StubURLProtocol: URLProtocol {
    enum Outcome: Sendable {
        case status(Int)
        case failure(URLError.Code)
    }

    struct Received: Sendable {
        let url: String
        let method: String?
        let headers: [String: String]
        let body: Data
    }

    static let outcome = Locked<Outcome>(.status(202))
    static let received = Locked<[Received]>([])

    override static func canInit(with request: URLRequest) -> Bool { true }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.received.update {
            $0.append(
                Received(
                    url: request.url?.absoluteString ?? "", method: request.httpMethod,
                    headers: request.allHTTPHeaderFields ?? [:], body: Self.body(of: request)))
        }
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        switch Self.outcome.get() {
        case .status(let status):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)
            if let response {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            }
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        }
    }

    override func stopLoading() {}

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return Data()
        }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 {
                break
            }
            data.append(buffer, count: read)
        }
        return data
    }
}

/// `URLSessionIngestTransport` against a `URLProtocol` stub.
@Suite(.serialized)
struct URLSessionIngestTransportTests {
    private static let url = URL(
        string: "https://api-global-gateway.prod-eu.metica.com/ingest/v1/events?appId=a&userId=u&platform=ios")

    private func post(_ outcome: StubURLProtocol.Outcome) async throws -> (IngestResponse, Bool) {
        StubURLProtocol.outcome.set(outcome)
        StubURLProtocol.received.set([])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let transport = URLSessionIngestTransport(configuration: configuration)
        let url = try #require(Self.url)
        return await withCheckedContinuation { continuation in
            transport.post(url: url, apiKey: "test-api-key", body: Data("{\"events\":[]}".utf8)) { response in
                continuation.resume(returning: (response, Thread.isMainThread))
            }
        }
    }

    @Test func postsTheBodyWithTheApiKeyHeader() async throws {
        _ = try await post(.status(202))
        let received = try #require(StubURLProtocol.received.get().first)
        #expect(received.url == Self.url?.absoluteString)
        #expect(received.method == "POST")
        #expect(received.headers["Content-Type"] == "application/json")
        #expect(received.headers["X-API-KEY"] == "test-api-key")
        #expect(String(decoding: received.body, as: UTF8.self) == "{\"events\":[]}")
    }

    @Test(arguments: [202, 401, 500])
    func statusIsPassedThroughOnTheMainThread(status: Int) async throws {
        let (response, onMain) = try await post(.status(status))
        #expect(response == .status(status))
        #expect(onMain)
    }

    @Test func timeoutMapsToTimedOut() async throws {
        let (response, onMain) = try await post(.failure(.timedOut))
        #expect(response == .timedOut)
        #expect(onMain)
    }

    @Test func connectionErrorMapsToError() async throws {
        let (response, onMain) = try await post(.failure(.cannotConnectToHost))
        guard case .error(let text) = response else {
            Issue.record("expected an error, got \(response)")
            return
        }
        #expect(!text.isEmpty)
        #expect(onMain)
    }

    @Test func requestsTimeOutAfterTwentySeconds() {
        let configuration = URLSessionConfiguration.ephemeral
        _ = URLSessionIngestTransport(configuration: configuration)
        #expect(configuration.timeoutIntervalForRequest == 20)
        #expect(configuration.timeoutIntervalForResource == 20)
    }
}

/// `AssignmentDriver`: lifecycle notifications and the 250 ms timer.
@MainActor
@Suite
struct AssignmentDriverTests {
    @MainActor
    final class Counts {
        var ticks = 0
        var paused = 0
        var resumed = 0
    }

    private func makeDriver(_ counts: Counts, isActive: Bool, _ center: NotificationCenter = NotificationCenter())
        -> AssignmentDriver
    {
        AssignmentDriver(
            isActive: isActive, notificationCenter: center, onTick: { counts.ticks += 1 },
            onPaused: { counts.paused += 1 }, onResumed: { counts.resumed += 1 })
    }

    private func waitForTicks(_ counts: Counts, atLeast ticks: Int) async throws {
        let start = DispatchTime.now().uptimeNanoseconds
        while counts.ticks < ticks, DispatchTime.now().uptimeNanoseconds - start < 30_000_000_000 {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    @Test func lifecycleNotificationsCallPausedAndResumed() {
        let counts = Counts()
        let center = NotificationCenter()
        let driver = makeDriver(counts, isActive: false, center)
        #expect((counts.paused, counts.resumed) == (0, 0))
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        #expect((counts.paused, counts.resumed) == (0, 1))
        center.post(name: UIApplication.willResignActiveNotification, object: nil)
        #expect((counts.paused, counts.resumed) == (1, 1))
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        #expect((counts.paused, counts.resumed) == (1, 2))
        withExtendedLifetime(driver) {}
    }

    @Test func aDriverCreatedWhileActiveReportsTheForegroundAtOnce() {
        let counts = Counts()
        let center = NotificationCenter()
        let driver = makeDriver(counts, isActive: true, center)
        #expect((counts.paused, counts.resumed) == (0, 1))
        center.post(name: UIApplication.willResignActiveNotification, object: nil)
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        #expect((counts.paused, counts.resumed) == (1, 2))
        withExtendedLifetime(driver) {}
    }

    @Test func timerTicksOnTheMainThread() async throws {
        let counts = Counts()
        let driver = makeDriver(counts, isActive: true)
        let start = DispatchTime.now().uptimeNanoseconds
        try await waitForTicks(counts, atLeast: 3)
        let elapsedNanoseconds = DispatchTime.now().uptimeNanoseconds - start
        #expect(counts.ticks >= 3)
        #expect(elapsedNanoseconds >= 700_000_000, "3 ticks of 250 ms minus 50 ms leeway")
        withExtendedLifetime(driver) {}
    }

    @Test func aDriverStartedInTheBackgroundTicksOnlyOnceTheAppIsActive() async throws {
        let counts = Counts()
        let center = NotificationCenter()
        let driver = makeDriver(counts, isActive: false, center)
        try await Task.sleep(nanoseconds: 600_000_000)
        #expect(counts.ticks == 0)
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await waitForTicks(counts, atLeast: 1)
        #expect(counts.ticks >= 1)
        withExtendedLifetime(driver) {}
    }

    @Test func tickingStopsWhileTheAppIsNotActive() async throws {
        let counts = Counts()
        let center = NotificationCenter()
        let driver = makeDriver(counts, isActive: true, center)
        try await waitForTicks(counts, atLeast: 1)
        center.post(name: UIApplication.willResignActiveNotification, object: nil)
        let ticksWhenResigned = counts.ticks
        try await Task.sleep(nanoseconds: 600_000_000)
        #expect(ticksWhenResigned >= 1)
        #expect(counts.ticks == ticksWhenResigned)
        withExtendedLifetime(driver) {}
    }

    @Test func aReleasedDriverStopsTicking() async throws {
        let counts = Counts()
        _ = makeDriver(counts, isActive: true)
        try await Task.sleep(nanoseconds: 600_000_000)
        #expect(counts.ticks == 0)
    }
}
