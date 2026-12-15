import Foundation
import Testing

@testable import ABAssignmentKit

extension SharedEngineSuite {
    @MainActor
    @Suite struct ClientIdTests {
        private typealias H = Harness
        private nonisolated static let providerId = "metica-sdk-user-1"

        private func newClientManagedProcess(_ h: Harness) {
            h.newProcess()
            ABAssignment.setAssignmentMode(.clientManaged)
        }

        // MARK: log lines

        // Unity: ClientIdTests.LogsNeverContainPlayerIdsOrRequestContents
        @Test func logsNeverContainPlayerIdsOrRequestContents() {
            let h = Harness()
            h.setUserId("stable-user-7")
            newClientManagedProcess(h)
            ABAssignment.reportClientAssignment(group: .metica, providerUserId: nil)
            ABAssignment.reportClientAssignment(group: .metica, providerUserId: Self.providerId)
            ABAssignment.reportCustomId("custom-id-9", source: "login")
            h.startSessionCached(H.configA())
            ABAssignment.addCustomUserId(source: "device", id: "linked-id-3")
            h.platform = nil
            h.startSession()

            let infos = h.logs.all.filter { $0.level == .info }.map(\.text)
            #expect(
                infos.contains(
                    "[ABAssignment] Client-managed group metica, experiment \"\", provider user id not known yet"))
            #expect(infos.contains("[ABAssignment] Provider user id reported; sending upliftAssignment with it."))
            let bucket = "bucket " + String(ABAssignment.current.bucket)
            #expect(infos.contains { $0.hasPrefix("[ABAssignment] Group ") && $0.hasSuffix(bucket) })
            let post = "[ABAssignment] POST " + H.prodEvents + ", 1 event(s): "
            #expect(infos.contains { $0.hasPrefix(post) })
            #expect(infos.contains("[ABAssignment] Not sent on this platform: 1 event(s): upliftAssignment"))
            for id in ["stable-user-7", Self.providerId, "custom-id-9", "linked-id-3", "userId=", "customPayload"] {
                #expect(!h.logs.all.contains { $0.text.contains(id) }, "\(id) must not be in any log line")
            }
        }

        // MARK: reportCustomId: upliftCustomIdMapping

        @Test func customIdSendsOneMappingEventWithDocumentedFieldsAndEnvelope() throws {
            let h = Harness()
            h.newProcess()
            let userId = ABAssignment.userId
            ABAssignment.reportCustomId("player-42", source: "login")

            #expect(h.sink.sent.count == 1)
            let event = try #require(h.mappings().first)
            #expect(event.payload["assignment_user_id"] == .string(userId))
            #expect(event.payload["custom_id"] == .string("player-42"))
            #expect(event.payload["custom_id_source"] == .string("login"))
            guard case .string(let sessionId) = event.payload["session_id"] else {
                Issue.record("session_id is not a string")
                return
            }
            #expect(sessionId.count == 32)
            #expect(sessionId != userId)
            #expect(event.payload["activity_date_utc"] == .string("2026-10-16"))
            #expect(event.payload["consent_status"] == .string("unknown"))
            #expect(event.payload.count == 6, "no group, experiment or other fields")

            let sent = try #require(h.sentNamed("upliftCustomIdMapping").first)
            #expect(sent["userId"]?.string == userId, "the event user is the generated id, not the custom id")
            #expect(sent["eventId"]?.string?.count == 36)
            #expect(sent["eventTime"]?.int64 == 1_792_144_800_000)
            #expect(sent["customPayload"]?["custom_id"]?.string == "player-42")
            #expect(sent["customPayload"]?["assignment_user_id"]?.string == userId)
            #expect(h.transport.last.url.contains("userId=" + userId))
        }

        @Test func customIdDoesNotDecideTheGroupAndALaterFirebaseValueStillApplies() {
            let h = Harness()
            h.newProcess()
            ABAssignment.reportCustomId("player-42")
            #expect(ABAssignment.currentIfDecided == nil)
            #expect(h.assignments().isEmpty)
            #expect(h.mappings()[0].payload["custom_id_source"] == nil)

            ABAssignment.reportRemoteConfig(.success, value: H.configA(), error: nil)
            #expect(ABAssignment.current.configSource == .remoteThisSession)
            #expect(h.assignments().count == 1)
            #expect(h.assignments()[0].payload["custom_user_ids"] == nil, "not stored like addCustomUserId")
        }

