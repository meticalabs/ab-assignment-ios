import Foundation

@MainActor
final class IngestSender {
    static let productionBaseURL = "https://api-global-gateway.prod-eu.metica.com"
    static let relayBaseURL = "https://relay.prod-eu.metica.com"
    static let maxBatchSize = 10
    static let maxBackoffMs: Int64 = 300_000

    // Two, as in the SDK, so one bad request on a working path does not move the route.
    private static let unreachableSendsBeforeSwitch = 2

    private struct Host {
        let id: String
        let baseURL: String
    }

    private struct Destination {
        let appId: String
        let apiKey: String
        let platform: String?
        let hosts: [Host]
    }

    private let queue: EventQueue
    private let clock: AssignmentClock
    private let transport: IngestTransport
    private let jitter: () -> Double
    private let consentStatus: () -> String

    private var destination: Destination?
    private var hostIndex = 0
    private var unreachableSends = 0
    private var inFlight = false
    private var failedSends = 0
    private var nextAttemptMs: Int64 = 0

    init(
        queue: EventQueue, clock: AssignmentClock, transport: IngestTransport, jitter: @escaping () -> Double,
        consentStatus: @escaping () -> String
    ) {
        self.queue = queue
        self.clock = clock
        self.transport = transport
        self.jitter = jitter
        self.consentStatus = consentStatus
    }

    var isConfigured: Bool { destination != nil }

    func configure(appId: String, apiKey: String, baseURL: String, platform: String?) {
        destination = Destination(appId: appId, apiKey: apiKey, platform: platform, hosts: Self.hosts(for: baseURL))
        hostIndex = 0
        if platform == nil {
            AssignmentLog.warning(
                "Events are not sent from this platform (only Android and iOS); they are logged and discarded.")
        }
    }

    func trySend() {
        guard let destination, !inFlight, queue.count > 0, clock.elapsedMilliseconds >= nextAttemptMs else {
            return
        }
        let batch = queue.peekBatch(max: Self.maxBatchSize)
        let ids = batch.map(\.eventId)
        let body = Self.buildBody(
            batch, appId: destination.appId, platform: destination.platform, consentStatus: consentStatus())
        // Event names only: log lines are public, and the URL and body carry the user id and custom ids.
        let summary = String(batch.count) + " event(s): " + batch.map(\.name).joined(separator: ", ")
        guard let platform = destination.platform else {
            AssignmentLog.info("Not sent on this platform: " + summary)
            queue.remove(eventIds: ids)
            trySend()
            return
        }
        let host = destination.hosts[hostIndex]
        let url = Self.url(host: host, appId: destination.appId, userId: batch[0].userId, platform: platform)
        #if DEBUG
            AssignmentLog.info("POST " + host.baseURL + "/ingest/v1/events, " + summary)
        #endif
        inFlight = true
        transport.post(url: url, apiKey: destination.apiKey, body: Data(body.utf8)) { [weak self] response in
            self?.onResponse(host: host, eventIds: ids, response: response)
        }
    }

    func sendNow() {
        nextAttemptMs = 0
        trySend()
    }

    static func isPermanentFailure(_ status: Int) -> Bool {
        status >= 400 && status <= 499 && status != 408 && status != 429
    }

    static func backoffMs(failedSends: Int, jitter: Double) -> Int64 {
        let exponential = 1000.0 * pow(2, Double(min(failedSends, 30)))
        return Int64(min(exponential, Double(maxBackoffMs)) * jitter)
    }

    static func buildBody(_ batch: [QueuedEvent], appId: String, platform: String?, consentStatus: String) -> String {
        let events = batch.map { event -> JSONValue in
            var payload = event.payload
            payload.set(.string(consentStatus), forKey: "consent_status")
            var item: JSONObject = [
                "eventType": .string(event.name),
                "eventId": .string(event.eventId),
                "appId": .string(appId),
                "eventTime": .number(JSONNumber(event.eventTimeMs)),
                "userId": .string(event.userId),
                "platform": platform.map { .string($0) } ?? .null,
            ]
            if let appVersion = event.appVersion {
                item.add(.string(appVersion), forKey: "appVersion")
            }
            item.add(.object(payload), forKey: "customPayload")
            return .object(item)
        }
        return JSON.write(.object(["events": .array(events)]), escaping: .newtonsoft)
    }

    private func onResponse(host: Host, eventIds: [String], response: IngestResponse) {
        inFlight = false
        var status = 0
        let reason: String
        switch response {
        case .status(let answered):
            status = answered
            reason = "HTTP " + String(answered)
            onAnswered(host: host, status: answered)
        case .timedOut:
            reason = "Request timeout"
            // A timeout counts as a stall and moves to the next host at once.
            switchHost(from: host, reason: "stalled")
        case .error(let text):
            reason = text
            onUnreachable(host: host)
        }

        if status >= 200 && status < 300 {
            queue.remove(eventIds: eventIds)
            failedSends = 0
            nextAttemptMs = 0
            AssignmentLog.info(
                "Sent " + String(eventIds.count) + " event(s) to Metica (HTTP " + String(status) + ", route " + host.id
                    + ").")
            trySend()
            return
        }
        if Self.isPermanentFailure(status) {
            queue.remove(eventIds: eventIds)
            failedSends = 0
            nextAttemptMs = 0
            AssignmentLog.error(
                "Metica ingestion rejected " + String(eventIds.count) + " event(s) with HTTP " + String(status)
                    + "; they were dropped. Check the app id and API key.")
            trySend()
            return
        }
        failedSends += 1
        let delay = Self.backoffMs(failedSends: failedSends, jitter: jitter())
        nextAttemptMs = clock.elapsedMilliseconds + delay
        // Info, not Warning: offline players retry for a long time, and games may report warnings as errors.
        AssignmentLog.info(
            "Sending " + String(eventIds.count) + " event(s) failed (" + reason + "); retrying in " + String(delay)
                + " ms.")
    }

    // A 5xx from the relay counts as unreachable because the relay answers 502 when its own call to the backend fails.
    private func onAnswered(host: Host, status: Int) {
        if hostIndex != 0 && status >= 500 && status <= 599 {
            onUnreachable(host: host)
            return
        }
        unreachableSends = 0
    }

    private func onUnreachable(host: Host) {
        unreachableSends += 1
        if unreachableSends >= Self.unreachableSendsBeforeSwitch {
            switchHost(from: host, reason: "unreachable")
        }
    }

    private func switchHost(from host: Host, reason: String) {
        guard let destination, destination.hosts.count > 1 else {
            return
        }
        hostIndex = (hostIndex + 1) % destination.hosts.count
        unreachableSends = 0
        AssignmentLog.info(
            "Ingestion host " + host.id + " " + reason + "; switching to " + destination.hosts[hostIndex].id + ".")
    }

    private static func hosts(for baseURL: String) -> [Host] {
        if TextRules.ordinalEquals(baseURL, productionBaseURL) {
            return [Host(id: "ga", baseURL: productionBaseURL), Host(id: "relay", baseURL: relayBaseURL)]
        }
        return [Host(id: "primary", baseURL: baseURL)]
    }

    private static func url(host: Host, appId: String, userId: String, platform: String) -> URL {
        let text =
            host.baseURL + "/ingest/v1/events?appId=" + TextRules.encodeQueryValue(appId) + "&userId="
            + TextRules.encodeQueryValue(userId) + "&platform=" + platform
        guard let url = URL(string: text) else {
            preconditionFailure("not a valid ingestion URL: " + text)
        }
        return url
    }
}
