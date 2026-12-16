import Foundation
import Testing

@testable import ABAssignmentKit

extension SharedEngineSuite {
    @MainActor
    @Suite struct AssignmentTests {
        private typealias H = Harness

        // MARK: user id

        @Test func firstRunGeneratesAndPersistsUserId() {
            let h = Harness()
            let first = h.startSession(H.configA())
            #expect(first.userId.count == 32)
            #expect(first.userId == h.store.values[AssignmentEngine.userIdKey])

            let second = h.startSession()
            #expect(second.userId == first.userId)
            #expect(second.sessionId != first.sessionId)
        }

        @Test func userIdIsAvailableWithoutDecidingTheGroup() {
            let h = Harness()
            h.newProcess()
            let userId = ABAssignment.userId
            #expect(userId.count == 32)
            #expect(ABAssignment.currentIfDecided == nil)
            #expect(h.assignments().isEmpty)

            ABAssignment.reportRemoteConfig(.success, value: H.configA(), error: nil)
            let result = ABAssignment.current
            #expect(result.userId == userId)
            #expect(result.configSource == .remoteThisSession)
        }

        @Test func newInstallGetsNewUserIdAndIndependentDraw() {
            let h = Harness()
            let first = h.startSession(H.configA())
            h.store = FakeStore()
            let reinstalled = h.startSession(H.configA())
            #expect(reinstalled.userId != first.userId)
            #expect(
                reinstalled.bucket == Bucketing.bucket(bucketingExperimentId: H.experimentA, userId: reinstalled.userId)
            )
        }

        // MARK: when the group is decided

        @Test func firstSessionIsAssignedFromAValueThatArrivesBeforeTheGroupIsNeeded() {
            let h = Harness()
            let result = h.startSession(H.configA())
            #expect(result.experimentId == H.experimentA)
            #expect(result.configSource == .remoteThisSession)
            #expect(result.meticaPercentageBasisPoints == 5000)
            #expect(result.enabled)
            #expect(result.isNewAssignment)

            let next = h.startSession()
            #expect(next.configSource == .cachedRemote)
            #expect(next.group == result.group)
            #expect(!next.isNewAssignment)
        }

        @Test func firstSessionIsUnassignedWhenTheGroupIsNeededBeforeAnyValue() {
            let h = Harness()
            let result = h.startSession()
            #expect(result.group == .unassigned)
            #expect(result.label == "unassigned")
            #expect(result.configSource == .unassignedWaiting)
            #expect(!result.runMetica)
            #expect(result.experimentId.isEmpty)
            #expect(result.bucket == -1)
            #expect(result.userId.count == 32)
            #expect(ABAssignment.tagPlacement("AdBreak") == "unassigned|AdBreak")

            ABAssignment.reportRemoteConfig(.success, value: H.configA(), error: nil)
            #expect(ABAssignment.current == result)
            #expect(ABAssignment.current.group == .unassigned)

            let next = h.startSession()
            #expect(next.experimentId == H.experimentA)
            #expect(next.configSource == .cachedRemote)
        }

        @Test func offlineInstallStaysUnassignedUntilAValueArrivesInTime() {
            let h = Harness()
            h.newProcess()
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            #expect(ABAssignment.current.configSource == .unassignedWaiting)

            h.newProcess()
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            #expect(ABAssignment.current.group == .unassigned)

            let online = h.startSession(H.configA())
            #expect(online.configSource == .remoteThisSession)
            #expect(online.experimentId == H.experimentA)
        }

        @Test func aFreshValueBeforeTheGroupIsNeededWinsOverTheCache() {
            let h = Harness()
            h.startSession(H.configA())
            let result = h.startSession(H.configB())
            #expect(result.experimentId == H.experimentB)
            #expect(result.configSource == .remoteThisSession)
        }

        @Test func reportingTheFetchDoesNotDecideTheGroup() {
            let h = Harness()
            h.newProcess()
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            #expect(h.assignments().isEmpty)
            #expect(h.configFetches().count == 1)
            #expect(ABAssignment.currentIfDecided == nil)

            ABAssignment.reportAdsInit(.started)
            #expect(ABAssignment.currentIfDecided?.configSource == .unassignedWaiting)
            #expect(h.assignments().count == 1)
        }

