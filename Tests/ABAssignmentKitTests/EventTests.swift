import Foundation
import Testing

@testable import ABAssignmentKit

extension SharedEngineSuite {
    @MainActor
    @Suite struct EventTests {
        private typealias H = Harness

        // MARK: upliftAssignment: cold start and daily ping

        @Test func coldStartSendsOneAssignmentWithDocumentedFields() {
            let h = Harness()
            let user = H.findUserId(H.experimentA, 5000, .metica)
            h.setUserId(user)
            let result = h.startSessionCached(H.configA())

            #expect(h.sink.sent.count == 1)
            let event = h.assignments()[0]
            #expect(event.payload["experiment_id"] == .string(H.experimentA))
            #expect(event.payload["group"] == .string("metica"))
            #expect(event.payload["metica_route"] == .bool(true))
            #expect(event.payload["metica_percentage"] == .double(50.0))
            #expect(event.payload["config_source"] == .string("cached_remote"))
            #expect(event.payload["session_id"] == .string(result.sessionId))
            #expect(event.payload["activity_date_utc"] == .string("2026-10-16"))
            #expect(event.payload["consent_status"] == .string("unknown"), "never assumed given")
            #expect(event.payload["custom_user_ids"] == nil)
            #expect(event.payload["error"] == nil)
            #expect(event.payload["user_id"] == nil, "the envelope carries the user id")
            #expect(
                event.payload["bucketing_experiment_id"] == .string(H.experimentA),
                "experiment_id when the value has none")
            #expect(
                event.payload["bucket"]
                    == .integer(Int64(Bucketing.bucket(bucketingExperimentId: H.experimentA, userId: user))))
        }

        @Test func theEventIsSentWhenTheGroupIsDecidedNotAtStartup() {
            let h = Harness()
            h.newProcess()
            #expect(!ABAssignment.userId.isEmpty)
            h.clock.advance(days: 1)
            h.tick()
            #expect(h.assignments().isEmpty, "no group needed yet, so no assignment and no day ping")

            ABAssignment.reportRemoteConfig(.success, value: H.configA(), error: nil)
            _ = ABAssignment.current
            #expect(h.assignments().count == 1)
            #expect(h.assignments()[0].payload["config_source"] == .string("remote_this_session"))
        }

        @Test func everyAssignmentRowSplitsBySource() {
            let h = Harness()
            h.newProcess()
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            _ = ABAssignment.current
            let waiting = h.assignments()[0]
            #expect(waiting.payload["group"] == .string("unassigned"))
            #expect(waiting.payload["config_source"] == .string("unassigned_waiting"))
            #expect(Self.isNonEmptyString(waiting.payload["error"]))
            #expect(waiting.payload["metica_percentage"] == nil)
            #expect(waiting.payload["bucketing_experiment_id"] == nil)
            #expect(waiting.payload["bucket"] == nil)
            h.startSession(H.configA())
            Self.expectAssigned(h.assignments()[1], from: "remote_this_session")
            h.startSession()
            Self.expectAssigned(h.assignments()[2], from: "cached_remote")
            h.clock.advance(days: 1)
            h.tick()
            Self.expectAssigned(h.assignments()[3], from: "cached_remote")

            h.store = FakeStore()
            h.store.failKey = AssignmentEngine.userIdKey
            h.sink.sent.removeAll()
            h.startSessionCached(H.configA())
            let failed = h.assignments()[0]
            #expect(failed.payload["group"] == .string("unassigned"))
            #expect(failed.payload["config_source"] == .string("unassigned_error"))
            #expect(Self.isNonEmptyString(failed.payload["error"]))
            #expect(failed.payload["bucket"] == nil)
        }

        private static func expectAssigned(_ event: LoggedEvent, from configSource: String) {
            #expect(event.payload["group"] != .string("unassigned"))
            #expect(event.payload["config_source"] == .string(configSource))
            #expect(event.payload["error"] == nil)
        }

        private static func isNonEmptyString(_ value: ABAssignment.EventValue?) -> Bool {
            guard case .string(let text) = value else {
                return false
            }
            return !text.isEmpty
        }

        @Test func decimalPercentageIsSentAsDouble() {
            let h = Harness()
            h.startSessionCached(H.config("studio_mygame-20261016-12.5", "12.5", true))
            #expect(h.assignments()[0].payload["metica_percentage"] == .double(12.5))
        }

        @Test func everyColdStartSendsOneEventEvenOnACoveredDay() {
            let h = Harness()
            h.startSessionCached(H.configA())
            h.startSessionCached(H.configA())
            #expect(h.assignments().count == 2)
            #expect(h.assignments()[0].payload["session_id"] != h.assignments()[1].payload["session_id"])
        }

        @Test func resumeOnTheSameDaySendsNothing() {
            let h = Harness()
            h.startSessionCached(H.configA())
            h.clock.advance(hours: 3)
            h.resume()
            h.resume()
            h.tick()
            #expect(h.assignments().count == 1)
        }

        @Test func foregroundAcrossMidnightSendsOneForTheNewDayWithoutResume() {
            let h = Harness()
            h.clock.setUtc("2026-10-16T23:55:00Z")
            h.startSessionCached(H.configA())
            ABAssignment.reportRemoteConfig(.success, value: H.configA(), error: nil)
            for _ in 0..<15 {
                h.clock.advance(minutes: 1)
                h.tick()
            }
            #expect(h.assignments().count == 2)
            #expect(h.assignments()[1].payload["activity_date_utc"] == .string("2026-10-17"))
            #expect(h.assignments()[1].payload["session_id"] == h.assignments()[0].payload["session_id"])
        }

        @Test func backgroundPastMidnightThenResumeSendsOneAndFurtherResumesNone() {
            let h = Harness()
            h.clock.setUtc("2026-10-16T22:00:00Z")
            h.startSessionCached(H.configA())
            h.clock.advance(hours: 4)
            h.resume()
            h.tick()
            h.clock.advance(hours: 1)
            h.resume()
            h.resume()
            #expect(h.assignments().count == 2)
            #expect(h.assignments()[1].payload["activity_date_utc"] == .string("2026-10-17"))
        }

        @Test func dayAlreadyCoveredOnTheDeviceIsNotSentAgainOnDayChange() {
            let h = Harness()
            h.clock.setUtc("2026-10-16T23:00:00Z")
            h.startSessionCached(H.configA())
            h.store.values[AssignmentEngine.dailyKey] = H.experimentA + "|2026-10-17"
            h.clock.advance(hours: 2)
            h.resume()
            h.tick()
            #expect(h.assignments().count == 1)
        }

        @Test func eventQueuedOnDayOneAndSentOnDayTwoKeepsDayOneAndItsTime() throws {
            let h = Harness()
            h.transport.autoStatus = 503
            h.startSessionCached(H.configA())
            h.clock.advance(days: 1)
            h.transport.autoStatus = 202
            h.tick()
            let sent = try #require(h.transport.allEvents.first)
            #expect(sent["eventType"]?.string == "upliftAssignment")
            #expect(sent["customPayload"]?["activity_date_utc"]?.string == "2026-10-16")
            #expect(sent["eventTime"]?.int64 == 1_792_144_800_000, "2026-10-16T10:00:00Z, the time it was logged")
        }

        // MARK: custom ids

        @Test func customIdChangeSendsOneEventAndRepeatsAreSilent() {
            let h = Harness()
            h.startSessionCached(H.configA())
            ABAssignment.addCustomUserId(source: "device_unique_identifier", id: "abc")
            ABAssignment.addCustomUserId(source: "device_unique_identifier", id: "abc")
            #expect(h.assignments().count == 2)
            #expect(h.assignments()[1].payload["custom_user_ids"] == .string("device_unique_identifier=abc"))

            ABAssignment.addCustomUserId(source: "device_unique_identifier", id: "def")
            #expect(h.assignments().count == 3)
            #expect(h.assignments()[2].payload["custom_user_ids"] == .string("device_unique_identifier=def"))
        }

        @Test func customIdsAreEncodedSortedAndOnEveryDailyPing() {
            let h = Harness()
            h.startSessionCached(H.configA())
            ABAssignment.addCustomUserId(source: "player", id: "p,1 x")
            ABAssignment.addCustomUserId(source: "device_unique_identifier", id: "abc=")
            let expected = ABAssignment.EventValue.string("device_unique_identifier=abc%3D,player=p%2C1%20x")
            #expect(h.assignments()[2].payload["custom_user_ids"] == expected)

            h.startSessionCached(H.configA())
            #expect(h.assignments()[3].payload["custom_user_ids"] == expected)
            h.clock.advance(days: 1)
            h.tick()
            #expect(h.assignments()[4].payload["custom_user_ids"] == expected)
        }

        // Unity: EventTests.ACustomIdThatDoesNotFitIsLeftOutWholeNeverCut
        @Test func aCustomIdThatDoesNotFitIsLeftOutWholeNeverCut() {
            let h = Harness()
            h.startSessionCached(H.configA())
            ABAssignment.addCustomUserId(source: "long", id: String(repeating: "x", count: 250))
            ABAssignment.addCustomUserId(source: "player", id: "p-1")
            #expect(h.assignments()[2].payload["custom_user_ids"] == .string("player=p-1"))
            let error =
                "[ABAssignment] Custom user id \"long\" was left out of custom_user_ids: it does not fit in 200 "
                + "characters with the other ids."
            #expect(h.errors.contains(error))
        }

        // Unity: EventTests.CustomIdsBeyondTwoHundredCharactersKeepEveryIncludedPairWhole
        @Test func customIdsBeyondTwoHundredCharactersKeepEveryIncludedPairWhole() throws {
            let h = Harness()
            h.startSessionCached(H.configA())
            var added: [String] = []
            for index in 0..<12 {
                let source = String(format: "source%02d", index)
                let id = "player-id-" + String(index)
                ABAssignment.addCustomUserId(source: source, id: id)
                added.append(source + "=" + id)
            }
            guard case .string(let sent) = try #require(h.assignments().last).payload["custom_user_ids"] else {
                Issue.record("custom_user_ids is not a string")
                return
            }
            #expect(sent.utf16.count <= EventValidation.maxStringLength)
            #expect(!sent.hasSuffix(EventValidation.truncationSuffix))
            let pairs = sent.split(separator: ",").map(String.init)
            #expect(Array(added.prefix(pairs.count)) == pairs, "sorted by source, the first ones that fit")
            #expect(h.errors.contains { $0.contains("\"source11\"") })
        }

        @Test func customIdAddedBeforeTheGroupIsDecidedIsOnTheFirstEvent() {
            let h = Harness()
            h.cacheConfig(H.configA())
            h.newProcess()
            ABAssignment.addCustomUserId(source: "device_unique_identifier", id: "abc")
            #expect(h.assignments().isEmpty)
            _ = ABAssignment.current
            #expect(h.assignments().count == 1)
            #expect(h.assignments()[0].payload["custom_user_ids"] == .string("device_unique_identifier=abc"))

            ABAssignment.addCustomUserId(source: "player", id: "p-1")
            #expect(h.assignments().count == 2)
        }

        @Test func lostLinkEventIsRecoveredByTheNextDailyPing() {
            let h = Harness()
            h.startSessionCached(H.configA())
            ABAssignment.addCustomUserId(source: "device_unique_identifier", id: "abc")
            #expect(h.assignments().count == 2)
            h.sink.sent.removeAll()
            h.clock.advance(days: 1)
            h.tick()
            #expect(h.assignments().count == 1)
            let nextDay = h.assignments()[0]
            #expect(nextDay.payload["activity_date_utc"] == .string("2026-10-17"))
            #expect(nextDay.payload["custom_user_ids"] == .string("device_unique_identifier=abc"))
        }

        @Test func emptyCustomIdIsRejected() {
            let h = Harness()
            h.startSessionCached(H.configA())
            ABAssignment.addCustomUserId(source: "player", id: "")
            ABAssignment.addCustomUserId(source: "", id: "x")
            #expect(h.assignments().count == 1)
            #expect(h.errors.count == 2)
        }

        @Test func failingCustomIdReadIsLoggedAndSendsNothing() {
            let h = Harness()
            h.startSessionCached(H.configA())
            h.store.failKey = AssignmentEngine.customIdsKey
            ABAssignment.addCustomUserId(source: "player", id: "p-1")
            #expect(h.assignments().count == 1)
            #expect(h.errors == ["[ABAssignment] AddCustomUserId failed: InvalidOperationException: storage failure"])
        }

        // MARK: upliftConfigFetch

        @Test func successfulFetchSendsReceivedWithLatency() {
            let h = Harness()
            let result = h.startSessionCached(H.configA())
            h.clock.advance(milliseconds: 2140)
            ABAssignment.reportRemoteConfig(.success, value: H.configB(), error: nil)
            let event = h.configFetches()[0]
            #expect(event.payload["rc_received"] == .bool(true))
            #expect(event.payload["fetch_status"] == .string("success"))
            #expect(event.payload["fetch_latency_ms"] == .integer(2140))
            #expect(event.payload["session_id"] == .string(result.sessionId))
            #expect(event.payload["activity_date_utc"] == .string("2026-10-16"))
            #expect(event.payload["error"] == nil)
        }

        @Test(
            arguments: [
                (ABAssignment.RemoteConfigStatus.success, nil, "missing"),
                (.success, "", "missing"),
                (.fetchFailed, nil, "fetch_failed"),
                (.activationFailed, nil, "activation_failed"),
                (.success, "{\"experiment_id\":\"x\"}", "invalid"),
            ] as [(ABAssignment.RemoteConfigStatus, String?, String)])
        func failedOutcomesAreDistinct(status: ABAssignment.RemoteConfigStatus, value: String?, expected: String) {
            let h = Harness()
            h.startSession()
            ABAssignment.reportRemoteConfig(status, value: value, error: "some error")
            let event = h.configFetches()[0]
            #expect(event.payload["rc_received"] == .bool(false))
            #expect(event.payload["fetch_status"] == .string(expected))
            #expect(event.payload["error"] != nil)
            #expect(h.store.values[AssignmentEngine.configKey] == nil)
        }

        @Test func timeoutAfterTenSecondsThenAtMostOneLateResult() {
            let h = Harness()
            h.startSessionCached(H.configA())
            h.clock.advance(milliseconds: 9999)
            h.tick()
            #expect(h.configFetches().isEmpty)
            h.clock.advance(milliseconds: 1)
            h.tick()
            h.tick()
            #expect(h.configFetches().count == 1)
            #expect(h.configFetches()[0].payload["fetch_status"] == .string("timeout"))

            ABAssignment.reportRemoteConfig(.success, value: H.configB(), error: nil)
            ABAssignment.reportRemoteConfig(.success, value: H.configB(), error: nil)
            #expect(h.configFetches().count == 2)
            #expect(h.configFetches()[1].payload["fetch_status"] == .string("success"))
            #expect(h.startSession().experimentId == H.experimentB, "a late valid value is still cached")
        }

        // A process launched in the background starts the session at the first library call, but the 10 s fetch window
        // starts when the app first comes to the foreground, as a Unity player starts in the foreground. Android: same
        // rule and test.
        @Test func fetchWindowStartsAtTheFirstForeground() {
            let h = Harness()
            h.newProcess()
            _ = ABAssignment.userId
            h.clock.advance(milliseconds: 60_000)
            h.resume()
            h.tick()
            #expect(h.configFetches().isEmpty, "no timeout when the app is opened")
            h.clock.advance(milliseconds: 1_000)
            ABAssignment.reportRemoteConfig(.success, value: H.configA(), error: nil)
            #expect(h.configFetches().count == 1)
            #expect(h.configFetches()[0].payload["fetch_status"] == .string("success"))
            #expect(
                h.configFetches()[0].payload["fetch_latency_ms"] == .integer(1_000), "latency from the first foreground"
            )
            #expect(ABAssignment.current.configSource == .remoteThisSession)
        }

        // The timeout counts from the first foreground; a later pause and resume does not start it again. Unity and
        // Android: same rule and test.
        @Test func timeoutCountsFromTheFirstForeground() {
            let h = Harness()
            h.newProcess()
            _ = ABAssignment.userId
            h.clock.advance(milliseconds: 60_000)
            h.resume()
            h.clock.advance(milliseconds: 5_000)
            h.pause()
            h.resume()
            h.clock.advance(milliseconds: 4_999)
            h.tick()
            #expect(h.configFetches().isEmpty)
            h.clock.advance(milliseconds: 1)
            h.tick()
            #expect(h.configFetches().count == 1)
            #expect(h.configFetches()[0].payload["fetch_status"] == .string("timeout"))
            #expect(h.configFetches()[0].payload["fetch_latency_ms"] == .integer(10_000))
        }

        @Test func secondFetchResultWithoutTimeoutSendsNoSecondEvent() {
            let h = Harness()
            h.startSessionCached(H.configA())
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "throttled")
            ABAssignment.reportRemoteConfig(.success, value: H.configB(), error: nil)
            h.clock.advance(seconds: 20)
            h.tick()
            #expect(h.configFetches().count == 1)
        }

        // MARK: consent status

        @Test func everyEventCarriesTheConsentStatusAtSendTime() {
            let h = Harness()
            h.transport.autoStatus = 503
            h.startSessionCached(H.configA())
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            ABAssignment.reportAdsInit(.skippedLowMemory)
            ABAssignment.setConsentStatus(.granted)
            h.transport.autoStatus = 202
            h.clock.advance(minutes: 10)
            h.flush()
            let events = h.transport.last.events
            #expect(events.count == 3)
            for event in events {
                #expect(event["customPayload"]?["consent_status"]?.string == "granted")
            }
            for event in h.sink.sent {
                #expect(event.payload["consent_status"] == .string("unknown"), "\(event.name)")
            }
        }

        @Test func eventsAreSentWhateverTheConsentStatus() {
            let h = Harness()
            h.newProcess()
            ABAssignment.setConsentStatus(.denied)
            h.cacheConfig(H.configA())
            _ = ABAssignment.current
            #expect(h.assignments().count == 1)
            #expect(h.assignments()[0].payload["consent_status"] == .string("denied"))
            #expect(ABAssignment.current.group != .unassigned, "consent never changes the group")
        }

        @Test func consentStatusIsPersistedAndUnknownClearsIt() {
            let h = Harness()
            h.newProcess()
            ABAssignment.setConsentStatus(.granted)
            h.startSessionCached(H.configA())
            #expect(h.assignments()[0].payload["consent_status"] == .string("granted"))

            ABAssignment.setConsentStatus(.unknown)
            #expect(h.store.values[AssignmentEngine.consentKey] == nil)
            h.startSession()
            #expect(h.assignments()[1].payload["consent_status"] == .string("unknown"))
        }

        // MARK: upliftAdsInit

        @Test func startedThenSucceededSendsOneSuccess() {
            let h = Harness()
            h.setUserId(H.findUserId(H.experimentA, 5000, .metica))
            let result = h.startSessionCached(H.configA())
            ABAssignment.reportAdsInit(.started)
            h.clock.advance(milliseconds: 3120)
            ABAssignment.reportAdsInit(.succeeded, meticaInternalGroup: "TRIAL", forcedHoldout: false)

            #expect(h.adsInits().count == 1)
            let event = h.adsInits()[0]
            #expect(event.payload["session_id"] == .string(result.sessionId))
            #expect(event.payload["experiment_id"] == .string(H.experimentA))
            #expect(event.payload["group"] == .string(result.label))
            #expect(event.payload["network"] == .string("metica"))
            #expect(event.payload["outcome"] == .string("success"))
            #expect(event.payload["elapsed_ms"] == .integer(3120))
            #expect(event.payload["metica_internal_group"] == .string("TRIAL"))
            #expect(event.payload["forced_holdout"] == .bool(false))
        }

        @Test func forcedHoldoutIsATypedBool() {
            let h = Harness()
            h.startSessionCached(H.configA())
            ABAssignment.reportAdsInit(.started)
            ABAssignment.reportAdsInit(.succeeded, meticaInternalGroup: "HOLDOUT", forcedHoldout: true)
            #expect(h.adsInits()[0].payload["forced_holdout"] == .bool(true))
        }

        @Test func startedThenFailedSendsFailedWithError() {
            let h = Harness()
            h.startSessionCached(H.configA())
            ABAssignment.reportAdsInit(.started)
            ABAssignment.reportAdsInit(.failed, error: "init threw", meticaInternalGroup: "TRIAL", forcedHoldout: true)
            let event = h.adsInits()[0]
            #expect(event.payload["outcome"] == .string("failed"))
            #expect(event.payload["error"] == .string("init threw"))
            #expect(event.payload["metica_internal_group"] == nil, "only recorded on success")
            #expect(event.payload["forced_holdout"] == nil)
        }

        @Test func pendingTimeoutAfterThirtySecondsThenExactlyOneLateOutcome() {
            let h = Harness()
            h.setUserId(H.findUserId(H.experimentA, 5000, .metica))
            h.startSessionCached(H.configA())
            ABAssignment.reportRemoteConfig(.success, value: nil, error: nil)
            ABAssignment.reportAdsInit(.started)
            h.clock.advance(milliseconds: 29999)
            h.tick()
            #expect(h.adsInits().isEmpty)
            h.clock.advance(milliseconds: 1)
            h.tick()
            h.tick()
            #expect(h.adsInits().count == 1)
            #expect(h.adsInits()[0].payload["outcome"] == .string("pending_timeout"))
            #expect(h.adsInits()[0].payload["network"] == .string("metica"))

            ABAssignment.reportAdsInit(.succeeded, meticaInternalGroup: "TRIAL", forcedHoldout: false)
            ABAssignment.reportAdsInit(.failed, error: "late")
            #expect(h.adsInits().count == 2)
            #expect(h.adsInits()[1].payload["outcome"] == .string("success"))
        }

        @Test func sessionEndingBeforeAnOutcomeSendsNoAdsInitEvent() {
            let h = Harness()
            h.startSessionCached(H.configA())
            ABAssignment.reportAdsInit(.started)
            h.clock.advance(seconds: 5)
            h.tick()
            h.startSessionCached(H.configA())
            h.clock.advance(seconds: 40)
            h.tick()
            #expect(h.adsInits().isEmpty)
        }

        @Test func lowMemorySkipWithoutStartedIsReported() {
            let h = Harness()
            h.setUserId(H.findUserId(H.experimentA, 5000, .baseline))
            h.startSessionCached(H.configA())
            ABAssignment.reportAdsInit(.skippedLowMemory)
            let event = h.adsInits()[0]
            #expect(event.payload["outcome"] == .string("skipped_low_memory"))
            #expect(event.payload["network"] == .string("applovin"))
            #expect(event.payload["elapsed_ms"] == .integer(0))
        }

        @Test func skippedLowMemoryThenStartedThenSucceededSendsBothOutcomes() {
            let h = Harness()
            h.startSessionCached(H.configA())
            ABAssignment.reportAdsInit(.started)
            ABAssignment.reportAdsInit(.skippedLowMemory)
            ABAssignment.reportAdsInit(.started)
            h.clock.advance(milliseconds: 1500)
            ABAssignment.reportAdsInit(.succeeded, meticaInternalGroup: "TRIAL", forcedHoldout: false)

            #expect(h.adsInits().count == 2, "skipped_low_memory must not block the real outcome")
            #expect(h.adsInits()[0].payload["outcome"] == .string("skipped_low_memory"))
            #expect(h.adsInits()[1].payload["outcome"] == .string("success"))
            #expect(
                h.adsInits()[1].payload["elapsed_ms"] == .integer(1500), "elapsed is measured from the second Started")
        }

        @Test func pendingTimeoutWorksForTheAttemptAfterSkippedLowMemory() {
            let h = Harness()
            h.startSessionCached(H.configA())
            ABAssignment.reportAdsInit(.started)
            ABAssignment.reportAdsInit(.skippedLowMemory)
            ABAssignment.reportAdsInit(.started)
            h.clock.advance(milliseconds: 29999)
            h.tick()
            #expect(h.adsInits().count == 1)
            h.clock.advance(milliseconds: 1)
            h.tick()
            h.tick()
            #expect(h.adsInits().count == 2, "the retry attempt can time out")
            #expect(h.adsInits()[1].payload["outcome"] == .string("pending_timeout"))
            #expect(
                h.adsInits()[1].payload["elapsed_ms"] == .integer(30000), "the timeout counts from the second Started")
        }

        @Test func repeatedLowMemorySkipsAllowOnlyOneRetry() {
            let h = Harness()
            h.startSessionCached(H.configA())
            ABAssignment.reportAdsInit(.started)
            ABAssignment.reportAdsInit(.skippedLowMemory)
            ABAssignment.reportAdsInit(.started)
            ABAssignment.reportAdsInit(.skippedLowMemory)
            ABAssignment.reportAdsInit(.started)
            ABAssignment.reportAdsInit(.succeeded, meticaInternalGroup: "TRIAL", forcedHoldout: false)

            #expect(h.adsInits().count == 2, "one retry after the first skip, then nothing more")
            #expect(h.adsInits()[0].payload["outcome"] == .string("skipped_low_memory"))
            #expect(h.adsInits()[1].payload["outcome"] == .string("skipped_low_memory"))
        }

        @Test func startedTwiceWithoutSkipIgnoresTheSecond() {
            let h = Harness()
            h.startSessionCached(H.configA())
            ABAssignment.reportAdsInit(.started)
            h.clock.advance(milliseconds: 1000)
            ABAssignment.reportAdsInit(.started)
            h.clock.advance(milliseconds: 500)
            ABAssignment.reportAdsInit(.succeeded, meticaInternalGroup: "TRIAL", forcedHoldout: false)

            #expect(h.adsInits().count == 1)
            #expect(h.adsInits()[0].payload["elapsed_ms"] == .integer(1500), "elapsed counts from the first Started")
            #expect(h.warnings.contains { $0.contains("Started was reported twice") })
        }

        @Test func startedAfterFailedIsIgnored() {
            let h = Harness()
            h.startSessionCached(H.configA())
            ABAssignment.reportAdsInit(.started)
            ABAssignment.reportAdsInit(.failed, error: "init threw")
            ABAssignment.reportAdsInit(.started)
            ABAssignment.reportAdsInit(.succeeded, meticaInternalGroup: "TRIAL", forcedHoldout: false)

            #expect(h.adsInits().count == 1, "only a skip allows a new attempt")
            #expect(h.adsInits()[0].payload["outcome"] == .string("failed"))
        }

        @Test func secondOutcomeIsIgnored() {
            let h = Harness()
            h.startSessionCached(H.configA())
            ABAssignment.reportAdsInit(.started)
            ABAssignment.reportAdsInit(.succeeded, meticaInternalGroup: "TRIAL", forcedHoldout: false)
            ABAssignment.reportAdsInit(.succeeded, meticaInternalGroup: "TRIAL", forcedHoldout: false)

            #expect(h.adsInits().count == 1)
            #expect(h.adsInits()[0].payload["outcome"] == .string("success"))
        }

        @Test func skipWithoutStartedThenStartedAndSucceededSendsBothOutcomes() {
            let h = Harness()
            h.startSessionCached(H.configA())
            ABAssignment.reportAdsInit(.skippedLowMemory)
            ABAssignment.reportAdsInit(.started)
            h.clock.advance(milliseconds: 700)
            ABAssignment.reportAdsInit(.succeeded, meticaInternalGroup: "TRIAL", forcedHoldout: false)

            #expect(h.adsInits().count == 2)
            #expect(h.adsInits()[0].payload["outcome"] == .string("skipped_low_memory"))
            #expect(h.adsInits()[1].payload["outcome"] == .string("success"))
            #expect(h.adsInits()[1].payload["elapsed_ms"] == .integer(700))
        }

        @Test func assignedGroupIsOnAdsInitEventsUnderKillSwitch() {
            let h = Harness()
            h.setUserId(H.findUserId(H.experimentA, 5000, .metica))
            h.startSessionCached(H.configA(enabled: false))
            ABAssignment.reportAdsInit(.started)
            ABAssignment.reportAdsInit(.succeeded)
            #expect(h.adsInits()[0].payload["group"] == .string("metica"))
            #expect(h.adsInits()[0].payload["network"] == .string("applovin"))
            #expect(h.assignments()[0].payload["metica_route"] == .bool(false))
        }
    }
}
