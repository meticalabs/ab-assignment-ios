import Foundation
import UIKit

@MainActor
final class AssignmentDriver: NSObject {
    static let tickInterval = DispatchTimeInterval.milliseconds(250)
    static let tickLeeway = DispatchTimeInterval.milliseconds(50)

    private let onPaused: @MainActor () -> Void
    private let onResumed: @MainActor () -> Void
    private let timer: any DispatchSourceTimer

    init(
        onTick: @escaping @MainActor () -> Void, onPaused: @escaping @MainActor () -> Void,
        onResumed: @escaping @MainActor () -> Void
    ) {
        self.onPaused = onPaused
        self.onResumed = onResumed
        timer = DispatchSource.makeTimerSource(queue: .main)
        super.init()
        timer.schedule(deadline: .now() + Self.tickInterval, repeating: Self.tickInterval, leeway: Self.tickLeeway)
        timer.setEventHandler { MainActor.assumeIsolated { onTick() } }
        timer.resume()
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(applicationWillResignActive), name: UIApplication.willResignActiveNotification,
            object: nil)
        center.addObserver(
            self, selector: #selector(applicationDidBecomeActive), name: UIApplication.didBecomeActiveNotification,
            object: nil)
    }

    static func driving(_ engine: AssignmentEngine) -> AssignmentDriver {
        AssignmentDriver(
            onTick: { [weak engine] in engine?.tick() },
            onPaused: { [weak engine] in engine?.onApplicationPaused() },
            onResumed: { [weak engine] in engine?.onApplicationResumed() })
    }

    deinit {
        timer.cancel()
    }

    @objc private func applicationWillResignActive() {
        onPaused()
    }

    @objc private func applicationDidBecomeActive() {
        onResumed()
    }
}
