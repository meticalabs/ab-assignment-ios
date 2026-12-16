import Foundation

@MainActor
final class AssignmentEngine {
    typealias Listener = @MainActor (_ eventName: String, _ payload: EventPayload) -> Void
    typealias DriverFactory = @MainActor (AssignmentEngine) -> AssignmentDriver?

    static let userIdKey = "metica_assignment_user_id_v1"
    static let configKey = "metica_assignment_config_v1"
    static let enrollmentKey = "metica_assignment_v1"
    static let dailyKey = "metica_assignment_daily_v1"
    static let customIdsKey = "metica_assignment_custom_ids_v1"
    static let debugKey = "metica_assignment_debug_v1"
    static let consentKey = "metica_assignment_consent_v1"

    static let assignmentEvent = "upliftAssignment"
    static let configFetchEvent = "upliftConfigFetch"
    static let adsInitEvent = "upliftAdsInit"
    static let customIdMappingEvent = "upliftCustomIdMapping"

    static let configFetchTimeoutMs: Int64 = 10_000
    static let adsInitTimeoutMs: Int64 = 30_000

    private static let maxEnrollments = 8
    private static let maxErrorLength = 256

    private struct CustomIdPair: Hashable {
        let source: [UInt16]?
        let customId: [UInt16]
    }

    private let store: KeyValueStore
    private let clock: AssignmentClock
    private let queue: EventQueue
    private let platform: String?
    private let readAppVersion: () -> String?
    private let decided: Locked<ABAssignment.Assignment?>
    private let makeDriver: DriverFactory
    private lazy var sender = IngestSender(
        queue: queue, clock: clock, transport: transport, jitter: jitter,
        consentStatus: { [unowned self] in consentStatus.label })
    private let transport: IngestTransport
    private let jitter: () -> Double
    private var driver: AssignmentDriver?
    private var listeners: [(token: ABAssignment.EventListenerToken, listener: Listener)] = []
    private var lastListenerId: UInt64 = 0

    // Passed on in consent_status on every event; never changes what is sent.
    private var consentStatus = ABAssignment.ConsentStatus.unknown

    private var sessionStarted = false
    private var sessionUserId = ""
    private var sessionId = ""
    private var sessionError: String?
    // Read once at session start; nil when unknown.
    private var appVersion: String?
    // Start of the 10 s fetch window: session start, then again at the first foreground.
    private var initMs: Int64 = 0
    private var foregroundSeen = false

    private var remoteThisSession: AssignmentConfig?
    private var mode = ABAssignment.Mode.automatic
    private var providerUserId: String?
    private var reportedCustomIds: Set<CustomIdPair> = []

    private var current: ABAssignment.Assignment? {
        didSet { decided.set(current) }
    }
    private var lastSeenUtcDay: Int64 = 0

    private var configFetchSent = false
    private var configFetchTimedOut = false
    private var configFetchLateSent = false

    private var adsInitStarted = false
    private var adsInitStartMs: Int64 = 0
    private var adsInitTimeoutSent = false
    private var adsInitOutcomeSent = false
    // skipped_low_memory was reported: one later Started plus one terminal outcome are still reported, once per session.
    private var adsInitSkippedRetryAllowed = false
    private var adsInitRetried = false

    init(
        store: KeyValueStore, clock: AssignmentClock, transport: IngestTransport, platform: String?,
        readAppVersion: @escaping () -> String?, jitter: @escaping () -> Double,
        decided: Locked<ABAssignment.Assignment?>, makeDriver: @escaping DriverFactory
    ) {
        self.store = store
        self.clock = clock
        self.platform = platform
        self.readAppVersion = readAppVersion
        self.decided = decided
        self.makeDriver = makeDriver
        self.transport = transport
        self.jitter = jitter
        queue = EventQueue(store: store)
        decided.set(nil)
    }

    var userId: String {
        ensureSession()
        return sessionUserId
    }

