import ABAssignmentKit
import Foundation

enum RemoteConfigOutcome: String, CaseIterable, Identifiable {
    case success
    case missing
    case fetchFailed
    case activationFailed
    case timedOut

    var id: String { rawValue }

    var title: String {
        switch self {
        case .success: return "Value received"
        case .missing: return "No value on the server"
        case .fetchFailed: return "Fetch failed"
        case .activationFailed: return "Activation failed"
        case .timedOut: return "Timed out (no answer)"
        }
    }
}

struct SimulatedRemoteConfig {
    private static let outcomeKey = "ABAssignmentSample.remoteConfigOutcome"
    private static let valueKey = "ABAssignmentSample.remoteConfigValue"

    var outcome: RemoteConfigOutcome
    var value: String

    static func stored(defaultValue: String) -> SimulatedRemoteConfig {
        let defaults = UserDefaults.standard
        let storedOutcome = defaults.string(forKey: outcomeKey).flatMap(RemoteConfigOutcome.init(rawValue:))
        return SimulatedRemoteConfig(
            outcome: storedOutcome ?? .success,
            value: defaults.string(forKey: valueKey) ?? defaultValue
        )
    }

    func store() {
        UserDefaults.standard.set(outcome.rawValue, forKey: Self.outcomeKey)
        UserDefaults.standard.set(value, forKey: Self.valueKey)
    }

    @MainActor
    func report() {
        switch outcome {
        case .success:
            ABAssignment.reportRemoteConfig(.success, value: value, error: nil)
        case .missing:
            ABAssignment.reportRemoteConfig(.success, value: nil, error: nil)
        case .fetchFailed:
            ABAssignment.reportRemoteConfig(.fetchFailed, value: nil, error: "fetch failed")
        case .activationFailed:
            ABAssignment.reportRemoteConfig(.activationFailed, value: nil, error: "activate failed")
        case .timedOut:
            break
        }
    }
}
