import Foundation
import Testing

@testable import ABAssignmentKit

extension SharedEngineSuite {
    /// Delivery to Metica ingestion: request shape, queue, retries, host fallback and listeners.
    @MainActor
    @Suite struct IngestTests {
        private typealias H = Harness

        private static func isLowercaseUUIDv4(_ text: String?) -> Bool {
            guard let text,
                let regex = try? NSRegularExpression(
                    pattern: "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")
            else {
                return false
            }
            return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }

        // MARK: request shape

        @Test func bodyHasOnlyTheMinimalFields() {
            let payload: JSONObject = [
                "experiment_id": .string("studio_mygame-20261016-50"),
                "group": .string("metica"),
                "metica_route": .bool(true),
                "metica_percentage": .number(JSONNumber(50.0)),
                "config_source": .string("remote_this_session"),
                "session_id": .string("18e09451d68345aeacfe1f44cfdbb6e1"),
                "activity_date_utc": .string("2026-10-21"),
                "fetch_latency_ms": .number(JSONNumber(Int64(812))),
                "error": .null,
            ]
            let event = QueuedEvent(
                name: "upliftAssignment", eventId: "134e4d62-421c-437a-975d-b3b5545ddfbe",
                eventTimeMs: 1_792_592_101_176, userId: "6c0f2b0e9d6a4f7f8a0c1d2e3f405162", appVersion: "1.0.36",
                payload: payload)
            let body = IngestSender.buildBody(
                [event], appId: "test-app-id", platform: "android", consentStatus: "granted")
            let golden =
                "{\"events\":[{\"eventType\":\"upliftAssignment\",\"eventId\":\"134e4d62-421c-437a-975d-b3b5545ddfbe\","
                + "\"appId\":\"test-app-id\",\"eventTime\":1792592101176,\"userId\":\"6c0f2b0e9d6a4f7f8a0c1d2e3f405162\","
                + "\"platform\":\"android\",\"appVersion\":\"1.0.36\","
                + "\"customPayload\":{\"experiment_id\":\"studio_mygame-20261016-50\","
                + "\"group\":\"metica\",\"metica_route\":true,\"metica_percentage\":50.0,"
                + "\"config_source\":\"remote_this_session\",\"session_id\":\"18e09451d68345aeacfe1f44cfdbb6e1\","
                + "\"activity_date_utc\":\"2026-10-21\",\"fetch_latency_ms\":812,\"error\":null,"
                + "\"consent_status\":\"granted\"}}]}"
            #expect(body == golden)
        }

        @Test func bodyLeavesOutAnUnknownAppVersion() {
            let event = QueuedEvent(
                name: "upliftConfigFetch", eventId: "134e4d62-421c-437a-975d-b3b5545ddfbe",
                eventTimeMs: 1_792_592_101_176, userId: "u1", appVersion: nil,
                payload: ["fetch_status": .string("timeout")])
            let body = IngestSender.buildBody(
                [event], appId: "test-app-id", platform: "android", consentStatus: "unknown")
            let golden =
                "{\"events\":[{\"eventType\":\"upliftConfigFetch\",\"eventId\":\"134e4d62-421c-437a-975d-b3b5545ddfbe\","
                + "\"appId\":\"test-app-id\",\"eventTime\":1792592101176,\"userId\":\"u1\",\"platform\":\"android\","
                + "\"customPayload\":{\"fetch_status\":\"timeout\",\"consent_status\":\"unknown\"}}]}"
            #expect(body == golden)
        }