    func ensureSession() {
        if sessionStarted {
            return
        }
        sessionStarted = true
        initMs = clock.elapsedMilliseconds
        sessionId = TextRules.guidN(UUID())
        do {
            consentStatus = try loadConsentStatus()
            sessionUserId = try loadOrCreateUserId()
        } catch {
            AssignmentLog.error(
                "Starting the session failed; the device will be unassigned this session: " + Self.errorText(error))
            sessionError = Self.truncate(Self.errorText(error))
        }
        appVersion = Self.normalizedAppVersion(readAppVersion())
        // Separate, so a failure above does not leave earlier sessions' events unloaded (and then overwritten).
        do {
            try queue.load(newIdentity: newEventIdentity)
        } catch {
            AssignmentLog.error(
                "Loading the stored event queue failed; it is kept for the next session, and this session's events are "
                    + "sent but not stored: " + Self.errorText(error))
        }
        driver = makeDriver(self)
    }

    func ensureAssigned() -> ABAssignment.Assignment {
        if let current {
            return current
        }
        ensureSession()
        if mode == .clientManaged {
            return .unassigned(
                userId: sessionUserId, sessionId: sessionId, source: .clientManagedPending,
                error: "client-managed group not reported yet")
        }
        let result: ABAssignment.Assignment
        do {
            result = try decide()
        } catch {
            AssignmentLog.error(
                "Deciding the group failed; the device is unassigned this session: " + Self.errorText(error))
            result = .unassigned(
                userId: sessionUserId, sessionId: sessionId, source: .unassignedError,
                error: Self.truncate(Self.errorText(error)))
        }
        current = result
        lastSeenUtcDay = UTCTime.day(clock.utcNow)
        AssignmentLog.info(
            "Group " + result.label + ", route " + (result.runMetica ? "metica" : "own") + ", experiment \""
                + result.experimentId + "\", source \"" + result.configSource.rawValue + "\", bucket "
                + String(result.bucket))
        if !sender.isConfigured {
            AssignmentLog.warning("ABAssignment.Initialize has not been called yet; events are queued until it is.")
        }
        do {
            try emitAssignment()
        } catch {
            AssignmentLog.error("Could not emit " + Self.assignmentEvent + ": " + Self.errorText(error))
        }
        return result
    }

    func initialize(_ options: ABAssignment.Options) {
        if TextRules.isNullOrWhiteSpace(options.appId) || TextRules.isNullOrWhiteSpace(options.apiKey) {
            AssignmentLog.error(
                "Initialize needs options with a non-empty AppId and ApiKey; call ignored. Events stay queued.")
            return
        }
        let baseURL = options.customBaseURL ?? IngestSender.productionBaseURL
        if let customBaseURL = options.customBaseURL {
            AssignmentLog.info("Using custom Metica domain: " + customBaseURL)
            if customBaseURL.utf16.starts(with: "http://".utf16) {
                AssignmentLog.warning(
                    "customDomain uses cleartext http; the platform's network security settings may block it: "
                        + customBaseURL)
            }
        }
        if sender.isConfigured {
            AssignmentLog.warning("Initialize was called more than once; the second call is ignored.")
            return
        }
        ensureSession()
        sender.configure(appId: options.appId, apiKey: options.apiKey, baseURL: baseURL, platform: platform)
        AssignmentLog.info("Events go to Metica ingestion at " + baseURL + " for app " + options.appId + ".")
        sender.trySend()
    }

    func addListener(_ listener: @escaping Listener) -> ABAssignment.EventListenerToken {
        lastListenerId += 1
        let token = ABAssignment.EventListenerToken(id: lastListenerId)
        listeners.append((token: token, listener: listener))
        return token
    }

    func removeListener(_ token: ABAssignment.EventListenerToken) {
        if let index = listeners.firstIndex(where: { $0.token == token }) {
            listeners.remove(at: index)
        }
    }

    func setConsentStatus(_ status: ABAssignment.ConsentStatus) {
        ensureSession()
        consentStatus = status
        if status == .unknown {
            store.delete(forKey: Self.consentKey)
        } else {
            store.set(status.label, forKey: Self.consentKey)
        }
        store.save()
        AssignmentLog.info("Consent status " + status.label + "; it is sent with every event from now on.")
    }

    func addCustomUserId(source: String, id: String) {
        if source.isEmpty || id.isEmpty {
            AssignmentLog.error("AddCustomUserId needs a non-empty source and id; call ignored.")
            return
        }
        ensureSession()
        reportingStorageFailure("AddCustomUserId") {
            let changed = try storeCustomUserId(source: source, id: id)
            // Before the group is decided the pair is only stored; the first upliftAssignment carries it.
            if changed && current != nil {
                try emitAssignment()
            }
        }
    }

