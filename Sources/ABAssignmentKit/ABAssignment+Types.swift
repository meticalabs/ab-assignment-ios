import Foundation

extension ABAssignment {
    /// Settings for `ABAssignment.initialize(_:)`: the game's Metica app id and API key, the same values the game
    /// gives the Metica SDK.
    public struct Options: Sendable {
        /// The game's Metica app id, for example "myGame".
        public let appId: String
        /// The game's Metica API key, sent as the X-API-KEY header.
        public let apiKey: String
        /// The custom domain as given, nil for Metica production.
        public let customDomain: String?
        let customBaseURL: String?

        /// Options that send events to Metica production.
        public init(appId: String, apiKey: String) {
            self.appId = appId
            self.apiKey = apiKey
            customDomain = nil
            customBaseURL = nil
        }

        /// Options with the domain of a dedicated Metica cluster, the same value the game gives the Metica SDK: a
        /// host with an optional scheme (https when omitted) and port, for example "api.example.com" or
        /// "https://api.example.com:8443"; no path, query or credentials. Blank (empty or whitespace only) means
        /// Metica production.
        /// - Throws: `ABAssignment.CustomDomainError` when `customDomain` is set but invalid.
        public init(appId: String, apiKey: String, customDomain: String) throws {
            self.appId = appId
            self.apiKey = apiKey
            self.customDomain = customDomain
            customBaseURL = try CustomDomain.customBaseURL(raw: customDomain)
        }
    }

    /// The assigned group of a device for the experiment in effect.
    public enum Group: Sendable {
        /// No group this session: no remote config had arrived when the group was needed, or deciding failed. The
        /// game runs its own ad code. In client-managed mode: the game has not reported a group yet.
        case unassigned
        /// Assigned Metica on.
        case metica
        /// Assigned Metica off: the game runs its own ad code.
        case baseline

        /// "metica", "baseline" or "unassigned": the text used in placement tags and events.
        public var label: String {
            switch self {
            case .metica:
                return Labels.metica
            case .baseline:
                return Labels.baseline
            case .unassigned:
                return Labels.unassigned
            }
        }
    }

    /// Who decides the group this session (`ABAssignment.setAssignmentMode(_:)`). Not persisted.
    public enum Mode: Sendable {
        /// Default: the library decides the group from the remote config value (or its cache) on first need.
        case automatic
        /// The game decides the group itself and reports it with
        /// `ABAssignment.reportClientAssignment(group:providerUserId:experimentId:)`; the library never decides or
        /// changes it.
        case clientManaged
    }

    /// Outcome of a remote config fetch, as reported by the game.
    public enum RemoteConfigStatus: Sendable {
        /// Fetch and activation succeeded. Pass the metica_assignment value if its source is remote, otherwise nil
        /// (reported as "missing"). A valid value decides this session's group if the group has not been needed yet.
        case success
        /// The fetch failed (offline, throttled, error).
        case fetchFailed
        /// The fetch succeeded but activation failed or was cancelled.
        case activationFailed
    }

    /// Stage of the primary ad network init, as reported by the game.
    public enum AdsInitStage: Sendable {
        /// The game started the ad network init.
        case started
        /// The ad network init succeeded.
        case succeeded
        /// The ad network init failed.
        case failed
        /// The game skipped the ad network init because the device is low on memory.
        case skippedLowMemory
    }

    /// The player's GDPR consent from the game's own prompt (not the TCF ad consent). The library only passes it on
    /// in the consent_status field of its events; it never changes what is sent or the group.
    public enum ConsentStatus: Sendable {
        /// The game has not set a status. Never treated as given.
        case unknown
        /// The player gave consent.
        case granted
        /// The player refused consent.
        case denied

        var label: String {
            switch self {
            case .unknown:
                return Labels.consentUnknown
            case .granted:
                return Labels.consentGranted
            case .denied:
                return Labels.consentDenied
            }
        }
    }