        @Test func productionRequestHasTheMinimalUrlAndFields() throws {
            let h = Harness()
            let user = H.findUserId(H.experimentA, 5000, .metica)
            h.setUserId(user)
            let assignment = h.startSessionCached(H.configA())

            #expect(h.transport.requests.count == 1)
            let request = h.transport.last
            #expect(request.url == H.prodEvents + "?appId=testApp&userId=" + user + "&platform=android")
            #expect(request.apiKey == H.apiKey)
            let event = try #require(request.events.first)
            #expect(
                event.keys == [
                    "eventType", "eventId", "appId", "eventTime", "userId", "platform", "appVersion", "customPayload",
                ],
                "no device or SDK version fields")
            #expect(event["eventType"]?.string == "upliftAssignment")
            #expect(event["appVersion"]?.string == H.version)
            #expect(Self.isLowercaseUUIDv4(event["eventId"]?.string))
            #expect(event["appId"]?.string == H.appId)
            #expect(event["eventTime"]?.int64 == 1_792_144_800_000)
            #expect(event["userId"]?.string == assignment.userId)
            #expect(event["userId"]?.string == ABAssignment.userId, "the id the game gives the Metica SDK")
            #expect(event["customPayload"]?["group"]?.string == "metica")
            #expect(event["customPayload"]?["metica_percentage"] == .number(JSONNumber(raw: "50.0")))
            #expect(
                event["customPayload"]?["bucket"]
                    == .number(
                        JSONNumber(raw: String(Bucketing.bucket(bucketingExperimentId: H.experimentA, userId: user)))))
            #expect(event["customPayload"]?["consent_status"]?.string == "unknown")
        }

        @Test func customDomainIsNormalizedAndUsedAsTheOnlyHost() throws {
            let h = Harness()
            h.transport.autoStatus = nil
            h.newBareProcess()
            ABAssignment.initialize(
                try ABAssignment.Options(appId: H.appId, apiKey: H.apiKey, customDomain: " Events.Example.COM/ "))
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            let customEvents = "https://events.example.com/ingest/v1/events"
            #expect(h.transport.last.url.hasPrefix(customEvents + "?appId=testApp&"))
            #expect(h.transport.last.apiKey == H.apiKey)

            h.transport.last.fail(timedOut: true)
            for _ in 0..<3 {
                h.clock.advance(minutes: 10)
                h.tick()
                h.transport.last.fail()
            }
            #expect(h.transport.requests.count == 4)
            #expect(h.transport.requests.allSatisfy { $0.url.hasPrefix(customEvents) }, "a custom domain has no relay")
            #expect(h.errors.isEmpty)
        }

        @Test func customDomainKeepsThePortAndScheme() throws {
            let h = Harness()
            h.newBareProcess()
            ABAssignment.initialize(
                try ABAssignment.Options(appId: H.appId, apiKey: H.apiKey, customDomain: "http://localhost:8080"))
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            #expect(h.transport.last.url.hasPrefix("http://localhost:8080/ingest/v1/events?appId=testApp&"))
            #expect(h.warnings.contains { $0.contains("cleartext http") }, "http is warned about")
        }

        // Unity: IngestTests.ASameAppDomainChangeSendsTheQueuedEventsToTheNewHost
        @Test func aSameAppDomainChangeSendsTheQueuedEventsToTheNewHost() throws {
            let h = Harness()
            h.transport.autoStatus = nil
            h.newBareProcess()
            ABAssignment.initialize(
                try ABAssignment.Options(appId: H.appId, apiKey: H.apiKey, customDomain: "events.example.com"))
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            let eventId = try #require(h.transport.last.events[0]["eventId"]?.string)
            #expect(h.transport.last.url.hasPrefix("https://events.example.com/ingest/v1/events?appId=testApp&"))
            h.transport.last.fail()

            h.transport.requests.removeAll()
            h.newBareProcess()
            ABAssignment.initialize(
                try ABAssignment.Options(appId: H.appId, apiKey: H.apiKey, customDomain: "http://localhost:8080"))
            #expect(h.transport.last.url.hasPrefix("http://localhost:8080/ingest/v1/events?appId=testApp&"))
            #expect(h.transport.last.events[0]["eventId"]?.string == eventId, "the same event, on the new host")
            h.transport.last.fail()

            h.transport.autoStatus = 202
            h.transport.requests.removeAll()
            h.newBareProcess()
            ABAssignment.initialize(ABAssignment.Options(appId: H.appId, apiKey: H.apiKey))
            #expect(h.transport.requests[0].url.hasPrefix(H.prodEvents + "?appId=testApp&"))
            #expect(h.transport.requests[0].events[0]["eventId"]?.string == eventId)
            #expect(h.storedQueue().isEmpty)
            #expect(h.errors.isEmpty)
        }

        @Test func invalidCustomDomainThrowsAndSendsNothingAndACorrectedCallWorks() throws {
            let h = Harness()
            h.newBareProcess()
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            let queued = h.storedQueue().count
            #expect(queued == 1, "logged before initialize")
            h.logs.clear()

            #expect(
                throws: ABAssignment.CustomDomainError(
                    "customDomain must not contain a path, was '/metica': 'https://events.example.com/metica'")
            ) {
                ABAssignment.initialize(
                    try ABAssignment.Options(
                        appId: H.appId, apiKey: H.apiKey, customDomain: "https://events.example.com/metica"))
            }

            h.clock.advance(minutes: 10)
            h.tick()
            h.flush()
            #expect(h.transport.requests.isEmpty, "no fallback to production, nothing sent")
            #expect(h.storedQueue().count == queued, "the queue is unchanged")
            #expect(h.warnings.isEmpty, "not treated as a second initialize")

            ABAssignment.initialize(
                try ABAssignment.Options(appId: H.appId, apiKey: H.apiKey, customDomain: "events.example.com"))
            #expect(h.transport.requests.count == 1)
            #expect(h.transport.last.url.hasPrefix("https://events.example.com/ingest/v1/events?appId=testApp&"))
            #expect(h.storedQueue().isEmpty)
        }

        @Test func eachCustomDomainRejectRuleThrowsFromTheOptions() {
            let cases = [
                ("api customer.com", "customDomain must not contain whitespace"),
                ("api.metica\u{3002}com", "customDomain must be ASCII only"),
                ("ftp://api.customer.com", "customDomain scheme must be https or http"),
                ("https://", "customDomain is not a valid host"),
                ("api_customer.com", "customDomain host contains invalid characters"),
                (".api.customer.com", "customDomain is not a valid host"),
                ("api..customer.com", "customDomain is not a valid host"),
                ("https://user:pass@api.customer.com", "customDomain must not contain credentials"),
                ("https://api.customer.com?env=test", "customDomain must not contain a query string"),
                ("https://api.customer.com#frag", "customDomain must not contain a fragment"),
                ("https://api.customer.com/metica", "customDomain must not contain a path"),
                ("api.customer.com:0", "customDomain port must be between 1 and 65535"),
            ]
            let h = Harness()
            h.newBareProcess()
            for (raw, expected) in cases {
                let error = #expect(throws: ABAssignment.CustomDomainError.self, "raw: '\(raw)'") {
                    try ABAssignment.Options(appId: H.appId, apiKey: H.apiKey, customDomain: raw)
                }
                #expect(error?.description.hasPrefix(expected) == true, "raw: '\(raw)'")
                #expect(error?.description.contains(H.apiKey) == false)
            }
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            #expect(h.transport.requests.isEmpty, "still not initialised, nothing sent")
        }

        @Test func blankCustomDomainUsesProductionWithoutAnError() throws {
            let h = Harness()
            for blank in ["", "   ", "\t\n"] {
                h.transport.requests.removeAll()
                h.newBareProcess()
                ABAssignment.initialize(try ABAssignment.Options(appId: H.appId, apiKey: H.apiKey, customDomain: blank))
                ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
                #expect(h.transport.last.url.hasPrefix(H.prodEvents + "?appId=testApp&"))
            }
            h.transport.requests.removeAll()
            h.newBareProcess()
            ABAssignment.initialize(ABAssignment.Options(appId: H.appId, apiKey: H.apiKey))
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            #expect(h.transport.last.url.hasPrefix(H.prodEvents + "?appId=testApp&"))
            #expect(h.errors.isEmpty)
        }

        @Test func customDomainEqualToProductionKeepsTheRelayAsInTheSdk() throws {
            let h = Harness()
            h.transport.autoStatus = nil
            h.newBareProcess()
            ABAssignment.initialize(
                try ABAssignment.Options(
                    appId: H.appId, apiKey: H.apiKey, customDomain: "api-global-gateway.prod-eu.metica.com"))
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            #expect(h.transport.last.url.hasPrefix(H.prodEvents))
            h.transport.last.fail(timedOut: true)
            h.clock.advance(minutes: 10)
            h.tick()
            #expect(h.transport.last.url.hasPrefix(H.relayEvents))
        }

        @Test func queryValuesAreEncodedLikeTheSdk() {
            #expect(TextRules.encodeQueryValue(" a b*-_.~/\u{E9} ") == "a%20b*-_.%7E%2F%C3%A9")
        }

        // MARK: validation

        @Test func eventNamesMustBeCamelCaseLetters() {
            let payload = EventPayload()
            #expect(
                EventValidation.validationError(eventName: "upliftAssignment", payload: payload, reservedKeys: 1) == nil
            )
            #expect(
                EventValidation.validationError(eventName: "upliftAdsInit", payload: payload, reservedKeys: 1) == nil)
            #expect(
                EventValidation.validationError(eventName: "uplift_assignment", payload: payload, reservedKeys: 1)
                    != nil)
            #expect(
                EventValidation.validationError(eventName: "UpliftAssignment", payload: payload, reservedKeys: 1) != nil
            )
            #expect(EventValidation.validationError(eventName: "uplift2", payload: payload, reservedKeys: 1) != nil)
            #expect(EventValidation.validationError(eventName: "", payload: payload, reservedKeys: 1) != nil)
        }

        @Test func payloadMustBeFiniteAndAtMostOneHundredKeys() {
            let valid: EventPayload = ["s": .string("x"), "b": .bool(true), "l": .integer(1), "d": .double(1.5)]
            #expect(
                EventValidation.validationError(eventName: "upliftAssignment", payload: valid, reservedKeys: 1) == nil)
            let nan: EventPayload = ["d": .double(.nan)]
            #expect(
                EventValidation.validationError(eventName: "upliftAssignment", payload: nan, reservedKeys: 1) != nil)
            var many = EventPayload()
            for index in 0..<99 {
                many.add(.integer(Int64(index)), forKey: "k" + String(index))
            }
            #expect(
                EventValidation.validationError(eventName: "upliftAssignment", payload: many, reservedKeys: 1) == nil,
                "99 + consent_status")
            many.add(.integer(99), forKey: "k99")
            #expect(
                EventValidation.validationError(eventName: "upliftAssignment", payload: many, reservedKeys: 1) != nil)
        }

        @Test func longStringsAreCutToTwoHundredCharactersLikeTheSdk() throws {
            let capped = EventValidation.cap(String(repeating: "a", count: 300))
            #expect(capped.utf16.count == 200)
            #expect(capped == String(repeating: "a", count: 186) + "...[truncated]")
            #expect(EventValidation.cap(String(repeating: "a", count: 200)) == String(repeating: "a", count: 200))

            let h = Harness()
            h.newProcess()
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: String(repeating: "e", count: 250))
            let sent = try #require(h.transport.last.events.first?["customPayload"]?["error"]?.string)
            #expect(sent.utf16.count == 200)
            #expect(h.sink.sent[0].payload["error"] == .string(sent), "the listener gets the same capped value")
        }

        // MARK: queue: ack, retry, drop

        @Test func eventsStayQueuedUntilIngestionAnswers2xx() {
            let h = Harness()
            h.transport.autoStatus = nil
            h.startSessionCached(H.configA())
            #expect(h.transport.requests.count == 1)
            #expect(h.storedQueue().count == 1, "in flight, still persisted")
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            #expect(h.transport.requests.count == 1, "one request at a time")
            #expect(h.storedQueue().count == 2)

            h.transport.requests[0].answer(202)
            #expect(h.transport.requests.count == 2, "the next batch goes out after the answer")
            #expect(h.storedQueue().count == 1)
            h.transport.requests[1].answer(200)
            #expect(h.storedQueue().isEmpty)
        }

        @Test func serverErrorsRetryWithExponentialBackoffAndKeepTheEventId() {
            let h = Harness()
            h.transport.autoStatus = 500
            h.startSessionCached(H.configA())
            let eventId = h.transport.last.events.first?["eventId"]?.string
            #expect(h.transport.requests.count == 1)

            h.clock.advance(milliseconds: 1999)
            h.tick()
            #expect(h.transport.requests.count == 1, "2 s after the first failure")
            h.clock.advance(milliseconds: 1)
            h.tick()
            #expect(h.transport.requests.count == 2)

            h.clock.advance(milliseconds: 3999)
            h.tick()
            #expect(h.transport.requests.count == 2, "4 s after the second failure")
            h.transport.autoStatus = 202
            h.clock.advance(milliseconds: 1)
            h.tick()
            #expect(h.transport.requests.count == 3)
            #expect(h.transport.last.events.first?["eventId"]?.string == eventId)
            #expect(h.storedQueue().isEmpty)
        }

        @Test func backoffIsCappedAtFiveMinutes() {
            #expect(IngestSender.backoffMs(failedSends: 1, jitter: 1.0) == 2000)
            #expect(IngestSender.backoffMs(failedSends: 1, jitter: 0.5) == 1000)
            #expect(IngestSender.backoffMs(failedSends: 8, jitter: 1.0) == 256_000)
            #expect(IngestSender.backoffMs(failedSends: 9, jitter: 1.0) == 300_000)
            #expect(IngestSender.backoffMs(failedSends: 1000, jitter: 1.0) == 300_000)
        }

        @Test func timeoutAndTooManyRequestsAreRetried() {
            #expect(!IngestSender.isPermanentFailure(408))
            #expect(!IngestSender.isPermanentFailure(429))
            #expect(!IngestSender.isPermanentFailure(500))
            #expect(!IngestSender.isPermanentFailure(302))
            #expect(IngestSender.isPermanentFailure(400))
            #expect(IngestSender.isPermanentFailure(401))
            #expect(IngestSender.isPermanentFailure(403))

            let h = Harness()
            h.transport.autoStatus = 429
            h.startSessionCached(H.configA())
            #expect(h.storedQueue().count == 1)
        }

        @Test func clientErrorsDropTheBatchWithAnErrorAndSendTheRest() {
            let h = Harness()
            h.transport.autoStatus = nil
            h.startSessionCached(H.configA())
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            h.transport.requests[0].answer(401)
            #expect(h.errors.filter { $0.contains("HTTP 401") }.count == 1)
            #expect(h.transport.requests.count == 2, "the next event is sent at once")
            #expect(h.transport.last.events.first?["eventType"]?.string == "upliftConfigFetch")
            h.transport.last.answer(400)
            #expect(h.storedQueue().isEmpty)
        }

        @Test func batchesHoldAtMostTenEventsInOrder() {
            let h = Harness()
            h.transport.autoStatus = nil
            h.newBareProcess()
            h.cacheConfig(H.configA())
            _ = ABAssignment.current
            for index in 0..<12 {
                ABAssignment.addCustomUserId(source: "login", id: "id-" + String(index))
            }
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            #expect(h.storedQueue().count == 14)

            ABAssignment.initialize(ABAssignment.Options(appId: H.appId, apiKey: H.apiKey))
            #expect(h.transport.requests.count == 1)
            #expect(h.transport.last.events.count == 10)
            #expect(h.transport.last.events[0]["eventType"]?.string == "upliftAssignment")
            #expect(h.transport.last.events[1]["customPayload"]?["custom_user_ids"]?.string == "login=id-0")
            h.transport.last.answer(202)
            #expect(h.transport.last.events.count == 4)
            #expect(h.transport.last.events[0]["customPayload"]?["custom_user_ids"]?.string == "login=id-9")
            #expect(h.transport.last.events[3]["eventType"]?.string == "upliftConfigFetch")
        }

        @Test func eventsBeforeInitializeAreQueuedAndSentOnInitialize() {
            let h = Harness()
            h.newBareProcess()
            h.cacheConfig(H.configA())
            _ = ABAssignment.current
            #expect(h.transport.requests.isEmpty)
            #expect(h.warnings.contains { $0.contains("Initialize has not been called") })
            ABAssignment.initialize(ABAssignment.Options(appId: H.appId, apiKey: H.apiKey))
            #expect(h.transport.requests.count == 1)
            #expect(h.storedQueue().isEmpty)
        }

        @Test func initializeWithoutAppIdOrKeyIsRejected() {
            let h = Harness()
            h.newBareProcess()
            ABAssignment.initialize(ABAssignment.Options(appId: H.appId, apiKey: ""))
            ABAssignment.initialize(ABAssignment.Options(appId: "", apiKey: H.apiKey))
            #expect(h.errors.count == 2)
            h.cacheConfig(H.configA())
            _ = ABAssignment.current
            #expect(h.transport.requests.isEmpty)
            #expect(h.storedQueue().count == 1)
        }

        @Test func queueSurvivesRestartsAndDropsTheOldestBeyondTheLimit() {
            let h = Harness()
            h.transport.autoStatus = 503
            h.startSessionCached(H.configA())
            let firstId = h.transport.last.events.first?["eventId"]?.string
            for _ in 0..<(EventQueue.capacity + 2) {
                h.startSession()
            }
            #expect(h.storedQueue().count == EventQueue.capacity)
            #expect(h.warnings.contains { $0.contains("queue is full") })

            h.transport.autoStatus = 202
            h.transport.requests.removeAll()
            h.startSession()
            let sent = h.transport.allEvents
            #expect(sent.count == EventQueue.capacity + 1, "the queue, then this session's event")
            #expect(!sent.contains { $0["eventId"]?.string == firstId })
            #expect(Set(sent.compactMap { $0["eventId"]?.string }).count == sent.count)
            #expect(h.storedQueue().isEmpty)
        }

        @Test func aRestartResendsAnInFlightBatchWithTheSameIds() throws {
            let h = Harness()
            h.transport.autoStatus = nil
            h.startSessionCached(H.configA())
            let first = try #require(h.transport.last.events.first)

            h.clock.advance(minutes: 5)
            h.transport.last.drop()
            h.transport.autoStatus = 202
            h.newProcess()
            let resent = try #require(h.transport.last.events.first)
            #expect(resent["eventId"] == first["eventId"])
            #expect(resent["eventTime"] == first["eventTime"])
            #expect(h.storedQueue().isEmpty)
        }

        // Unity: IngestTests.AFailedQueueReadKeepsTheStoredEventsForTheNextSession. UserDefaults reads cannot throw, so
        // on iOS only a store that throws reaches this path.
        @Test func aFailedQueueReadKeepsTheStoredEventsForTheNextSession() throws {
            let h = Harness()
            h.transport.autoStatus = 503
            h.startSessionCached(H.configA())
            let storedEventId = try #require(h.transport.last.events[0]["eventId"]?.string)
            let stored = h.store.values[EventQueue.storeKey]

            h.transport.autoStatus = 202
            h.transport.requests.removeAll()
            h.store.failKey = EventQueue.storeKey
            h.startSession()
            #expect(h.errors.contains { $0.contains("Loading the stored event queue failed") })
            #expect(h.transport.requests.count == 1, "this session's event is still sent")
            #expect(h.transport.last.events[0]["eventId"]?.string != storedEventId)
            #expect(h.store.values[EventQueue.storeKey] == stored, "the stored queue is not overwritten")

            h.store.failKey = nil
            h.transport.requests.removeAll()
            h.newProcess()
            #expect(h.transport.allEvents.contains { $0["eventId"]?.string == storedEventId })
            #expect(h.storedQueue().isEmpty)
        }

        // Same rule, warnings and test in Unity and Android.
        @Test func storedEventsThatCannotBeSentAreDroppedAndRemovedAtOnce() throws {
            let h = Harness()
            h.store.values[EventQueue.storeKey] =
                "[{\"name\":\"upliftAssignment\",\"payload\":{\"experiment_id\":\"e\",\"x\":{\"y\":1}},"
                + "\"id\":\"00000000-0000-4000-8000-000000000001\",\"time\":1792144800000,\"user\":\"user-0\"},"
                + "{\"name\":\"upliftConfigFetch\",\"payload\":{\"fetch_status\":\"timeout\",\"x\":[1]},"
                + "\"id\":\"00000000-0000-4000-8000-000000000002\",\"time\":1792144800000,\"user\":\"user-0\"},"
                + "{\"name\":\"upliftConfigFetch\",\"payload\":{\"fetch_status\":\"timeout\",\"fetch_latency_ms\":1e400},"
                + "\"id\":\"00000000-0000-4000-8000-000000000003\",\"time\":1792144800000,\"user\":\"user-0\"},"
                + "{\"name\":\"upliftConfigFetch\",\"payload\":{\"fetch_status\":\"timeout\",\"x\":{\"y\":\"text\"}},"
                + "\"id\":\"00000000-0000-4000-8000-000000000004\",\"time\":1792144800000,\"user\":\"user-0\"},"
                + "{\"name\":\"upliftConfigFetch\",\"payload\":{\"fetch_status\":\"success\"},"
                + "\"id\":\"00000000-0000-4000-8000-000000000005\",\"time\":1e400,\"user\":\"user-0\"}]"
            h.setUserId("user-0")
            h.transport.autoStatus = nil
            h.newProcess()
            #expect(
                h.warnings == [
                    "[ABAssignment] Dropped a stored event that cannot be sent: upliftAssignment.",
                    "[ABAssignment] Dropped a stored event that cannot be sent: upliftConfigFetch.",
                    "[ABAssignment] Dropped a stored event that cannot be sent: upliftConfigFetch.",
                ])
            #expect(h.errors.isEmpty)
            let stored = h.storedQueue()
            try #require(stored.count == 2, "the dropped events are removed from storage before anything is sent")
            #expect(
                stored[0]["id"]?.string == "00000000-0000-4000-8000-000000000004",
                "a nested object without numbers is kept")
            #expect(
                stored[1]["id"]?.string != "00000000-0000-4000-8000-000000000005",
                "a time outside the long range is completed like an event from Unity 0.1.0")
            #expect(stored[1]["user"]?.string == "user-0")
        }

        // Without an event to complete, the drop alone rewrites the stored queue. The event that can be sent is then
        // sent, and nothing throws out of initialize. Same test in Unity and Android.
        @Test func storedEventWithANestedNumberIsDropped() {
            let h = Harness()
            h.store.values[EventQueue.storeKey] =
                "[{\"name\":\"upliftAssignment\",\"payload\":{\"experiment_id\":\"e\",\"x\":{\"y\":1}},"
                + "\"id\":\"00000000-0000-4000-8000-000000000001\",\"time\":1792144800000,\"user\":\"user-0\"},"
                + "{\"name\":\"upliftConfigFetch\",\"payload\":{\"fetch_status\":\"timeout\",\"x\":[1]},"
                + "\"id\":\"00000000-0000-4000-8000-000000000002\",\"time\":1792144800000,\"user\":\"user-0\"},"
                + "{\"name\":\"upliftConfigFetch\",\"payload\":{\"fetch_status\":\"timeout\",\"x\":{\"y\":\"text\"}},"
                + "\"id\":\"00000000-0000-4000-8000-000000000003\",\"time\":1792144800000,\"user\":\"user-0\"}]"
            h.setUserId("user-0")
            h.transport.autoStatus = nil
            h.newProcess()
            #expect(
                h.warnings == [
                    "[ABAssignment] Dropped a stored event that cannot be sent: upliftAssignment.",
                    "[ABAssignment] Dropped a stored event that cannot be sent: upliftConfigFetch.",
                ])
            #expect(
                h.storedQueue().map { $0["id"]?.string } == ["00000000-0000-4000-8000-000000000003"],
                "the dropped events are removed from storage before anything is sent")
            h.transport.last.answer(202)
            #expect(
                h.transport.allEvents.map { $0["eventId"]?.string } == ["00000000-0000-4000-8000-000000000003"],
                "a nested object without numbers is still sent")
            #expect(h.storedQueue().isEmpty)
            #expect(h.errors.isEmpty)
        }

        @Test func queueStoredByTheOldVersionIsSent() throws {
            let h = Harness()
            h.store.values[EventQueue.storeKey] =
                "[{\"name\":\"upliftConfigFetch\",\"payload\":{\"rc_received\":false,\"fetch_status\":\"timeout\","
                + "\"fetch_latency_ms\":10000,\"session_id\":\"old\",\"activity_date_utc\":\"2026-10-15\"}}]"
            h.setUserId("user-0")
            h.newProcess()
            let event = try #require(h.transport.requests.last?.events.first)
            #expect(event["eventType"]?.string == "upliftConfigFetch")
            #expect(Self.isLowercaseUUIDv4(event["eventId"]?.string))
            #expect(event["userId"]?.string == "user-0")
            #expect(event["customPayload"]?["fetch_latency_ms"]?.int64 == 10000)
            #expect(event["platform"]?.string == "android")
            #expect(event["appVersion"] == nil, "the version that logged it is unknown")
            #expect(h.storedQueue().isEmpty)
        }

        @Test func deviceFieldsStoredBy100AreNotSent() throws {
            let h = Harness()
            h.store.values[EventQueue.storeKey] =
                "[{\"name\":\"upliftConfigFetch\",\"payload\":{\"fetch_status\":\"success\"},"
                + "\"id\":\"134e4d62-421c-437a-975d-b3b5545ddfbe\",\"time\":1792592101176,\"user\":\"u1\","
                + "\"env\":{\"appVersion\":\"1.0.34\",\"platform\":\"android\",\"deviceModel\":\"CPH2487\"}}]"
            h.newProcess()
            let event = try #require(h.transport.requests.first?.events.first)
            #expect(event["eventId"]?.string == "134e4d62-421c-437a-975d-b3b5545ddfbe", "same event, same id")
            #expect(
                event.keys == ["eventType", "eventId", "appId", "eventTime", "userId", "platform", "customPayload"])
        }

        @Test func eventKeepsTheAppVersionItWasLoggedWith() {
            let h = Harness()
            h.transport.autoStatus = nil
            h.newProcess()
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            #expect(h.storedQueue().first?["app_version"]?.string == H.version)

            // The app is updated before the event is sent.
            let before = h.transport.requests.count
            h.transport.autoStatus = 202
            h.appVersion = "1.0.37"
            h.newProcess()
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            let sent = h.transport.requests[before...].flatMap(\.events)
            #expect(sent.count == 2)
            #expect(sent.first?["appVersion"]?.string == H.version, "logged by the old build")
            #expect(sent.last?["appVersion"]?.string == "1.0.37")
            #expect(h.storedQueue().isEmpty)
        }

        @Test(arguments: [nil, ""] as [String?])
        func unknownAppVersionIsLeftOut(appVersion: String?) throws {
            let h = Harness()
            h.appVersion = appVersion
            h.startSessionCached(H.configA())
            let event = try #require(h.transport.last.events.first)
            #expect(
                event.keys == ["eventType", "eventId", "appId", "eventTime", "userId", "platform", "customPayload"])
            #expect(h.errors.isEmpty)
        }

        @Test func longAppVersionIsCapped() throws {
            let h = Harness()
            h.appVersion = String(repeating: "9", count: 300)
            h.startSessionCached(H.configA())
            let sent = try #require(h.transport.last.events.first?["appVersion"]?.string)
            #expect(sent.utf16.count == 200)
            #expect(sent.hasSuffix(EventValidation.truncationSuffix))
        }

        @Test func appVersionIsNotInTheListenerPayload() throws {
            let h = Harness()
            h.startSessionCached(H.configA())
            let payload = try #require(h.assignments().first?.payload)
            #expect(payload["appVersion"] == nil)
            #expect(payload["app_version"] == nil)
        }

        @Test func pauseSendsAtOnceInsteadOfWaitingForTheBackoff() {
            let h = Harness()
            h.transport.autoStatus = 503
            h.startSessionCached(H.configA())
            h.transport.autoStatus = 202
            h.tick()
            #expect(h.transport.requests.count == 1)
            h.pause()
            #expect(h.transport.requests.count == 2)
            #expect(h.storedQueue().isEmpty)
        }

        @Test func unsupportedPlatformLogsAndDiscardsInsteadOfSending() {
            let h = Harness()
            h.platform = nil
            h.startSessionCached(H.configA())
            #expect(h.transport.requests.isEmpty)
            #expect(h.storedQueue().isEmpty)
            #expect(h.assignments().count == 1, "listeners still get the event")
        }

        // MARK: host fallback (production only)

        @Test func twoUnreachableSendsMoveToTheRelayAndRelay5xxMovesBack() {
            let h = Harness()
            h.transport.autoStatus = nil
            h.startSessionCached(H.configA())
            h.transport.last.fail()
            h.clock.advance(minutes: 10)
            h.tick()
            #expect(h.transport.last.url.hasPrefix(H.prodEvents), "one failure does not move the route")
            h.transport.last.fail()
            h.clock.advance(minutes: 10)
            h.tick()
            #expect(h.transport.last.url.hasPrefix(H.relayEvents))

            h.transport.last.answer(502)
            h.clock.advance(minutes: 10)
            h.tick()
            #expect(h.transport.last.url.hasPrefix(H.relayEvents))
            h.transport.last.answer(502)
            h.clock.advance(minutes: 10)
            h.tick()
            #expect(h.transport.last.url.hasPrefix(H.prodEvents), "two relay 5xx count as unreachable")
            h.transport.last.answer(202)
            #expect(h.storedQueue().isEmpty)
        }

        @Test func aStallMovesToTheRelayAtOnce() {
            let h = Harness()
            h.transport.autoStatus = nil
            h.startSessionCached(H.configA())
            h.transport.last.fail(timedOut: true)
            h.clock.advance(minutes: 10)
            h.tick()
            #expect(h.transport.last.url.hasPrefix(H.relayEvents))
        }

        @Test func ga5xxDoesNotMoveTheRoute() {
            let h = Harness()
            h.transport.autoStatus = nil
            h.startSessionCached(H.configA())
            for _ in 0..<3 {
                h.transport.last.answer(503)
                h.clock.advance(minutes: 10)
                h.tick()
            }
            #expect(h.transport.requests.count == 4)
            #expect(h.transport.requests.allSatisfy { $0.url.hasPrefix(H.prodEvents) })
        }

        // MARK: listeners

        @Test func listenerGetsAllThreeEventsAndMeticaGetsThemToo() {
            let h = Harness()
            h.startSessionCached(H.configA())
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            ABAssignment.reportAdsInit(.started)
            ABAssignment.reportAdsInit(.succeeded)
            let names = ["upliftAssignment", "upliftConfigFetch", "upliftAdsInit"]
            #expect(h.sink.sent.map(\.name) == names)
            #expect(h.transport.allEvents.compactMap { $0["eventType"]?.string } == names)
            #expect(h.sink.sent[0].payload["consent_status"] == .string("unknown"))
        }

        @Test func listenerCopyIsReadOnly() {
            let h = Harness()
            h.newBareProcess()
            ABAssignment.addEventListener { _, payload in
                var copy = payload
                copy["fetch_status"] = .string("x")
                #expect(copy["fetch_status"] != payload["fetch_status"])
            }
            h.subscribeSink()
            ABAssignment.initialize(ABAssignment.Options(appId: H.appId, apiKey: H.apiKey))
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            #expect(h.sink.sent[0].payload["fetch_status"] == .string("fetch_failed"), "the next listener")
            #expect(h.transport.last.events[0]["customPayload"]?["fetch_status"]?.string == "fetch_failed")
        }

        @Test func listenerMayCallTheLibraryFromItsCallback() {
            let h = Harness()
            h.newProcess()
            h.cacheConfig(H.configA())
            var linked = false
            ABAssignment.addEventListener { _, _ in
                if !linked {
                    linked = true
                    ABAssignment.addCustomUserId(source: "login", id: "from-listener")
                }
            }
            _ = ABAssignment.current
            #expect(
                h.transport.allEvents.compactMap { $0["eventType"]?.string } == [
                    "upliftAssignment", "upliftAssignment",
                ])
            #expect(h.transport.allEvents[1]["customPayload"]?["custom_user_ids"]?.string == "login=from-listener")
            #expect(h.sink.sent.count == 2)
            #expect(h.storedQueue().isEmpty)
            #expect(h.errors.isEmpty)
        }

        @Test func removedListenerGetsNothing() {
            let h = Harness()
            h.newBareProcess()
            let token = ABAssignment.addEventListener { [sink = h.sink] name, payload in sink.record(name, payload) }
            ABAssignment.initialize(ABAssignment.Options(appId: H.appId, apiKey: H.apiKey))
            ABAssignment.removeEventListener(token)
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            #expect(h.sink.sent.isEmpty)
            #expect(h.transport.requests.count == 1)
        }
    }
}