    func reportCustomId(_ customId: String, source: String?) {
        let api = "ReportCustomId"
        ensureSession()
        guard Self.checkId(api, "customId", customId), source.map({ Self.checkId(api, "source", $0) }) ?? true,
            checkUserId(api)
        else {
            return
        }
        let pair = CustomIdPair(source: source.map { Array($0.utf16) }, customId: Array(customId.utf16))
        guard reportedCustomIds.insert(pair).inserted else {
            AssignmentLog.info(
                "Custom id already sent this session; " + Self.customIdMappingEvent + " not sent again.")
            return
        }
        var payload: EventPayload = ["assignment_user_id": .string(sessionUserId), "custom_id": .string(customId)]
        if let source {
            payload.set(.string(source), forKey: "custom_id_source")
        }
        payload.set(.string(sessionId), forKey: "session_id")
        payload.set(.string(UTCTime.date(clock.utcNow)), forKey: "activity_date_utc")
        emit(Self.customIdMappingEvent, payload)
    }

    func setAssignmentMode(_ mode: ABAssignment.Mode) {
        if mode == self.mode {
            return
        }
        if let current {
            AssignmentLog.error(
                "SetAssignmentMode(" + mode.unityName + ") was called after the group was decided this session (group "
                    + current.label + ", source " + current.configSource.rawValue
                    + "); call ignored. Set the mode before anything reads Current, TagPlacement or ReportAdsInit.")
            return
        }
        self.mode = mode
        AssignmentLog.info("Assignment mode " + mode.unityName + " for this session.")
    }

    func reportClientAssignment(group: ABAssignment.Group, providerUserId: String?, experimentId: String?) {
        let api = "ReportClientAssignment"
        ensureSession()
        if mode != .clientManaged {
            AssignmentLog.error(api + " needs SetAssignmentMode(AssignmentMode.ClientManaged) first; call ignored.")
            return
        }
        if group == .unassigned {
            AssignmentLog.error(
                api + " needs Group.Metica or Group.Baseline, was " + group.unityName + "; call ignored.")
            return
        }
        // A nil provider id means "not known yet" (the Metica SDK id arrives only with its init response).
        guard providerUserId.map({ Self.checkId(api, "providerUserId", $0) }) ?? true,
            experimentId.map({ Self.checkId(api, "experimentId", $0) }) ?? true, checkUserId(api)
        else {
            return
        }
        let experiment = experimentId ?? ""
        reportingStorageFailure(api) {
            if let current {
                if current.group != group || !TextRules.ordinalEquals(current.experimentId, experiment) {
                    AssignmentLog.error(
                        api + "(" + group.label + ", experiment \"" + experiment + "\") differs from the group already "
                            + "reported this session (" + current.label + ", experiment \"" + current.experimentId
                            + "\"); the group is fixed for the session; call ignored.")
                    return
                }
                guard let providerUserId, !Self.ordinalEquals(providerUserId, self.providerUserId) else {
                    AssignmentLog.info("The same client assignment was already reported this session; nothing sent.")
                    return
                }
                self.providerUserId = providerUserId
                AssignmentLog.info("Provider user id reported; sending " + Self.assignmentEvent + " with it.")
                try emitAssignment()
                return
            }
            self.providerUserId = providerUserId
            let reported = ABAssignment.Assignment(
                group: group, runMetica: group == .metica, enabled: true, experimentId: experiment,
                bucketingExperimentId: "", meticaPercentageBasisPoints: 0, bucket: -1, userId: sessionUserId,
                sessionId: sessionId, configSource: .clientManaged, isNewAssignment: false, error: nil)
            current = reported
            lastSeenUtcDay = UTCTime.day(clock.utcNow)
            var message = "Client-managed group " + reported.label + ", experiment \"" + experiment + "\""
            if providerUserId == nil {
                message += ", provider user id not known yet"
            }
            AssignmentLog.info(message)
            if !sender.isConfigured {
                AssignmentLog.warning("ABAssignment.Initialize has not been called yet; events are queued until it is.")
            }
            try emitAssignment()
        }
    }