    /// Which config decided the group of the session.
    public enum ConfigSource: String, Sendable {
        /// A remote config value received earlier in this session.
        case remoteThisSession = "remote_this_session"
        /// A remote config value received in an earlier session.
        case cachedRemote = "cached_remote"
        /// No remote config had arrived when the group was needed.
        case unassignedWaiting = "unassigned_waiting"
        /// Deciding the group failed.
        case unassignedError = "unassigned_error"
        /// Client-managed mode: the group the game reported.
        case clientManaged = "client_managed"
        /// Client-managed mode: nothing reported yet. This result is not stored and not sent.
        case clientManagedPending = "client_managed_pending"
    }

    /// The assignment of this session (`ABAssignment.current`). It does not change during the session, except in
    /// client-managed mode, where `ABAssignment.current` is a pending unassigned result until the game reports its
    /// group.
    public struct Assignment: Sendable, Equatable {
        /// Assigned group for `experimentId`. The kill switch does not change it.
        public let group: Group
        /// Whether the game routes ads to Metica this session: group is `.metica` and `enabled`. The debug override
        /// only applies when `enabled`; the kill switch wins. Client-managed: group is `.metica`.
        public let runMetica: Bool
        /// The config "enabled" value in effect this session. False when unassigned; true when client-managed.
        public let enabled: Bool
        /// The experiment in effect this session. Empty when unassigned, or when client-managed without one.
        public let experimentId: String
        let bucketingExperimentId: String
        /// metica_percentage of the config in effect, in basis points (0...10000). 0 when unassigned or
        /// client-managed.
        public let meticaPercentageBasisPoints: Int
        /// 0...9999. -1 when unassigned or client-managed.
        public let bucket: Int
        /// Generated by the library on first run, persisted, never changes. Empty only if it could not be loaded or
        /// created.
        public let userId: String
        /// New value per cold start.
        public let sessionId: String
        /// Which config decided the group.
        public let configSource: ConfigSource
        /// True in the first session of this device under `experimentId`. For QA only.
        public let isNewAssignment: Bool
        let error: String?

        /// "metica", "baseline" or "unassigned". Follows `group`; used for placement tags and events.
        public var label: String { group.label }

        static func unassigned(userId: String, sessionId: String, source: ConfigSource, error: String?) -> Assignment {
            Assignment(
                group: .unassigned, runMetica: false, enabled: false, experimentId: "", bucketingExperimentId: "",
                meticaPercentageBasisPoints: 0, bucket: -1, userId: userId, sessionId: sessionId, configSource: source,
                isNewAssignment: false, error: TextRules.isNullOrEmpty(error) ? "unknown error" : error)
        }
    }

    /// A custom event payload value, as passed to event listeners.
    public enum EventValue: Sendable, Hashable {
        /// A string value.
        case string(String)
        /// A bool value.
        case bool(Bool)
        /// An integer value.
        case integer(Int64)
        /// A finite double value.
        case double(Double)

        /// The value as `String`, `Bool`, `Int64` or `Double`, for analytics SDKs that take `[String: Any]`.
        public var anyValue: Any {
            switch self {
            case .string(let value):
                return value
            case .bool(let value):
                return value
            case .integer(let value):
                return value
            case .double(let value):
                return value
            }
        }
    }

    /// Identifies a listener added with `ABAssignment.addEventListener(_:)`, for `removeEventListener(_:)`.
    public struct EventListenerToken: Sendable, Hashable {
        let id: UInt64
    }

    /// Why a custom domain was rejected. The description names the offending value.
    public struct CustomDomainError: Error, Sendable, Equatable, CustomStringConvertible {
        /// What is wrong with the custom domain.
        public let description: String

        init(_ description: String) {
            self.description = description
        }
    }

    /// Why a metica_assignment config value is invalid (`ABAssignment.validateConfig(_:)`).
    public struct ConfigError: Error, Sendable, Equatable, CustomStringConvertible {
        /// What is wrong with the config value.
        public let description: String

        init(_ description: String) {
            self.description = description
        }
    }
}

enum Labels {
    static let metica = "metica"
    static let baseline = "baseline"
    static let unassigned = "unassigned"

    static let consentUnknown = "unknown"
    static let consentGranted = "granted"
    static let consentDenied = "denied"
}