        @Test func customIdBeforeInitializeIsQueuedAndSentOnInitialize() throws {
            let h = Harness()
            h.newBareProcess()
            h.subscribeSink()
            ABAssignment.reportCustomId("player-42", source: "login")
            #expect(h.mappings().count == 1)
            #expect(h.transport.requests.isEmpty)

            ABAssignment.initialize(ABAssignment.Options(appId: H.appId, apiKey: H.apiKey))
            let sent = try #require(h.sentNamed("upliftCustomIdMapping").first)
            #expect(sent["userId"]?.string == ABAssignment.userId)
            #expect(sent["customPayload"]?["assignment_user_id"]?.string == ABAssignment.userId)
        }

        @Test func lateCustomIdCarriesTheSameStableUserIdInEverySession() {
            let h = Harness()
            let first = h.startSessionCached(H.configA())
            h.clock.advance(minutes: 20)
            ABAssignment.reportCustomId("player-42", source: "login")
            #expect(h.mappings()[0].payload["assignment_user_id"] == .string(first.userId))
            #expect(h.mappings()[0].payload["session_id"] == .string(first.sessionId))
            #expect(h.assignments().count == 1, "no extra upliftAssignment")

            let second = h.startSession()
            ABAssignment.reportCustomId("player-42", source: "login")
            #expect(h.mappings().count == 2, "the same pair is sent again in a new session")
            #expect(h.mappings()[1].payload["assignment_user_id"] == .string(first.userId))
            #expect(h.mappings()[1].payload["session_id"] == .string(second.sessionId))
        }

        @Test func samePairIsSentOncePerSessionAndADifferentPairAgain() {
            let h = Harness()
            h.newProcess()
            ABAssignment.reportCustomId("player-42", source: "login")
            ABAssignment.reportCustomId("player-42", source: "login")
            #expect(h.mappings().count == 1)
            ABAssignment.reportCustomId("player-43", source: "login")
            ABAssignment.reportCustomId("player-43", source: "game_center")
            ABAssignment.reportCustomId("player-43")
            #expect(h.mappings().count == 4)
            #expect(h.errors.isEmpty)
        }

        @Test(arguments: [("", nil), ("   ", nil), ("player-42", ""), ("player-42", " ")] as [(String, String?)])
        func blankCustomIdOrSourceIsRejected(customId: String, source: String?) {
            let h = Harness()
            h.newProcess()
            ABAssignment.reportCustomId(customId, source: source)
            #expect(h.sink.sent.isEmpty)
            #expect(h.errors.count == 1)
            #expect(ABAssignment.currentIfDecided == nil)
        }

        @Test func customIdLongerThanTheStringCapIsRejectedNotCut() {
            let h = Harness()
            h.newProcess()
            ABAssignment.reportCustomId(String(repeating: "a", count: 201))
            ABAssignment.reportCustomId("player-42", source: String(repeating: "s", count: 201))
            #expect(h.sink.sent.isEmpty)
            #expect(h.errors.count == 2)
            ABAssignment.reportCustomId(String(repeating: "a", count: 200))
            #expect(h.mappings()[0].payload["custom_id"] == .string(String(repeating: "a", count: 200)))
        }

        @Test func customIdIsRejectedWhenTheGeneratedIdIsMissing() {
            let h = Harness()
            h.store.failKey = AssignmentEngine.userIdKey
            h.newProcess()
            h.logs.clear()
            ABAssignment.reportCustomId("player-42")
            #expect(h.mappings().isEmpty)
            #expect(h.errors.count == 1)
        }

        // MARK: client-managed mode