    func reportRemoteConfig(_ status: ABAssignment.RemoteConfigStatus, value: String?, error: String?) {
        ensureSession()
        if mode == .clientManaged {
            AssignmentLog.warning(
                "ReportRemoteConfig is ignored in client-managed mode: the value is not cached and "
                    + Self.configFetchEvent + " is not sent.")
            return
        }
        let fetchStatus: String
        var fetchError = error
        switch status {
        case .success:
            if TextRules.isNullOrEmpty(value) {
                fetchStatus = "missing"
            } else {
                do throws(ABAssignment.ConfigError) {
                    let config = try AssignmentConfig.parse(value)
                    cacheConfig(value ?? "")
                    fetchStatus = "success"
                    if current == nil {
                        remoteThisSession = config
                        AssignmentLog.info(
                            "Remote config \"" + config.experimentId
                                + "\" received before the group was needed; it applies to this session.")
                    } else {
                        AssignmentLog.info(
                            "Cached remote config \"" + config.experimentId
                                + "\"; the group is already decided, so it applies from the next session.")
                    }
                } catch {
                    fetchStatus = "invalid"
                    fetchError = error.description
                    AssignmentLog.warning("Remote config value is invalid and was ignored: " + error.description)
                }
            }
        case .fetchFailed:
            fetchStatus = "fetch_failed"
        case .activationFailed:
            fetchStatus = "activation_failed"
        }

        if configFetchSent {
            if !configFetchTimedOut || configFetchLateSent {
                AssignmentLog.info(
                    "Fetch result " + fetchStatus + " was not sent: " + Self.configFetchEvent
                        + " was already sent this session.")
                return
            }
            configFetchLateSent = true
        }
        configFetchSent = true
        emitConfigFetch(fetchStatus: fetchStatus, error: fetchError)
    }

    func reportAdsInit(
        _ stage: ABAssignment.AdsInitStage, error: String?, meticaInternalGroup: String?, forcedHoldout: Bool?
    ) {
        if mode == .clientManaged && current == nil {
            // Never decides the group. Started only records the time; an outcome needs the reported group.
            ensureSession()
            if stage != .started {
                AssignmentLog.error(
                    "Ads init outcome " + stage.unityName
                        + " was ignored: call ReportClientAssignment before reporting the outcome in client-managed mode."
                )
                return
            }
        } else {
            _ = ensureAssigned()
        }
        if stage == .started {
            if adsInitStarted && !adsInitSkippedRetryAllowed {
                AssignmentLog.warning("Ads init Started was reported twice; the second report is ignored.")
                return
            }
            // A Started after skipped_low_memory opens a new attempt: its outcome and 30 s timeout count from here.
            adsInitRetried = adsInitRetried || adsInitSkippedRetryAllowed
            adsInitSkippedRetryAllowed = false
            adsInitOutcomeSent = false
            adsInitTimeoutSent = false
            adsInitStarted = true
            adsInitStartMs = clock.elapsedMilliseconds
            return
        }
        if adsInitOutcomeSent {
            AssignmentLog.warning(
                "Ads init outcome " + stage.unityName + " was ignored: an outcome was already reported this session.")
            return
        }
        let outcome: String
        switch stage {
        case .succeeded:
            outcome = "success"
        case .failed:
            outcome = "failed"
        case .skippedLowMemory:
            outcome = "skipped_low_memory"
        case .started:
            preconditionFailure("Started returned above")
        }
        var payload = adsInitPayload(outcome: outcome)
        if stage == .succeeded {
            if let meticaInternalGroup {
                payload.set(.string(meticaInternalGroup), forKey: "metica_internal_group")
            }
            if let forcedHoldout {
                payload.set(.bool(forcedHoldout), forKey: "forced_holdout")
            }
        }
        if stage == .failed, let error, !error.isEmpty {
            payload.set(.string(Self.truncate(error)), forKey: "error")
        }
        adsInitOutcomeSent = true
        // skipped_low_memory is provisional: one later Started plus one outcome may still be reported.
        adsInitSkippedRetryAllowed = stage == .skippedLowMemory && !adsInitRetried
        emit(Self.adsInitEvent, payload)
    }

    func flushEvents() {
        sender.trySend()
    }

