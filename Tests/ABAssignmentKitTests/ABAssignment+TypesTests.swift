import Testing

@testable import ABAssignmentKit

struct ABAssignmentTypesTests {
    @Test(arguments: [
        (ABAssignment.Group.metica, "metica"),
        (.baseline, "baseline"),
        (.unassigned, "unassigned"),
    ])
    func groupLabels(group: ABAssignment.Group, label: String) {
        #expect(group.label == label)
    }

    @Test(arguments: [
        (ABAssignment.ConsentStatus.unknown, "unknown"),
        (.granted, "granted"),
        (.denied, "denied"),
    ])
    func consentLabels(status: ABAssignment.ConsentStatus, label: String) {
        #expect(status.label == label)
    }

    @Test(arguments: [
        (ABAssignment.ConfigSource.remoteThisSession, "remote_this_session"),
        (.cachedRemote, "cached_remote"),
        (.unassignedWaiting, "unassigned_waiting"),
        (.unassignedError, "unassigned_error"),
        (.clientManaged, "client_managed"),
        (.clientManagedPending, "client_managed_pending"),
    ])
    func configSourceRawValues(source: ABAssignment.ConfigSource, rawValue: String) {
        #expect(source.rawValue == rawValue)
    }

    @Test func unassignedResultHasNoGroupAndAnError() {
        let result = ABAssignment.Assignment.unassigned(
            userId: "u", sessionId: "s", source: .unassignedWaiting, error: "no remote config")
        #expect(result.group == .unassigned)
        #expect(result.label == "unassigned")
        #expect(!result.runMetica)
        #expect(!result.enabled)
        #expect(result.experimentId == "")
        #expect(result.meticaPercentageBasisPoints == 0)
        #expect(result.bucket == -1)
        #expect(result.userId == "u")
        #expect(result.sessionId == "s")
        #expect(result.configSource == .unassignedWaiting)
        #expect(!result.isNewAssignment)
        #expect(result.error == "no remote config")
    }

    @Test(arguments: [nil, ""] as [String?])
    func unassignedResultWithoutErrorTextSaysUnknownError(error: String?) {
        let result = ABAssignment.Assignment.unassigned(
            userId: "u", sessionId: "s", source: .unassignedError, error: error)
        #expect(result.error == "unknown error")
    }

    @Test func eventValueAnyValueKeepsTheSwiftType() {
        #expect(ABAssignment.EventValue.string("x").anyValue as? String == "x")
        #expect(ABAssignment.EventValue.bool(true).anyValue as? Bool == true)
        #expect(ABAssignment.EventValue.integer(7).anyValue as? Int64 == 7)
        #expect(ABAssignment.EventValue.double(1.5).anyValue as? Double == 1.5)
    }

    @Test func errorsDescribeThemselves() {
        #expect(ABAssignment.CustomDomainError("bad").description == "bad")
        #expect(ABAssignment.ConfigError("bad").description == "bad")
        #expect(String(describing: ABAssignment.ConfigError("why")) == "why")
    }

    @Test func listenerTokensCompareByIdentifier() {
        #expect(ABAssignment.EventListenerToken(id: 1) == ABAssignment.EventListenerToken(id: 1))
        #expect(ABAssignment.EventListenerToken(id: 1) != ABAssignment.EventListenerToken(id: 2))
    }
}