        @Test func clientReportSendsOneAssignmentWithBothIdsInSeparateFields() throws {
            let h = Harness()
            newClientManagedProcess(h)
            let userId = ABAssignment.userId
            ABAssignment.reportClientAssignment(
                group: .metica, providerUserId: Self.providerId, experimentId: "studio_test_1")

            #expect(h.sink.sent.count == 1)
            let event = h.assignments()[0]
            #expect(event.payload["experiment_id"] == .string("studio_test_1"))
            #expect(event.payload["group"] == .string("metica"))
            #expect(event.payload["metica_route"] == .bool(true))
            #expect(event.payload["config_source"] == .string("client_managed"))
            #expect(event.payload["provider_user_id"] == .string(Self.providerId))
            #expect(event.payload["assignment_user_id"] == .string(userId))
            #expect(event.payload["activity_date_utc"] == .string("2026-10-16"))
            #expect(event.payload["metica_percentage"] == nil)
            #expect(event.payload["bucketing_experiment_id"] == nil)
            #expect(event.payload["bucket"] == nil)
            #expect(event.payload["error"] == nil)

            let sent = try #require(h.sentNamed("upliftAssignment").first)
            #expect(sent["userId"]?.string == userId, "the provider id never replaces the event user")
            #expect(sent["customPayload"]?["provider_user_id"]?.string == Self.providerId)

            let current = ABAssignment.current
            #expect(current.group == .metica)
            #expect(current.runMetica)
            #expect(current.configSource == .clientManaged)
            #expect(current.userId == userId)
            #expect(event.payload["session_id"] == .string(current.sessionId))
            #expect(ABAssignment.tagPlacement("LevelEnd") == "metica|LevelEnd")
        }

        @Test func clientReportWithoutExperimentSendsAnEmptyExperimentId() {
            let h = Harness()
            newClientManagedProcess(h)
            ABAssignment.reportClientAssignment(group: .baseline, providerUserId: Self.providerId)
            #expect(h.assignments()[0].payload["experiment_id"] == .string(""))
            #expect(h.assignments()[0].payload["group"] == .string("baseline"))
            #expect(h.assignments()[0].payload["metica_route"] == .bool(false))
            #expect(!ABAssignment.current.runMetica)
        }

        @Test func beforeTheReportNothingDecidesOrSendsTheGroup() {
            let h = Harness()
            let user = H.findUserId(H.experimentA, 5000, .metica)
            h.setUserId(user)
            h.cacheConfig(H.configA())
            let cached = h.store.values[AssignmentEngine.configKey]
            newClientManagedProcess(h)

            ABAssignment.reportRemoteConfig(.success, value: H.configB(), error: nil)
            let pending = ABAssignment.current
            #expect(pending.group == .unassigned)
            #expect(pending.configSource == .clientManagedPending)
            #expect(pending.userId == user)
            #expect(ABAssignment.tagPlacement("LevelEnd") == "unassigned|LevelEnd")
            #expect(ABAssignment.currentIfDecided == nil)
            ABAssignment.reportAdsInit(.started)
            h.clock.advance(seconds: 40)
            h.tick()
            h.clock.advance(days: 1)
            h.tick()
            h.resume()

            #expect(h.sink.sent.isEmpty, "no assignment, fetch timeout or ads-init event")
            #expect(h.store.values[AssignmentEngine.configKey] == cached, "the remote value is not cached")
            #expect(h.store.values[AssignmentEngine.enrollmentKey] == nil)
            #expect(h.errors.isEmpty)

            // The cache would put this user in Metica; the game's choice is reported as given.
            ABAssignment.reportClientAssignment(group: .baseline, providerUserId: Self.providerId)
            #expect(h.assignments().count == 1)
            #expect(h.assignments()[0].payload["group"] == .string("baseline"))
            #expect(ABAssignment.current.group == .baseline)
        }

        @Test func outcomeBeforeAnyReportIsRejectedAndAcceptedAfterIt() {
            let h = Harness()
            newClientManagedProcess(h)
            ABAssignment.reportAdsInit(.started)
            h.clock.advance(milliseconds: 2500)
            ABAssignment.reportAdsInit(.succeeded, meticaInternalGroup: "TRIAL", forcedHoldout: false)
            #expect(h.sink.sent.isEmpty, "an outcome cannot be sent without a group")
            #expect(h.errors.count == 1)

            ABAssignment.reportClientAssignment(group: .metica, providerUserId: Self.providerId)
            ABAssignment.reportAdsInit(.succeeded, meticaInternalGroup: "TRIAL", forcedHoldout: false)
            #expect(h.adsInits().count == 1)
            #expect(h.adsInits()[0].payload["elapsed_ms"] == .integer(2500))
        }