    func tick() {
        if !sessionStarted {
            return
        }
        let now = clock.elapsedMilliseconds
        // No fetch deadline in client-managed mode: the game does not report the Firebase fetch.
        if mode == .automatic && !configFetchSent && now - initMs >= Self.configFetchTimeoutMs {
            configFetchSent = true
            configFetchTimedOut = true
            emitConfigFetch(fetchStatus: "timeout", error: nil)
        }
        // Client-managed: Started may come before the group is reported; the timeout waits for the report.
        if adsInitStarted && current != nil && !adsInitOutcomeSent && !adsInitTimeoutSent
            && now - adsInitStartMs >= Self.adsInitTimeoutMs
        {
            adsInitTimeoutSent = true
            emit(Self.adsInitEvent, adsInitPayload(outcome: "pending_timeout"))
        }
        reportingStorageFailure("Tick") {
            if current != nil {
                try checkDayChange()
            }
            sender.trySend()
        }
    }

    func onApplicationResumed() {
        if !sessionStarted {
            return
        }
        if !foregroundSeen {
            foregroundSeen = true
            // A process launched in the background (a push, a background fetch) starts the session but not the fetch
            // window, so the game gets the full 10 s once it is opened. A Unity player starts only in the foreground.
            initMs = clock.elapsedMilliseconds
        }
        reportingStorageFailure("OnApplicationResumed") {
            if current != nil {
                try checkDayChange()
            }
            sender.trySend()
        }
    }

    func onApplicationPaused() {
        if !sessionStarted {
            return
        }
        sender.sendNow()
    }

    func setDebugOverride(_ group: ABAssignment.Group?) {
        #if DEBUG
            if let group {
                store.set(group.label, forKey: Self.debugKey)
                AssignmentLog.info(
                    "Debug override set to " + group.label + "; it applies the next time the group is decided.")
            } else {
                store.delete(forKey: Self.debugKey)
                AssignmentLog.info("Debug override cleared; this applies the next time the group is decided.")
            }
            store.save()
        #else
            AssignmentLog.warning("SetDebugOverride is ignored outside development builds.")
        #endif
    }

    private func decide() throws -> ABAssignment.Assignment {
        if let sessionError {
            return .unassigned(
                userId: sessionUserId, sessionId: sessionId, source: .unassignedError, error: sessionError)
        }
        let config: AssignmentConfig
        let source: ABAssignment.ConfigSource
        if let remoteThisSession {
            config = remoteThisSession
            source = .remoteThisSession
        } else if let cached = try loadCachedConfig() {
            config = cached
            source = .cachedRemote
        } else {
            return .unassigned(
                userId: sessionUserId, sessionId: sessionId, source: .unassignedWaiting,
                error: "no Firebase config received before the group was needed")
        }

        let bucket = Bucketing.bucket(bucketingExperimentId: config.bucketingExperimentId, userId: sessionUserId)
        let group = Bucketing.group(bucket: bucket, meticaPercentageBasisPoints: config.meticaPercentageBasisPoints)
        let runMetica: Bool
        if config.enabled {
            runMetica = try applyDebugOverride(group == .metica)
        } else {
            runMetica = false
            try warnIfDebugOverrideIgnored()
        }
        let isNew = try recordEnrollment(config.experimentId)
        return ABAssignment.Assignment(
            group: group, runMetica: runMetica, enabled: config.enabled, experimentId: config.experimentId,
            bucketingExperimentId: config.bucketingExperimentId,
            meticaPercentageBasisPoints: config.meticaPercentageBasisPoints, bucket: bucket, userId: sessionUserId,
            sessionId: sessionId, configSource: source, isNewAssignment: isNew, error: nil)
    }

    private func warnIfDebugOverrideIgnored() throws {
        #if DEBUG
            if !TextRules.isNullOrEmpty(try store.string(forKey: Self.debugKey)) {
                AssignmentLog.warning("Debug override ignored: the kill switch is on (\"enabled\": false).")
            }
        #endif
    }

    private func applyDebugOverride(_ runMetica: Bool) throws -> Bool {
        #if DEBUG
            let value = try store.string(forKey: Self.debugKey)
            if Self.ordinalEquals(value, Labels.metica) {
                AssignmentLog.warning("Debug override active: routing to Metica.")
                return true
            }
            if Self.ordinalEquals(value, Labels.baseline) || Self.ordinalEquals(value, Labels.unassigned) {
                AssignmentLog.warning("Debug override active: not routing to Metica.")
                return false
            }
        #endif
        return runMetica
    }

    private func loadConsentStatus() throws -> ABAssignment.ConsentStatus {
        let stored = try store.string(forKey: Self.consentKey)
        if Self.ordinalEquals(stored, Labels.consentGranted) {
            return .granted
        }
        if Self.ordinalEquals(stored, Labels.consentDenied) {
            return .denied
        }
        return .unknown
    }

