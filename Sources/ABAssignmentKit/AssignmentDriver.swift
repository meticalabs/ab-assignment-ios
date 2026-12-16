import Foundation
import UIKit

@MainActor
final class AssignmentDriver: NSObject {
    static let tickInterval = DispatchTimeInterval.milliseconds(250)
    static let tickLeeway = DispatchTimeInterval.milliseconds(50)

    private let onTick: @MainActor () -> Void
    private let onPaused: @MainActor () -> Void
    private let onResumed: @MainActor () -> Void
    private let timer: any DispatchSourceTimer
    private var isActive: Bool

    init(
        isActive: Bool, notificationCenter: NotificationCenter = .default, onTick: @escaping @MainActor () -> Void,
        onPaused: @escaping @MainActor () -> Void, onResumed: @escaping @MainActor () -> Void
    ) {
        self.isActive = isActive
        self.onTick = onTick
        self.onPaused = onPaused
        self.onResumed = onResumed
        timer = DispatchSource.makeTimerSource(queue: .main)
        super.init()
        timer.schedule(deadline: .now() + Self.tickInterval, repeating: Self.tickInterval, leeway: Self.tickLeeway)
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tickWhileActive() } }
        timer.resume()
        notificationCenter.addObserver(
            self, selector: #selector(applicationWillResignActive), name: UIApplication.willResignActiveNotification,
            object: nil)
        notificationCenter.addObserver(
            self, selector: #selector(applicationDidBecomeActive), name: UIApplication.didBecomeActiveNotification,
            object: nil)
        // Created while the app is already in the foreground: no didBecomeActive follows, so report the foreground now
        // (Android's process lifecycle does the same for a late observer).
        if isActive {
            onResumed()
        }
    }

    static func driving(_ engine: AssignmentEngine) -> AssignmentDriver {
        AssignmentDriver(
            isActive: UIApplication.shared.applicationState == .active,
            onTick: { [weak engine] in engine?.tick() },
            onPaused: { [weak engine] in engine?.onApplicationPaused() },
            onResumed: { [weak engine] in engine?.onApplicationResumed() })
    }

    deinit {
        timer.cancel()
    }

    private func tickWhileActive() {
        if isActive {
            onTick()
        }
    }

    @objc private func applicationWillResignActive() {
        isActive = false
        onPaused()
    }

    @objc private func applicationDidBecomeActive() {
        onResumed()
        isActive = true
    }
}
