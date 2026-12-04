import ABAssignmentKit
import Foundation
import MeticaSDK
import UIKit
import os

enum AdState {
    case notLoaded
    case loading
    case ready
    case showing
    case failed

    var label: String {
        switch self {
        case .notLoaded: return "not loaded"
        case .loading: return "loading"
        case .ready: return "ready"
        case .showing: return "showing"
        case .failed: return "failed"
        }
    }
}

enum AdsInitState: Equatable {
    case notStarted
    case starting
    case ready
    case failed(String)

    var label: String {
        switch self {
        case .notStarted: return "not started"
        case .starting: return "starting"
        case .ready: return "ready"
        case .failed(let reason): return "failed: \(reason)"
        }
    }
}

struct LogLine: Identifiable {
    let id: Int
    let text: String
}

@MainActor
final class SampleModel: ObservableObject {
    private static let logger = Logger(subsystem: "com.metica.abassignment.sample", category: "Sample")
    private static let resetOnNextLaunchKey = "ABAssignmentSample.resetOnNextLaunch"
    private static let libraryKeyPrefix = "metica_assignment_"
    private static let maxLogLines = 300

    @Published private(set) var assignment: ABAssignment.Assignment?
    @Published private(set) var userId = ""
    @Published private(set) var adsInitState = AdsInitState.notStarted
    @Published private(set) var adStates = Dictionary(
        uniqueKeysWithValues: SampleAdFormat.allCases.map { ($0, AdState.notLoaded) })
    @Published private(set) var bannerView: UIView?
    @Published private(set) var log: [LogLine] = []
    @Published var remoteConfig: SimulatedRemoteConfig {
        didSet { remoteConfig.store() }
    }

    private let settings: SampleSettings
    private var adRoute: (any SampleAdRoute)?
    private var nextLogLineId = 0

    private init(settings: SampleSettings) {
        self.settings = settings
        remoteConfig = .stored(defaultValue: settings.meticaAssignment)
    }

    static func launch() -> Result<SampleModel, SampleError> {
        #if DEBUG
            let clearedKeys = clearLibraryStateIfRequested()
        #endif
        let settings: SampleSettings
        do {
            settings = try SampleSettings.load()
        } catch {
            logger.error("[Sample] \(error.description, privacy: .public)")
            return .failure(error)
        }
        let model = SampleModel(settings: settings)
        model.start()
        #if DEBUG
            if clearedKeys > 0 {
                model.add("Cleared \(clearedKeys) stored library keys before initialize")
            }
        #endif
        return .success(model)
    }

    private func start() {
        ABAssignment.initialize(ABAssignment.Options(appId: settings.meticaAppId, apiKey: settings.meticaApiKey))
        ABAssignment.addEventListener { [weak self] eventName, payload in
            self?.onAssignmentEvent(eventName, payload)
        }
        userId = ABAssignment.userId
        add("Remote config: \(remoteConfig.outcome.title)")
        remoteConfig.report()
    }

    var adsReady: Bool { adsInitState == .ready }

    func adState(_ format: SampleAdFormat) -> AdState {
        guard let state = adStates[format] else {
            preconditionFailure("No state for \(format)")
        }
        return state
    }

    func setConsent(_ status: ABAssignment.ConsentStatus) {
        ABAssignment.setConsentStatus(status)
        add("Consent \(status)")
    }

    func reportRemoteConfigNow() {
        add("Remote config: \(remoteConfig.outcome.title)")
        remoteConfig.report()
    }

    func startAds() {
        adsInitState = .starting
        let onAdEvent: SampleAdEventHandler = { [weak self] in self?.onAdEvent($0, $1) }
        Task {
            let result = await ABAssignmentSample.startAds(settings)
            assignment = ABAssignment.currentIfDecided
            switch result {
            case .metica(let response):
                add(
                    "Metica SDK initialized: user group \(response.smartFloors?.userGroup.rawValue ?? "none"), "
                        + "forced holdout \(response.smartFloors?.isForcedHoldout.description ?? "none"), "
                        + "user id \(response.userId)"
                )
                do {
                    adRoute = try MeticaAdRoute(settings: settings, onEvent: onAdEvent)
                    adsInitState = .ready
                } catch {
                    adsInitState = .failed("\(error)")
                    add("Metica ads unavailable: \(error)", isError: true)
                }
            case .max(initialized: true):
                add("MAX initialized through the game's own route")
                adRoute = MaxAdRoute(settings: settings, onEvent: onAdEvent)
                adsInitState = .ready
            case .max(initialized: false):
                adsInitState = .failed("MAX failed to initialize")
                add("MAX failed to initialize", isError: true)
            }
        }
    }