    private func loadOrCreateUserId() throws -> String {
        if let stored = try store.string(forKey: Self.userIdKey), !stored.isEmpty {
            return stored
        }
        let created = TextRules.guidN(UUID())
        store.set(created, forKey: Self.userIdKey)
        store.save()
        return created
    }

    private func loadCachedConfig() throws -> AssignmentConfig? {
        guard let stored = try store.string(forKey: Self.configKey), !stored.isEmpty else {
            return nil
        }
        guard case .object(let fields) = try? JSON.parse(stored), case .string(let json) = fields["value"] else {
            AssignmentLog.warning("Cached remote config is unreadable and was ignored.")
            return nil
        }
        do throws(ABAssignment.ConfigError) {
            return try AssignmentConfig.parse(json)
        } catch {
            AssignmentLog.warning("Cached remote config is invalid (" + error.description + ") and was ignored.")
            return nil
        }
    }

    private func cacheConfig(_ json: String) {
        let stored: JSONObject = [
            "value": .string(json),
            "received_at_utc": .string(UTCTime.timestamp(clock.utcNow)),
        ]
        store.set(JSON.write(.object(stored)), forKey: Self.configKey)
        store.save()
    }

    private func recordEnrollment(_ experimentId: String) throws -> Bool {
        var records: [JSONValue] = []
        if let stored = try store.string(forKey: Self.enrollmentKey), !stored.isEmpty {
            if case .array(let list) = try? JSON.parse(stored) {
                records = list
            } else {
                AssignmentLog.warning("Stored enrolment records are unreadable and were reset.")
            }
        }
        for record in records {
            if case .array(let pair) = record, pair.count == 2, case .string(let id) = pair[0],
                TextRules.ordinalEquals(id, experimentId)
            {
                return false
            }
        }
        records.append(.array([.string(experimentId), .string(UTCTime.timestamp(clock.utcNow))]))
        records.removeFirst(max(0, records.count - Self.maxEnrollments))
        store.set(JSON.write(.array(records)), forKey: Self.enrollmentKey)
        store.save()
        return true
    }

    private func storeCustomUserId(source: String, id: String) throws -> Bool {
        var ids = try loadCustomIds()
        if let existing = ids[source], TextRules.ordinalEquals(existing, id) {
            return false
        }
        ids.set(id, forKey: source)
        var stored = JSONObject()
        for (key, value) in ids.entries {
            stored.add(.string(value), forKey: key)
        }
        store.set(JSON.write(.object(stored)), forKey: Self.customIdsKey)
        store.save()
        return true
    }

    private func loadCustomIds() throws -> OrderedFields<String> {
        var ids = OrderedFields<String>()
        guard let stored = try store.string(forKey: Self.customIdsKey), !stored.isEmpty else {
            return ids
        }
        guard case .object(let fields) = try? JSON.parse(stored) else {
            AssignmentLog.warning("Stored custom user ids are unreadable and were ignored.")
            return ids
        }
        for (key, value) in fields.entries {
            if case .string(let id) = value {
                ids.set(id, forKey: key)
            }
        }
        return ids
    }

    private func checkDayChange() throws {
        let today = UTCTime.day(clock.utcNow)
        if today == lastSeenUtcDay {
            return
        }
        lastSeenUtcDay = today
        let marker = Self.dailyMarker(decidedAssignment().experimentId, UTCTime.date(clock.utcNow))
        if Self.ordinalEquals(try store.string(forKey: Self.dailyKey), marker) {
            return
        }
        try emitAssignment()
    }