        @Test func tagPlacementDecidesTheGroupOnFirstUse() {
            let h = Harness()
            h.setUserId(H.findUserId(H.experimentA, 5000, .metica))
            h.newProcess()
            ABAssignment.reportRemoteConfig(.success, value: H.configA(), error: nil)
            #expect(ABAssignment.tagPlacement("MissionComplete") == "metica|MissionComplete")
            #expect(ABAssignment.currentIfDecided != nil)
        }

        @Test func everyReadReturnsTheSameSession() {
            let h = Harness()
            let first = h.startSession(H.configA())
            #expect(ABAssignment.current == first)
            #expect(h.assignments().count == 1)
        }

        @Test func storageFailureIsUnassignedWithAnError() {
            let h = Harness()
            h.store.failKey = AssignmentEngine.userIdKey
            let result = h.startSession(H.configA())
            #expect(result.group == .unassigned)
            #expect(result.configSource == .unassignedError)
            #expect(!h.errors.isEmpty)
        }

        // MARK: determinism, cache and experiments

        @Test func groupIsAPureFunctionOfUserAndExperiment() {
            let h = Harness()
            h.setUserId("user-1")
            let first = h.startSession(H.configA())
            #expect(first.bucket == Bucketing.bucket(bucketingExperimentId: H.experimentA, userId: "user-1"))
            #expect(first.group == Bucketing.group(bucket: first.bucket, meticaPercentageBasisPoints: 5000))
            #expect(first.runMetica == (first.group == .metica))

            h.store.values[AssignmentEngine.enrollmentKey] = nil
            let again = h.startSession(H.configA())
            #expect(again.group == first.group)
            #expect(again.bucket == first.bucket)
            #expect(again.isNewAssignment)
        }

        @Test func valueReceivedAfterTheGroupIsDecidedAppliesFromTheNextSession() {
            let h = Harness()
            h.startSession(H.configA())
            ABAssignment.reportRemoteConfig(.success, value: H.configB(), error: nil)
            #expect(ABAssignment.current.experimentId == H.experimentA, "no change mid-session")

            let next = h.startSession()
            #expect(next.experimentId == H.experimentB)
            #expect(next.configSource == .cachedRemote)
            #expect(next.meticaPercentageBasisPoints == 9000)
            #expect(next.isNewAssignment)
        }

        @Test(
            arguments: [
                (ABAssignment.RemoteConfigStatus.success, nil),
                (.fetchFailed, nil),
                (.activationFailed, nil),
                (
                    .success,
                    "{\"experiment_id\":\"studio_mygame-20261021-10\",\"metica_percentage\":20,\"enabled\":true}"
                ),
                (.success, "not json"),
            ] as [(ABAssignment.RemoteConfigStatus, String?)])
        func missingFailedOrInvalidBeforeTheGroupIsNeededUsesTheCache(
            status: ABAssignment.RemoteConfigStatus, value: String?
        ) {
            let h = Harness()
            h.cacheConfig(H.configB())
            h.newProcess()
            ABAssignment.reportRemoteConfig(status, value: value, error: "error")
            let result = ABAssignment.current
            #expect(result.experimentId == H.experimentB)
            #expect(result.configSource == .cachedRemote)
            #expect(h.startSession().experimentId == H.experimentB, "the cache is unchanged")
        }

        @Test func invalidValueWithoutCacheLeavesTheSessionUnassigned() {
            let h = Harness()
            let result = h.startSession("{\"experiment_id\":\"bad\"}")
            #expect(result.group == .unassigned)
            #expect(result.configSource == .unassignedWaiting)
            #expect(h.configFetches()[0].payload["fetch_status"] == .string("invalid"))
            #expect(!h.warnings.isEmpty)
        }

        @Test func unreadableCacheIsIgnored() {
            let h = Harness()
            h.store.values[AssignmentEngine.configKey] = "{garbage"
            #expect(h.startSession().configSource == .unassignedWaiting)
            #expect(h.startSession(H.configA()).configSource == .remoteThisSession)
        }

