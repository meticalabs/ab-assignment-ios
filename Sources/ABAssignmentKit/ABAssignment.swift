import Foundation

/// Entry point of the Metica AB Assignment library.
///
/// Call `initialize(_:)` once, first thing at launch, with the game's Metica app id and API key; the library then
/// sends its events to Metica ingestion itself. The session (user id, event queue) starts on the first call. The
/// group is decided on first need (reading `current`, calling `tagPlacement(_:)` on the main thread or
/// `reportAdsInit(_:error:meticaInternalGroup:forcedHoldout:)`) from a remote config value received earlier in the
/// session, else the cached one. With neither, the session is unassigned (the game runs its own ad code) and a later
/// value applies from the next session. In client-managed mode (`setAssignmentMode(_:)`) the game decides the group
/// and reports it with `reportClientAssignment(group:providerUserId:experimentId:)` instead.
///
/// Threading: every member that changes state is `@MainActor`. `currentIfDecided`, `tagPlacement(_:)` and
/// `validateConfig(_:)` can be called from any thread.
public enum ABAssignment {
    @MainActor private static var sharedEngine: AssignmentEngine?
    private static let decided = Locked<Assignment?>(nil)

    @MainActor static var engine: AssignmentEngine {
        if let sharedEngine {
            return sharedEngine
        }
        let engine = AssignmentEngine(
            store: UserDefaultsStore(), clock: SystemClock(), transport: URLSessionIngestTransport(), platform: "ios",
            readAppVersion: { appVersion(of: .main) }, jitter: { 0.5 + 0.5 * Double.random(in: 0..<1) },
            decided: decided, makeDriver: AssignmentDriver.driving)
        sharedEngine = engine
        return engine
    }

    /// Starts sending the library's events (upliftAssignment, upliftConfigFetch, upliftAdsInit,
    /// upliftCustomIdMapping) to Metica ingestion. Call it once, first thing at launch. Events logged before it are
    /// kept in a persisted queue and sent once it is called. A blank app id or API key is logged as an error and the
    /// call is ignored; a second call is logged as a warning and ignored, so the first settings stay in use.
    @MainActor public static func initialize(_ options: Options) {
        engine.initialize(options)
    }

    /// The generated user id, stable for the install. Available at once and does not decide the group, so pass it to
    /// SDKs at startup. Empty only when it could not be loaded or created.
    @MainActor public static var userId: String {
        engine.userId
    }

    /// This session's assignment. The first read decides the group, which then stays fixed for the session. Read it
    /// only when the game needs the group (for example at ads init), so a remote config value that arrives in the
    /// meantime can still decide it. In client-managed mode it never decides: before
    /// `reportClientAssignment(group:providerUserId:experimentId:)` it is unassigned with config source
    /// `.clientManagedPending` (not stored, nothing sent).
    @MainActor public static var current: Assignment {
        engine.ensureAssigned()
    }

    /// The assignment if the group has already been decided this session, otherwise nil. Never decides it. Safe from
    /// any thread.
    public nonisolated static var currentIfDecided: Assignment? {
        decided.get()
    }

    /// "<label>|<placement>", for example "metica|MissionComplete". A nil or empty placement gives "<label>|none".
    /// Already tagged input is returned unchanged. The label is the assigned group; the first call on the main thread
    /// decides it if needed. Safe from any thread once decided; before that, a call off the main thread logs an error
    /// and uses "unassigned".
    public nonisolated static func tagPlacement(_ placement: String?) -> String {
        let label = groupLabelForTagging()
        guard let placement, !placement.isEmpty else {
            return label + "|none"
        }
        if isTagged(placement) {
            return placement
        }
        return label + "|" + placement
    }

    /// Sets the player's GDPR consent status from the game's own prompt (not the TCF ad consent). Persisted across
    /// sessions; `.unknown` until the game sets it. Every event carries the value at send time in consent_status. It
    /// never changes what is sent or the group; the backend handles consent. Any time.
    @MainActor public static func setConsentStatus(_ status: ConsentStatus) {
        engine.setConsentStatus(status)
    }

    /// Links a game-provided id (for example a login id) to the generated user id. Any time. Never changes the group,
    /// the bucket or the generated id. A new or changed pair sends one extra upliftAssignment; every daily
    /// upliftAssignment carries all pairs. The pairs are persisted and sent only once the group is decided. To send a
    /// mapping at once, without deciding the group, use `reportCustomId(_:source:)`. An empty source or id is logged
    /// as an error and ignored.
    @MainActor public static func addCustomUserId(source: String, id: String) {
        engine.addCustomUserId(source: source, id: id)
    }

    /// Sends one upliftCustomIdMapping event that maps `customId` (for example a studio player id) to the generated
    /// `userId`, which the event carries in assignment_user_id. Any time, before or after `initialize(_:)` (events
    /// wait in the queue) and before or after the group is decided. Never decides or changes the group or the
    /// generated id. `customId` must be non-blank and at most 200 UTF-16 code units; `source` is an optional label
    /// (nil = none, otherwise the same rules). An invalid call is logged as an error and ignored. The same pair is
    /// sent once per session; a different pair sends another event.
    @MainActor public static func reportCustomId(_ customId: String, source: String? = nil) {
        engine.reportCustomId(customId, source: source)
    }