        @Test func meticaRouteReportsTheGroupFirstAndTheIdWhenInitReturnsIt() {
            let h = Harness()
            newClientManagedProcess(h)
            ABAssignment.reportClientAssignment(group: .metica, providerUserId: nil)
            ABAssignment.reportAdsInit(.started)
            h.clock.advance(milliseconds: 2500)
            ABAssignment.reportClientAssignment(group: .metica, providerUserId: Self.providerId)
            ABAssignment.reportAdsInit(.succeeded, meticaInternalGroup: "TRIAL", forcedHoldout: false)

            #expect(h.assignments().count == 2)
            #expect(h.assignments()[0].payload["provider_user_id"] == nil, "never a placeholder id")
            #expect(h.assignments()[0].payload["assignment_user_id"] == .string(ABAssignment.userId))
            #expect(h.assignments()[1].payload["provider_user_id"] == .string(Self.providerId))
            #expect(h.assignments()[1].payload["session_id"] == h.assignments()[0].payload["session_id"])
            #expect(h.adsInits().count == 1)
            let event = h.adsInits()[0]
            #expect(event.payload["group"] == .string("metica"))
            #expect(event.payload["network"] == .string("metica"))
            #expect(event.payload["outcome"] == .string("success"))
            #expect(event.payload["elapsed_ms"] == .integer(2500))
            #expect(event.payload["metica_internal_group"] == .string("TRIAL"))
            #expect(h.errors.isEmpty)
        }

        @Test func meticaInitThatNeverAnswersStillSendsTheGroupAndTheTimeout() {
            let h = Harness()
            newClientManagedProcess(h)
            ABAssignment.reportClientAssignment(group: .metica, providerUserId: nil)
            ABAssignment.reportAdsInit(.started)
            h.clock.advance(seconds: 31)
            h.tick()
            #expect(h.assignments().count == 1)
            #expect(h.assignments()[0].payload["provider_user_id"] == nil)
            #expect(h.adsInits()[0].payload["outcome"] == .string("pending_timeout"))
            #expect(h.adsInits()[0].payload["group"] == .string("metica"))
        }

        @Test func baselineRouteReportsBeforeInitAndTheAutomaticFlowIsNotUsed() {
            let h = Harness()
            newClientManagedProcess(h)
            ABAssignment.reportClientAssignment(group: .baseline, providerUserId: "max-user-1")
            ABAssignment.reportAdsInit(.started)
            ABAssignment.reportAdsInit(.failed, error: "MAX failed")
            #expect(h.assignments().count == 1)
            #expect(h.adsInits()[0].payload["network"] == .string("applovin"))
            #expect(h.adsInits()[0].payload["outcome"] == .string("failed"))
            #expect(h.configFetches().isEmpty)
        }

        @Test func adsInitTimeoutWaitsForTheReport() {
            let h = Harness()
            newClientManagedProcess(h)
            ABAssignment.reportAdsInit(.started)
            h.clock.advance(seconds: 31)
            h.tick()
            #expect(h.sink.sent.isEmpty)

            ABAssignment.reportClientAssignment(group: .metica, providerUserId: Self.providerId)
            h.tick()
            #expect(h.adsInits().count == 1)
            #expect(h.adsInits()[0].payload["outcome"] == .string("pending_timeout"))
            #expect(h.adsInits()[0].payload["group"] == .string("metica"))
        }

        @Test func repeatedReportsAndIdentityChanges() {
            let h = Harness()
            newClientManagedProcess(h)
            ABAssignment.reportClientAssignment(
                group: .metica, providerUserId: Self.providerId, experimentId: "studio_test_1")
            ABAssignment.reportClientAssignment(
                group: .metica, providerUserId: Self.providerId, experimentId: "studio_test_1")
            #expect(h.assignments().count == 1, "a retried report sends nothing")

            ABAssignment.reportClientAssignment(
                group: .metica, providerUserId: "metica-sdk-user-2", experimentId: "studio_test_1")
            #expect(h.assignments().count == 2, "a new provider id sends one more")
            #expect(h.assignments()[1].payload["provider_user_id"] == .string("metica-sdk-user-2"))
            #expect(
                h.assignments()[1].payload["assignment_user_id"] == h.assignments()[0].payload["assignment_user_id"])
            ABAssignment.reportClientAssignment(group: .metica, providerUserId: nil, experimentId: "studio_test_1")
            #expect(h.assignments().count == 2, "nil never clears a known id")
            #expect(h.assignments()[1].payload["provider_user_id"] == .string("metica-sdk-user-2"))
            #expect(h.errors.isEmpty)