        @Test func cachedValueAppliesNextSessionEvenOffline() {
            let h = Harness()
            let user = H.findUserId(H.experimentA, 5000, .metica)
            h.setUserId(user)
            let one = h.startSession(H.configA())
            ABAssignment.reportRemoteConfig(.success, value: H.configB(enabled: false), error: nil)

            h.newProcess()
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "offline")
            let two = ABAssignment.current
            #expect(two.experimentId == H.experimentB)
            let bucketB = Bucketing.bucket(bucketingExperimentId: H.experimentB, userId: user)
            #expect(two.group == Bucketing.group(bucket: bucketB, meticaPercentageBasisPoints: 9000))
            #expect(one.runMetica)
            #expect(!two.runMetica, "kill switch in B")
            #expect(h.assignments()[1].payload["metica_route"] == .bool(false))
        }

        @Test(arguments: [
            (ABAssignment.Group.metica, ABAssignment.Group.metica),
            (.baseline, .metica),
            (.baseline, .baseline),
        ])
        func rampKeepsTheBucketAndMovesOnlyBaselineBelowTheNewShare(
            before: ABAssignment.Group, after: ABAssignment.Group
        ) {
            let h = Harness()
            let user = H.findRampUserId(before, after)
            h.setUserId(user)
            let a = h.startSession(H.configA())
            ABAssignment.reportRemoteConfig(
                .success, value: H.rampConfig(H.experimentB, "90", H.experimentA), error: nil)
            let b = h.startSession()

            #expect(a.group == before)
            #expect(b.group == after)
            #expect(b.experimentId == H.experimentB)
            #expect(b.meticaPercentageBasisPoints == 9000)
            #expect(b.bucket == a.bucket)
            #expect(b.isNewAssignment)
            #expect(h.assignments()[1].payload["experiment_id"] == .string(H.experimentB))
            #expect(h.assignments()[1].payload["config_source"] == .string("cached_remote"))
            #expect(h.assignments()[1].payload["bucketing_experiment_id"] == .string(H.experimentA))
            #expect(
                h.assignments()[1].payload["bucket"]
                    == .integer(Int64(Bucketing.bucket(bucketingExperimentId: H.experimentA, userId: user))))
        }

        @Test func rampWithTheKillSwitchKeepsTheBucketAndGroupButRoutesNoDevice() {
            let h = Harness()
            h.setUserId(H.findRampUserId(.baseline, .metica))
            let a = h.startSession(H.configA())
            #expect(a.group == .baseline)
            ABAssignment.reportRemoteConfig(
                .success, value: H.rampConfig(H.experimentB, "90", H.experimentA, enabled: false), error: nil)

            let disabled = h.startSession()
            #expect(disabled.group == .metica, "the ramp moved the device")
            #expect(disabled.bucket == a.bucket)
            #expect(!disabled.enabled)
            #expect(!disabled.runMetica, "the kill switch routes no device to Metica")
            let disabledEvent = h.assignments()[h.assignments().count - 1]
            #expect(disabledEvent.payload["group"] == .string("metica"))
            #expect(disabledEvent.payload["metica_route"] == .bool(false))
            #expect(disabledEvent.payload["bucketing_experiment_id"] == .string(H.experimentA))
            #expect(disabledEvent.payload["bucket"] == .integer(Int64(a.bucket)))
            ABAssignment.reportRemoteConfig(
                .success, value: H.rampConfig(H.experimentB, "90", H.experimentA), error: nil)

            let enabled = h.startSession()
            #expect(enabled.group == .metica)
            #expect(enabled.bucket == a.bucket)
            #expect(enabled.runMetica)
        }

        @Test(arguments: [
            (ABAssignment.Group.baseline, ABAssignment.Group.metica, "metica", ABAssignment.Group.baseline, false),
            (.baseline, .baseline, "baseline", .metica, true),
        ])
        func rampWithTheDebugOverrideKeepsTheRampedGroupAndChangesOnlyTheRoute(
            before: ABAssignment.Group, after: ABAssignment.Group, label: String, forced: ABAssignment.Group,
            runMetica: Bool
        ) {
            let h = Harness()
            h.setUserId(H.findRampUserId(before, after))
            let a = h.startSession(H.configA())
            #expect(a.group == before)
            ABAssignment.setDebugOverride(forced)
            ABAssignment.reportRemoteConfig(
                .success, value: H.rampConfig(H.experimentB, "90", H.experimentA), error: nil)

            let b = h.startSession()
            #expect(b.group == after, "the group comes from the kept bucket")
            #expect(b.bucket == a.bucket)
            #expect(b.runMetica == runMetica, "the override decides the route")
            let assignment = h.assignments()[h.assignments().count - 1]
            #expect(b.label == label)
            #expect(assignment.payload["group"] == .string(label))
            #expect(assignment.payload["metica_route"] == .bool(runMetica))
            #expect(assignment.payload["bucketing_experiment_id"] == .string(H.experimentA))
        }

        @Test func rampNeverMovesAMeticaDeviceToBaseline() {
            for index in 0..<10_000 {
                let bucket = Bucketing.bucket(bucketingExperimentId: H.experimentA, userId: "user-" + String(index))
                if Bucketing.group(bucket: bucket, meticaPercentageBasisPoints: 5000) == .metica {
                    #expect(Bucketing.group(bucket: bucket, meticaPercentageBasisPoints: 9000) == .metica)
                }
            }
        }

        @Test func aToBToARestoresTheOriginalGroup() {
            let h = Harness()
            let user = H.findUserId(H.experimentA, 5000, .baseline)
            h.setUserId(user)
            let a1 = h.startSession(H.configA())
            ABAssignment.reportRemoteConfig(.success, value: H.configB(), error: nil)
            let b = h.startSession()
            ABAssignment.reportRemoteConfig(.success, value: H.configA(), error: nil)
            let a2 = h.startSession()

            #expect(a1.group == .baseline)
            let bucketB = Bucketing.bucket(bucketingExperimentId: H.experimentB, userId: user)
            #expect(b.group == Bucketing.group(bucket: bucketB, meticaPercentageBasisPoints: 9000))
            #expect(a2.group == a1.group)
            #expect(a2.bucket == a1.bucket)
            #expect(!a2.isNewAssignment)
        }

        @Test func twoDevicesWithDifferentCachesReportTheirOwnExperiment() {
            let h = Harness()
            h.startSession(H.configA())
            ABAssignment.reportRemoteConfig(.success, value: H.configB(), error: nil)
            let one = h.startSession()

            h.store = FakeStore()
            let two = h.startSession(H.configA())

            #expect(one.experimentId == H.experimentB)
            let bucketOne = Bucketing.bucket(bucketingExperimentId: H.experimentB, userId: one.userId)
            #expect(one.group == Bucketing.group(bucket: bucketOne, meticaPercentageBasisPoints: 9000))
            #expect(two.experimentId == H.experimentA)
            let bucketTwo = Bucketing.bucket(bucketingExperimentId: H.experimentA, userId: two.userId)
            #expect(two.group == Bucketing.group(bucket: bucketTwo, meticaPercentageBasisPoints: 5000))
        }

        // MARK: kill switch

        @Test func killSwitchEnableDisableEnableKeepsGroupAndLabel() {
            let h = Harness()
            h.setUserId(H.findUserId(H.experimentA, 5000, .metica))

            let enabled = h.startSession(H.configA())
            #expect(enabled.runMetica)
            ABAssignment.reportRemoteConfig(.success, value: H.configA(enabled: false), error: nil)
            #expect(ABAssignment.current.runMetica, "not mid-session")

            let disabled = h.startSession()
            #expect(disabled.group == .metica)
            #expect(disabled.label == "metica")
            #expect(!disabled.enabled)
            #expect(!disabled.runMetica)
            #expect(ABAssignment.tagPlacement("MissionComplete") == "metica|MissionComplete")
            let ping = h.assignments()[h.assignments().count - 1]
            #expect(ping.payload["group"] == .string("metica"))
            #expect(ping.payload["metica_route"] == .bool(false))
            ABAssignment.reportRemoteConfig(.success, value: H.configA(enabled: true), error: nil)

            let reenabled = h.startSession()
            #expect(reenabled.group == .metica)
            #expect(reenabled.runMetica)
            #expect(reenabled.bucket == enabled.bucket)
            #expect(h.assignments()[h.assignments().count - 1].payload["metica_route"] == .bool(true))
        }

        @Test func killSwitchReceivedBeforeTheGroupIsNeededAppliesInTheSameSession() {
            let h = Harness()
            h.setUserId(H.findUserId(H.experimentA, 5000, .metica))
            h.startSession(H.configA())
            let result = h.startSession(H.configA(enabled: false))
            #expect(result.group == .metica)
            #expect(!result.runMetica)
        }

        @Test func killSwitchWinsOverTheDebugOverride() {
            let h = Harness()
            h.setUserId(H.findUserId(H.experimentA, 5000, .baseline))
            h.startSession(H.configA())
            ABAssignment.setDebugOverride(.metica)

            let disabled = h.startSession(H.configA(enabled: false))
            #expect(!disabled.enabled)
            #expect(!disabled.runMetica, "the kill switch wins over the debug override")
            #expect(h.assignments()[h.assignments().count - 1].payload["metica_route"] == .bool(false))

            let enabled = h.startSession(H.configA())
            #expect(enabled.runMetica, "the override still applies when enabled is true")
        }

        @Test func killSwitchOverDebugOverrideIsLogged() {
            let h = Harness()
            h.startSession(H.configA())
            ABAssignment.setDebugOverride(.metica)
            h.logs.clear()

            h.startSession(H.configA(enabled: false))
            #expect(
                h.warnings.contains { $0.contains("Debug override ignored") && $0.contains("kill switch") },
                "QA can see why the override did nothing")
        }

        // MARK: debug override, placement tags, threading, custom ids

        @Test func debugOverrideChangesRouteFromNextSessionButNotGroupOrLabel() {
            let h = Harness()
            h.setUserId(H.findUserId(H.experimentA, 5000, .baseline))
            h.startSession(H.configA())
            ABAssignment.setDebugOverride(.metica)
            #expect(!ABAssignment.current.runMetica, "not mid-session")

            let overridden = h.startSession()
            #expect(overridden.runMetica)
            #expect(overridden.group == .baseline)
            #expect(ABAssignment.tagPlacement("AdBreak") == "baseline|AdBreak")

            ABAssignment.setDebugOverride(nil)
            #expect(!h.startSession().runMetica)
        }

        @Test func tagPlacementFormats() {
            let h = Harness()
            h.setUserId(H.findUserId(H.experimentA, 5000, .metica))
            h.startSession(H.configA())
            #expect(ABAssignment.tagPlacement(nil) == "metica|none")
            #expect(ABAssignment.tagPlacement("") == "metica|none")
            #expect(
                ABAssignment.tagPlacement("UnlockTruckOnMissionComplete") == "metica|UnlockTruckOnMissionComplete")
            #expect(ABAssignment.tagPlacement("metica|banner") == "metica|banner")
            #expect(ABAssignment.tagPlacement("baseline|banner") == "baseline|banner")
            #expect(ABAssignment.tagPlacement("unassigned|x") == "unassigned|x")
        }

        @Test func tagPlacementAndCurrentAreSafeOffTheMainThreadOnceDecided() {
            let h = Harness()
            let user = H.findUserId(H.experimentA, 5000, .metica)
            h.setUserId(user)
            h.startSession(H.configA())
            let (tag, userId) = runOnNewThread {
                (ABAssignment.tagPlacement("2XCoins"), ABAssignment.currentIfDecided?.userId)
            }
            #expect(tag == "metica|2XCoins")
            #expect(userId == user)
        }

        @Test func offThreadUseBeforeTheGroupIsDecidedDoesNotDecideIt() {
            let h = Harness()
            h.newProcess()
            #expect(!ABAssignment.userId.isEmpty)
            let tag = runOnNewThread { ABAssignment.tagPlacement("2XCoins") }
            #expect(tag == "unassigned|2XCoins")
            #expect(ABAssignment.currentIfDecided == nil)
            #expect(h.errors.count == 1)
            #expect(h.errors.first?.contains("not decided yet") == true, "the group was not decided")
            #expect(h.errors.first?.contains("Read Current") == true, "the error says what to do")
            #expect(h.errors.first?.contains("main thread") == true)
        }

        @Test func customIdsNeverChangeGroupBucketOrUserId() {
            let h = Harness()
            h.newProcess()
            ABAssignment.reportRemoteConfig(.success, value: H.configA(), error: nil)
            ABAssignment.addCustomUserId(source: "device_unique_identifier", id: "before-decision")
            let before = ABAssignment.current
            ABAssignment.addCustomUserId(source: "player", id: "p-1")
            let next = h.startSession()
            #expect(next.userId == before.userId)
            #expect(next.group == before.group)
            #expect(next.bucket == before.bucket)
        }

        @Test func datesUseUtc() {
            let h = Harness()
            h.clock.setUtc("2026-10-16T23:59:00Z")
            h.startSession(H.configA())
            #expect(h.assignments()[0].payload["activity_date_utc"] == .string("2026-10-16"))
        }
    }
}