    private func emitAssignment() throws {
        let result = decidedAssignment()
        let date = UTCTime.date(clock.utcNow)
        var payload: EventPayload = [
            "experiment_id": .string(result.experimentId),
            "group": .string(result.label),
            "metica_route": .bool(result.runMetica),
        ]
        if result.configSource == .clientManaged {
            // Two different ids: the one the game's ad stack uses (left out until known), and the library's own
            // (also the event userId).
            if let providerUserId {
                payload.set(.string(providerUserId), forKey: "provider_user_id")
            }
            payload.set(.string(result.userId), forKey: "assignment_user_id")
        } else if result.group != .unassigned {
            // Always a double (50 is sent as 50.0), so the event field always has one type.
            payload.set(.double(Double(result.meticaPercentageBasisPoints) / 100.0), forKey: "metica_percentage")
            payload.set(.string(result.bucketingExperimentId), forKey: "bucketing_experiment_id")
            payload.set(.integer(Int64(result.bucket)), forKey: "bucket")
        }
        payload.set(.string(result.configSource.rawValue), forKey: "config_source")
        payload.set(.string(result.sessionId), forKey: "session_id")
        payload.set(.string(date), forKey: "activity_date_utc")
        let (customIds, leftOutSources) = TextRules.encodeCustomIds(try loadCustomIds())
        // One line per source, with the same text as the Unity and Android libraries.
        for source in leftOutSources {
            AssignmentLog.error(
                "Custom user id \"" + source + "\" was left out of custom_user_ids: it does not fit in "
                    + String(EventValidation.maxStringLength) + " characters with the other ids.")
        }
        if !customIds.isEmpty {
            payload.set(.string(customIds), forKey: "custom_user_ids")
        }
        if let error = result.error {
            payload.set(.string(error), forKey: "error")
        }
        store.set(Self.dailyMarker(result.experimentId, date), forKey: Self.dailyKey)
        emit(Self.assignmentEvent, payload)
    }

    private func emitConfigFetch(fetchStatus: String, error: String?) {
        var payload: EventPayload = [
            "rc_received": .bool(fetchStatus == "success"),
            "fetch_status": .string(fetchStatus),
            "fetch_latency_ms": .integer(clock.elapsedMilliseconds - initMs),
            "session_id": .string(sessionId),
            "activity_date_utc": .string(UTCTime.date(clock.utcNow)),
        ]
        if let error, !error.isEmpty {
            payload.set(.string(Self.truncate(error)), forKey: "error")
        }
        emit(Self.configFetchEvent, payload)
    }

    // network = the primary network this session's route starts: metica when routing to Metica, else applovin.
    private func adsInitPayload(outcome: String) -> EventPayload {
        let result = decidedAssignment()
        return [
            "session_id": .string(result.sessionId),
            "experiment_id": .string(result.experimentId),
            "group": .string(result.label),
            "network": .string(result.runMetica ? "metica" : "applovin"),
            "outcome": .string(outcome),
            "elapsed_ms": .integer(adsInitStarted ? clock.elapsedMilliseconds - adsInitStartMs : 0),
            "activity_date_utc": .string(UTCTime.date(clock.utcNow)),
        ]
    }

    // Queues the event for Metica, then gives a copy to the listeners: a listener cannot change or stop delivery.
    private func emit(_ eventName: String, _ payload: EventPayload) {
        // consent_status is added at send time, so it counts towards the key limit here.
        if let error = EventValidation.validationError(eventName: eventName, payload: payload, reservedKeys: 1) {
            AssignmentLog.error("Event " + eventName + " is invalid and was dropped: " + error)
            return
        }
        var capped = payload
        EventValidation.capStrings(&capped)
        let identity = newEventIdentity()
        queue.enqueue(
            QueuedEvent(
                name: eventName, eventId: identity.eventId, eventTimeMs: identity.eventTimeMs,
                userId: identity.userId, appVersion: appVersion, payload: EventQueue.storedPayload(capped)))
        notifyListeners(eventName, capped)
        sender.trySend()
    }

    private func newEventIdentity() -> EventIdentity {
        EventIdentity(
            eventId: TextRules.guidD(UUID()), eventTimeMs: UTCTime.unixMilliseconds(clock.utcNow),
            userId: sessionUserId)
    }

    private func notifyListeners(_ eventName: String, _ payload: EventPayload) {
        if listeners.isEmpty {
            return
        }
        var copy = payload
        copy.set(.string(consentStatus.label), forKey: "consent_status")
        // A listener may add or remove listeners; iterate over a snapshot.
        for entry in listeners {
            entry.listener(eventName, copy)
        }
    }

    // Unity lets these storage exceptions reach the caller; a Swift call that cannot throw logs them instead.
    private func reportingStorageFailure(_ api: String, _ body: () throws -> Void) {
        do {
            try body()
        } catch {
            AssignmentLog.error(api + " failed: " + Self.errorText(error))
        }
    }

    private func decidedAssignment() -> ABAssignment.Assignment {
        guard let current else {
            preconditionFailure("the group must be decided before this point")
        }
        return current
    }