    func load(_ format: SampleAdFormat) {
        adStates[format] = .loading
        add("\(route().name) \(format.rawValue) load")
        route().load(format)
    }

    func show(_ format: SampleAdFormat) {
        add("\(route().name) \(format.rawValue) show at \(ABAssignment.tagPlacement(format.placement))")
        route().show(format)
    }

    func showBanner() {
        do {
            bannerView = try route().createBanner()
            adStates[.banner] = .loading
            add("\(route().name) Banner created at \(ABAssignment.tagPlacement(SampleAdFormat.banner.placement))")
        } catch {
            adStates[.banner] = .failed
            add("\(route().name) Banner not created: \(error)", isError: true)
        }
    }

    func hideBanner() {
        route().destroyBanner()
        bannerView = nil
        adStates[.banner] = .notLoaded
        add("\(route().name) Banner destroyed")
    }

    #if DEBUG
        func setDebugOverride(_ group: ABAssignment.Group?) {
            ABAssignment.setDebugOverride(group)
            add("Debug override \(group?.label ?? "cleared"); applies when the group is next decided")
        }

        func clearLibraryStateOnNextLaunch() {
            UserDefaults.standard.set(true, forKey: Self.resetOnNextLaunchKey)
            add("Stored library state is cleared on the next launch")
        }

        private static func clearLibraryStateIfRequested() -> Int {
            let defaults = UserDefaults.standard
            guard defaults.bool(forKey: resetOnNextLaunchKey) else {
                return 0
            }
            defaults.removeObject(forKey: resetOnNextLaunchKey)
            let libraryKeys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(libraryKeyPrefix) }
            for key in libraryKeys {
                defaults.removeObject(forKey: key)
            }
            return libraryKeys.count
        }
    #endif

    private func route() -> any SampleAdRoute {
        guard let adRoute else {
            preconditionFailure("Ads have not started")
        }
        return adRoute
    }

    private func onAssignmentEvent(_ eventName: String, _ payload: [String: ABAssignment.EventValue]) {
        let fields = payload.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.anyValue)" }
        add(([eventName] + fields).joined(separator: " "))
        assignment = ABAssignment.currentIfDecided
    }

    private func onAdEvent(_ format: SampleAdFormat, _ event: SampleAdEvent) {
        let prefix = "\(route().name) \(format.rawValue)"
        switch event {
        case .loaded:
            adStates[format] = format == .banner ? .showing : .ready
            add("\(prefix) loaded")
        case .loadFailed(let reason):
            adStates[format] = .failed
            add("\(prefix) load failed: \(reason)", isError: true)
        case .shown:
            adStates[format] = .showing
            add("\(prefix) shown")
        case .showFailed(let reason):
            adStates[format] = .failed
            add("\(prefix) show failed: \(reason)", isError: true)
        case .hidden:
            adStates[format] = .notLoaded
            add("\(prefix) hidden")
        case .clicked:
            add("\(prefix) clicked")
        case .rewarded:
            add("\(prefix) rewarded the player")
        case .revenue(let adFormat, let placement, let revenue):
            add("revenue \(route().name) \(adFormat) placement=\(placement ?? "none") revenue=\(revenue)")
        }
    }

    private func add(_ text: String, isError: Bool = false) {
        if isError {
            Self.logger.error("[Sample] \(text, privacy: .public)")
        } else {
            Self.logger.info("[Sample] \(text, privacy: .public)")
        }
        let time = Date().formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
        log.append(LogLine(id: nextLogLineId, text: "\(time) \(text)"))
        nextLogLineId += 1
        if log.count > Self.maxLogLines {
            log.removeFirst(log.count - Self.maxLogLines)
        }
    }
}