            ABAssignment.reportClientAssignment(
                group: .baseline, providerUserId: "metica-sdk-user-2", experimentId: "studio_test_1")
            ABAssignment.reportClientAssignment(
                group: .metica, providerUserId: "metica-sdk-user-2", experimentId: "studio_test_2")
            ABAssignment.reportClientAssignment(group: .metica, providerUserId: "metica-sdk-user-2")
            #expect(h.assignments().count == 2)
            #expect(h.errors.count == 3)
            #expect(ABAssignment.current.group == .metica, "never overwritten")
            #expect(ABAssignment.current.experimentId == "studio_test_1")
        }

        @Test func dayChangeResendsTheReportedGroupWithTheLatestProviderId() {
            let h = Harness()
            h.clock.setUtc("2026-10-16T23:50:00Z")
            newClientManagedProcess(h)
            ABAssignment.reportClientAssignment(group: .baseline, providerUserId: Self.providerId)
            ABAssignment.reportClientAssignment(group: .baseline, providerUserId: "max-user-2")
            h.clock.advance(minutes: 20)
            h.tick()
            h.tick()
            #expect(h.assignments().count == 3)
            let nextDay = h.assignments()[2]
            #expect(nextDay.payload["activity_date_utc"] == .string("2026-10-17"))
            #expect(nextDay.payload["config_source"] == .string("client_managed"))
            #expect(nextDay.payload["provider_user_id"] == .string("max-user-2"))
            #expect(nextDay.payload["session_id"] == h.assignments()[0].payload["session_id"])
        }

        @Test func dayChangeBeforeTheProviderIdIsKnownSendsNoProviderId() {
            let h = Harness()
            h.clock.setUtc("2026-10-16T23:50:00Z")
            newClientManagedProcess(h)
            ABAssignment.reportClientAssignment(group: .metica, providerUserId: nil)
            h.clock.advance(minutes: 20)
            h.tick()
            #expect(h.assignments().count == 2)
            #expect(h.assignments()[1].payload["activity_date_utc"] == .string("2026-10-17"))
            #expect(h.assignments()[1].payload["provider_user_id"] == nil)
            #expect(h.assignments()[1].payload["assignment_user_id"] == .string(ABAssignment.userId))
        }

        @Test func modeIsPerSessionAndANewSessionNeedsANewReport() {
            let h = Harness()
            newClientManagedProcess(h)
            ABAssignment.reportClientAssignment(group: .metica, providerUserId: Self.providerId)

            h.cacheConfig(H.configA())
            let automatic = h.startSession()
            #expect(automatic.configSource == .cachedRemote, "not persisted")

            newClientManagedProcess(h)
            #expect(ABAssignment.current.configSource == .clientManagedPending)
            ABAssignment.reportClientAssignment(group: .metica, providerUserId: Self.providerId)
            #expect(h.assignments().count == 3)
            #expect(h.assignments()[2].payload["assignment_user_id"] == .string(automatic.userId))
        }

        @Test func clientReportBeforeInitializeIsQueuedAndSentOnInitialize() throws {
            let h = Harness()
            h.newBareProcess()
            ABAssignment.setAssignmentMode(.clientManaged)
            ABAssignment.reportClientAssignment(group: .metica, providerUserId: Self.providerId)
            #expect(h.transport.requests.isEmpty)
            #expect(h.warnings.count == 1, "initialize not called yet")

            ABAssignment.initialize(ABAssignment.Options(appId: H.appId, apiKey: H.apiKey))
            let sent = try #require(h.sentNamed("upliftAssignment").first)
            #expect(sent["userId"]?.string == ABAssignment.userId)
            #expect(sent["customPayload"]?["provider_user_id"]?.string == Self.providerId)
        }

        @Test func modeChangeAfterTheGroupIsDecidedIsRejected() {
            let h = Harness()
            h.cacheConfig(H.configA())
            let automatic = h.startSession()
            ABAssignment.setAssignmentMode(.clientManaged)
            ABAssignment.reportClientAssignment(group: .metica, providerUserId: Self.providerId)
            #expect(h.errors.count == 2)
            #expect(ABAssignment.current == automatic)
            #expect(h.assignments().count == 1)

            ABAssignment.setAssignmentMode(.automatic)
            #expect(h.errors.count == 2, "setting the mode in effect is not an error")
        }

        @Test func clientModeCanBeSwitchedBackBeforeAnyReport() {
            let h = Harness()
            newClientManagedProcess(h)
            ABAssignment.setAssignmentMode(.automatic)
            ABAssignment.reportRemoteConfig(.success, value: H.configA(), error: nil)
            #expect(ABAssignment.current.configSource == .remoteThisSession)
            #expect(h.configFetches().count == 1)
        }

        @Test func reportWithoutClientManagedModeIsRejected() {
            let h = Harness()
            h.newProcess()
            ABAssignment.reportClientAssignment(group: .metica, providerUserId: Self.providerId)
            #expect(h.errors.count == 1)
            #expect(h.sink.sent.isEmpty)
            #expect(ABAssignment.currentIfDecided == nil)
        }

        @Test(
            arguments: [
                (ABAssignment.Group.unassigned, providerId, nil),
                (.metica, "", nil),
                (.metica, "  ", nil),
                (.metica, providerId, ""),
                (.metica, providerId, " "),
            ] as [(ABAssignment.Group, String?, String?)])
        func invalidReportIsRejectedAndALaterValidOneWorks(
            group: ABAssignment.Group, providerUserId: String?, experimentId: String?
        ) {
            let h = Harness()
            newClientManagedProcess(h)
            ABAssignment.reportClientAssignment(
                group: group, providerUserId: providerUserId, experimentId: experimentId)
            #expect(h.sink.sent.isEmpty)
            #expect(h.errors.count == 1)
            #expect(ABAssignment.currentIfDecided == nil)

            ABAssignment.reportClientAssignment(group: .metica, providerUserId: Self.providerId)
            #expect(h.assignments().count == 1)
        }

        @Test func providerIdLongerThanTheStringCapIsRejected() {
            let h = Harness()
            newClientManagedProcess(h)
            ABAssignment.reportClientAssignment(group: .metica, providerUserId: String(repeating: "p", count: 201))
            ABAssignment.reportClientAssignment(
                group: .metica, providerUserId: Self.providerId, experimentId: String(repeating: "e", count: 201))
            #expect(h.sink.sent.isEmpty)
            #expect(h.errors.count == 2)
        }

        @Test func debugOverrideDoesNotChangeTheClientRoute() {
            let h = Harness()
            h.newBareProcess()
            ABAssignment.setDebugOverride(.metica)
            newClientManagedProcess(h)
            ABAssignment.reportClientAssignment(group: .baseline, providerUserId: Self.providerId)
            #expect(!ABAssignment.current.runMetica)
        }

        @Test func customIdsWorkTheSameInClientManagedMode() {
            let h = Harness()
            newClientManagedProcess(h)
            ABAssignment.reportCustomId("player-42", source: "login")
            ABAssignment.addCustomUserId(source: "login", id: "player-42")
            #expect(h.sink.sent.count == 1, "addCustomUserId waits for the group")
            ABAssignment.reportClientAssignment(group: .metica, providerUserId: Self.providerId)
            #expect(h.assignments()[0].payload["custom_user_ids"] == .string("login=player-42"))
            #expect(h.assignments()[0].payload["assignment_user_id"] == h.mappings()[0].payload["assignment_user_id"])
        }

        // MARK: automatic mode is unchanged

        @Test func automaticAssignmentHasNoClientFields() {
            let h = Harness()
            h.startSessionCached(H.configA())
            ABAssignment.reportCustomId("player-42")
            #expect(h.assignments().count == 1)
            #expect(h.assignments()[0].payload["provider_user_id"] == nil)
            #expect(h.assignments()[0].payload["assignment_user_id"] == nil)
            #expect(h.assignments()[0].payload["metica_percentage"] != nil)
        }
    }
}