    /// Chooses who decides the group this session: `.automatic` (default) or `.clientManaged`. Call it at startup on
    /// every launch (it is not persisted), before anything reads `current`, calls `tagPlacement(_:)` or
    /// `reportAdsInit(_:error:meticaInternalGroup:forcedHoldout:)`. After the group is decided, a change is logged as
    /// an error and ignored.
    @MainActor public static func setAssignmentMode(_ mode: Mode) {
        engine.setAssignmentMode(mode)
    }

    /// Client-managed mode only: reports the group the game chose (`.metica` or `.baseline`) and `providerUserId`, the
    /// user id the game's ad stack actually uses for this player (for example the Metica SDK user id, or the id passed
    /// to MAX), or nil while it is not known yet. The first valid report fixes the group for the session and sends
    /// upliftAssignment; `current` then returns it. The library's `userId` is not replaced; the event carries both ids
    /// in separate fields (provider_user_id is left out while nil). `experimentId` is the game's own optional
    /// experiment label. Repeating the report, or repeating it with a nil provider id, sends nothing; the same group
    /// with a new provider id sends one more upliftAssignment; another group or experiment is logged as an error and
    /// ignored. Ids given must be non-blank and at most 200 UTF-16 code units.
    @MainActor public static func reportClientAssignment(
        group: Group, providerUserId: String?, experimentId: String? = nil
    ) {
        engine.reportClientAssignment(group: group, providerUserId: providerUserId, experimentId: experimentId)
    }

    /// Reports the remote config fetch outcome. For `.success` pass the metica_assignment value when its source is
    /// remote (not an in-app default), otherwise nil: nil or empty is reported as "missing". A valid value is cached;
    /// it decides this session's group if the group has not been needed yet, otherwise it applies from the next
    /// session. `error` is the fetch error text, if any.
    @MainActor public static func reportRemoteConfig(_ status: RemoteConfigStatus, value: String?, error: String?) {
        engine.reportRemoteConfig(status, value: value, error: error)
    }

    /// Reports the init of the primary ad network this session routes to (Metica when `Assignment.runMetica`,
    /// otherwise the game's own MAX code). Report `.started` just before starting it, then exactly one outcome. After
    /// `.skippedLowMemory` one later `.started` plus one outcome is still reported as a new attempt, once per session.
    /// `meticaInternalGroup` and `forcedHoldout` are recorded only for `.succeeded`, `error` only for `.failed`.
    /// Decides the group if it has not been decided yet. Client-managed mode never decides it: before
    /// `reportClientAssignment(group:providerUserId:experimentId:)` only `.started` is accepted.
    @MainActor public static func reportAdsInit(
        _ stage: AdsInitStage, error: String? = nil, meticaInternalGroup: String? = nil, forcedHoldout: Bool? = nil
    ) {
        engine.reportAdsInit(
            stage, error: error, meticaInternalGroup: meticaInternalGroup, forcedHoldout: forcedHoldout)
    }

    /// DEBUG builds only: forces the route (`Assignment.runMetica`, not the group or label) the next time the group is
    /// decided: from the next launch, or in this session if the group is not decided yet. The config's kill switch wins.
    /// Nil clears it, with the same timing. In other builds the call is logged as a warning and ignored.
    @MainActor public static func setDebugOverride(_ group: Group?) {
        engine.setDebugOverride(group)
    }

    /// Validates a metica_assignment config value with the same rules the library applies at runtime. Use it to check
    /// a value before publishing it. Safe from any thread.
    /// - Throws: `ABAssignment.ConfigError` describing the first rule the value breaks.
    public nonisolated static func validateConfig(_ json: String) throws {
        _ = try AssignmentConfig.parse(json)
    }

    /// Receives a copy of every event when it is logged (event name and flat payload, including consent_status as it
    /// is at that moment; Metica gets the value at send time), for example to forward it to the game's own analytics.
    /// Called on the main actor. It does not replace delivery to Metica: the event is already queued for Metica.
    @MainActor @discardableResult
    public static func addEventListener(
        _ listener: @escaping @MainActor (_ eventName: String, _ payload: [String: EventValue]) -> Void
    ) -> EventListenerToken {
        engine.addListener { eventName, payload in
            listener(eventName, Dictionary(uniqueKeysWithValues: payload.entries.map { ($0.key, $0.value) }))
        }
    }

    /// Removes a listener added with `addEventListener(_:)`. An unknown token is ignored.
    @MainActor public static func removeEventListener(_ token: EventListenerToken) {
        engine.removeListener(token)
    }

    @MainActor static func resetForTests(
        store: KeyValueStore, clock: AssignmentClock, transport: IngestTransport, platform: String?,
        appVersion: String?
    ) {
        sharedEngine = AssignmentEngine(
            store: store, clock: clock, transport: transport, platform: platform, readAppVersion: { appVersion },
            jitter: { 1.0 }, decided: decided, makeDriver: { _ in nil })
    }

    /// CFBundleShortVersionString, as the Metica SDK reads it (Unity: Application.version).
    static func appVersion(of bundle: Bundle) -> String? {
        bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    private nonisolated static func groupLabelForTagging() -> String {
        if let decided = decided.get() {
            return decided.label
        }
        guard Thread.isMainThread else {
            AssignmentLog.error(
                "The group was first needed off the main thread; it is not decided yet. Read Current once on the main "
                    + "thread before any ad call.")
            return Labels.unassigned
        }
        return MainActor.assumeIsolated { engine.ensureAssigned().label }
    }

    private nonisolated static func isTagged(_ placement: String) -> Bool {
        [Labels.metica, Labels.baseline, Labels.unassigned].contains { placement.utf16.starts(with: ($0 + "|").utf16) }
    }
}