    // Without the generated user id (storage failure) an event could not be tied to the player.
    private func checkUserId(_ api: String) -> Bool {
        if sessionUserId.isEmpty {
            AssignmentLog.error(api + ": the generated user id could not be loaded this session; call ignored.")
            return false
        }
        return true
    }

    // An id is sent as given, so it must be non-blank and short enough not to be cut at 200 characters.
    private static func checkId(_ api: String, _ name: String, _ value: String) -> Bool {
        if TextRules.isNullOrWhiteSpace(value) {
            AssignmentLog.error(api + " needs a non-blank " + name + "; call ignored.")
            return false
        }
        if TextRules.utf16Length(value) > EventValidation.maxStringLength {
            AssignmentLog.error(
                api + ": " + name + " is longer than " + String(EventValidation.maxStringLength)
                    + " characters; call ignored.")
            return false
        }
        return true
    }

    static func errorText(_ error: any Error) -> String {
        String(describing: type(of: error)) + ": " + String(describing: error)
    }

    private static func ordinalEquals(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else {
            return lhs == nil && rhs == nil
        }
        return TextRules.ordinalEquals(lhs, rhs)
    }

    private static func dailyMarker(_ experimentId: String, _ date: String) -> String {
        experimentId + "|" + date
    }

    /// Nil or empty means unknown (nil); a longer value is capped like a payload string.
    static func normalizedAppVersion(_ appVersion: String?) -> String? {
        guard let appVersion, !appVersion.isEmpty else {
            return nil
        }
        return EventValidation.cap(appVersion)
    }

    private static func truncate(_ text: String) -> String {
        TextRules.utf16Length(text) <= maxErrorLength ? text : TextRules.utf16Prefix(text, length: maxErrorLength)
    }
}

enum UTCTime {
    private static let millisecondsPerDay: Int64 = 86_400_000

    // Date is a Double: the nearest .NET tick (100 ns) restores the instant, then milliseconds truncate as in C#.
    static func unixMilliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 10_000_000).rounded()) / 10_000
    }

    static func day(_ date: Date) -> Int64 {
        floorDivision(unixMilliseconds(date), millisecondsPerDay)
    }

    static func date(_ date: Date) -> String {
        let (year, month, day) = civilDate(daysSinceEpoch: day(date))
        return padded(year, 4) + "-" + padded(month, 2) + "-" + padded(day, 2)
    }

    static func timestamp(_ date: Date) -> String {
        let milliseconds = unixMilliseconds(date)
        let secondOfDay = (milliseconds - day(date) * millisecondsPerDay) / 1000
        return Self.date(date) + "T" + padded(secondOfDay / 3600, 2) + ":" + padded(secondOfDay / 60 % 60, 2) + ":"
            + padded(secondOfDay % 60, 2) + "Z"
    }

    // Howard Hinnant's civil_from_days: proleptic Gregorian, independent of locale and calendar settings.
    private static func civilDate(daysSinceEpoch: Int64) -> (Int64, Int64, Int64) {
        let shifted = daysSinceEpoch + 719_468
        let era = floorDivision(shifted, 146_097)
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthIndex = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * monthIndex + 2) / 5 + 1
        let month = monthIndex < 10 ? monthIndex + 3 : monthIndex - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        return (year, month, day)
    }

    private static func floorDivision(_ value: Int64, _ divisor: Int64) -> Int64 {
        let quotient = value / divisor
        return value % divisor < 0 ? quotient - 1 : quotient
    }

    private static func padded(_ value: Int64, _ width: Int) -> String {
        let digits = String(value)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
}

extension ABAssignment.Mode {
    var unityName: String {
        switch self {
        case .automatic:
            return "Automatic"
        case .clientManaged:
            return "ClientManaged"
        }
    }
}

extension ABAssignment.Group {
    var unityName: String {
        switch self {
        case .unassigned:
            return "Unassigned"
        case .metica:
            return "Metica"
        case .baseline:
            return "Baseline"
        }
    }
}

extension ABAssignment.AdsInitStage {
    var unityName: String {
        switch self {
        case .started:
            return "Started"
        case .succeeded:
            return "Succeeded"
        case .failed:
            return "Failed"
        case .skippedLowMemory:
            return "SkippedLowMemory"
        }
    }
}
