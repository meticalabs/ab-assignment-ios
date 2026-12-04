import Foundation
import Testing

@testable import ABAssignmentKit

extension SharedEngineSuite {
    /// App lifecycle through the public API: relaunch over UserDefaults, process death, offline and threads.
    @MainActor
    @Suite struct LifecycleTests {
        private typealias H = Harness

        private func launch(_ h: Harness, _ defaults: UserDefaults) {
            ABAssignment.resetForTests(
                store: UserDefaultsStore(defaults: defaults), clock: h.clock, transport: h.transport, platform: "ios",
                appVersion: H.version)
            h.subscribeSink()
            ABAssignment.initialize(ABAssignment.Options(appId: H.appId, apiKey: H.apiKey))
        }

        private func queuedIds(_ defaults: UserDefaults) throws -> [String] {
            let stored = try #require(defaults.string(forKey: EventQueue.storeKey))
            guard case .array(let items) = try JSON.parse(stored) else {
                Issue.record("stored queue is not an array")
                return []
            }
            return items.compactMap { $0["id"]?.string }
        }

        @Test func relaunchKeepsUserIdCachedConfigConsentAndQueuedEvents() throws {
            try withDefaultsSuite { defaults in
                let h = Harness()
                h.transport.autoStatus = 503
                launch(h, defaults)
                ABAssignment.setConsentStatus(.granted)
                ABAssignment.reportRemoteConfig(.success, value: H.configA(), error: nil)
                let first = ABAssignment.current
                #expect(first.configSource == .remoteThisSession)
                let queued = try queuedIds(defaults)
                #expect(queued.count == 2)

                h.transport.autoStatus = 202
                h.transport.requests.removeAll()
                launch(h, defaults)
                #expect(ABAssignment.userId == first.userId)
                let second = ABAssignment.current
                #expect(second.configSource == .cachedRemote)
                #expect(second.group == first.group)
                #expect(second.sessionId != first.sessionId)
                let sent = h.transport.allEvents
                #expect(Array(sent.compactMap { $0["eventId"]?.string }.prefix(2)) == queued)
                #expect(sent.allSatisfy { $0["customPayload"]?["consent_status"]?.string == "granted" })
                #expect(sent.allSatisfy { $0["platform"]?.string == "ios" })
                #expect(defaults.string(forKey: EventQueue.storeKey) == "[]")
            }
        }

        @Test func processDeathWithARequestInFlightResendsTheSameEventIds() throws {
            try withDefaultsSuite { defaults in
                let h = Harness()
                h.transport.autoStatus = nil
                h.cacheConfig(H.configA())
                defaults.set(h.store.values[AssignmentEngine.configKey], forKey: AssignmentEngine.configKey)
                launch(h, defaults)
                _ = ABAssignment.current
                let inFlight = h.transport.last.events.compactMap { $0["eventId"]?.string }
                #expect(inFlight.count == 1)
                h.transport.last.drop()

                h.transport.autoStatus = 202
                launch(h, defaults)
                #expect(h.transport.last.events.compactMap { $0["eventId"]?.string } == inFlight)
                let remaining = try queuedIds(defaults)
                #expect(remaining.isEmpty)
            }
        }

        @Test func offlineKeepsEventsBacksOffAndThenDelivers() throws {
            let h = Harness()
            h.transport.autoStatus = nil
            h.startSessionCached(H.configA())
            h.transport.last.fail()
            #expect(h.storedQueue().count == 1)

            h.clock.advance(milliseconds: 1999)
            h.tick()
            #expect(h.transport.requests.count == 1, "waits 2 s (jitter 1.0) after the first failure")
            h.clock.advance(milliseconds: 1)
            h.tick()
            #expect(h.transport.requests.count == 2)
            #expect(h.transport.last.events.first?["eventId"] == h.transport.requests[0].events.first?["eventId"])
            h.transport.last.answer(202)
            #expect(h.storedQueue().isEmpty)
        }

        @Test func backgroundThreadReadsBeforeAndAfterTheDecision() {
            let h = Harness()
            h.setUserId(H.findUserId(H.experimentA, 5000, .metica))
            h.cacheConfig(H.configA())
            h.newProcess()
            #expect(runOnNewThread { ABAssignment.currentIfDecided } == nil)
            #expect(runOnNewThread { ABAssignment.tagPlacement("Level1") } == "unassigned|Level1")
            #expect(h.errors.count == 1)
            #expect(ABAssignment.currentIfDecided == nil, "a background read never decides")

            let decided = ABAssignment.current
            #expect(runOnNewThread { ABAssignment.currentIfDecided } == decided)
            #expect(runOnNewThread { ABAssignment.tagPlacement("Level1") } == "metica|Level1")
            #expect(runOnNewThread { ABAssignment.tagPlacement(nil) } == "metica|none")
            #expect(h.errors.count == 1)
        }

        @Test func concurrentTagPlacementReadersWhileTheMainActorDecides() {
            let h = Harness()
            h.setUserId(H.findUserId(H.experimentA, 5000, .metica))
            h.cacheConfig(H.configA())
            h.newProcess()
            let readers = 8
            let started = DispatchSemaphore(value: 0)
            let finished = DispatchSemaphore(value: 0)
            let decided = Locked(false)
            let results = Locked<[[String]]>([])
            for _ in 0..<readers {
                Thread {
                    var seen: [String] = []
                    started.signal()
                    var readsAfterDecision = 0
                    while readsAfterDecision < 200 {
                        let isDecided = decided.get()
                        seen.append(ABAssignment.tagPlacement("p"))
                        if isDecided {
                            readsAfterDecision += 1
                        }
                    }
                    results.update { $0.append(seen) }
                    finished.signal()
                }.start()
            }
            for _ in 0..<readers {
                started.wait()
            }
            #expect(ABAssignment.current.label == "metica")
            decided.set(true)
            for _ in 0..<readers {
                finished.wait()
            }
            let all = results.get()
            #expect(all.count == readers)
            for seen in all {
                #expect(Set(seen).isSubset(of: ["unassigned|p", "metica|p"]))
                let firstMetica = seen.firstIndex(of: "metica|p") ?? seen.count
                #expect(!seen[firstMetica...].contains("unassigned|p"), "once decided, every read sees the group")
                #expect(seen.suffix(200).allSatisfy { $0 == "metica|p" })
            }
            #expect(h.assignments().count == 1)
        }
    }
}
