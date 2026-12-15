import Foundation
import os

@MainActor
protocol KeyValueStore: AnyObject {
    func string(forKey key: String) throws -> String?
    func set(_ value: String, forKey key: String)
    func delete(forKey key: String)
    func save()
}

@MainActor
final class UserDefaultsStore: KeyValueStore {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func string(forKey key: String) -> String? {
        defaults.string(forKey: key)
    }

    func set(_ value: String, forKey key: String) {
        defaults.set(value, forKey: key)
    }

    func delete(forKey key: String) {
        defaults.removeObject(forKey: key)
    }

    // UserDefaults persists writes itself; Apple documents synchronize() as unnecessary.
    func save() {}
}

@MainActor
protocol AssignmentClock: AnyObject {
    var utcNow: Date { get }
    var elapsedMilliseconds: Int64 { get }
}

@MainActor
final class SystemClock: AssignmentClock {
    var utcNow: Date { Date() }

    var elapsedMilliseconds: Int64 {
        Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000)
    }
}

// @unchecked: NSLock guards every access; Mutex and OSAllocatedUnfairLock need iOS 18 and 16.
final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Value) {
        update { $0 = newValue }
    }

    func update(_ transform: (inout Value) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        transform(&value)
    }
}

enum AssignmentLog {
    enum Level: Sendable {
        case info
        case warning
        case error
    }

    typealias Handler = @Sendable (Level, String) -> Void

    static let prefix = "[ABAssignment] "
    static let handler = Locked<Handler>(writeToSystemLog)

    private static let logger = Logger(subsystem: "com.metica.abassignment", category: "ABAssignment")

    static func info(_ message: String) {
        handler.get()(.info, prefix + message)
    }

    static func warning(_ message: String) {
        handler.get()(.warning, prefix + message)
    }

    static func error(_ message: String) {
        handler.get()(.error, prefix + message)
    }

    // Public, so the lines show in device logs; messages must therefore never contain a user id or custom id.
    private static func writeToSystemLog(_ level: Level, _ message: String) {
        switch level {
        case .info:
            logger.info("\(message, privacy: .public)")
        case .warning:
            logger.warning("\(message, privacy: .public)")
        case .error:
            logger.error("\(message, privacy: .public)")
        }
    }
}
