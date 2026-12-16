import Foundation

struct QueuedEvent: Equatable {
    let name: String
    let eventId: String
    let eventTimeMs: Int64
    let userId: String
    /// The app version when the event was logged; nil when unknown, and then not sent.
    let appVersion: String?
    let payload: JSONObject
}

struct EventIdentity {
    let eventId: String
    let eventTimeMs: Int64
    let userId: String
}

@MainActor
final class EventQueue {
    static let capacity = 100
    static let storeKey = "metica_assignment_queue_v1"

    private static let nameField = "name"
    private static let payloadField = "payload"
    // Absent in queues stored by Unity 0.1.0; such events get them on load.
    private static let idField = "id"
    private static let timeField = "time"
    private static let userField = "user"
    // Absent in queues stored by Unity 2.2.1 and earlier; such events are sent without an app version.
    private static let appVersionField = "app_version"

    private let store: KeyValueStore
    private var events: [QueuedEvent] = []
    // Reading the stored queue threw this session. Nothing is written then, so the events stored by earlier sessions
    // are not overwritten and load in the next session.
    private var readFailed = false

    init(store: KeyValueStore) {
        self.store = store
    }

    var count: Int { events.count }

    /// Loads events left over from earlier sessions. An event stored by Unity 0.1.0 has only a name and payload: it
    /// gets `newIdentity()`. The device fields stored by Unity 1.0.0 ("env") are ignored.
    func load(newIdentity: () -> EventIdentity) throws {
        events.removeAll()
        let stored: String?
        do {
            stored = try store.string(forKey: Self.storeKey)
        } catch {
            readFailed = true
            throw error
        }
        guard let stored, !stored.isEmpty else {
            return
        }
        let items: [JSONValue]
        do throws(JSONError) {
            guard case .array(let parsed) = try JSON.parse(stored) else {
                throw JSONError(message: "")
            }
            items = parsed
        } catch {
            AssignmentLog.warning("Stored event queue is unreadable and was cleared: " + error.message)
            store.delete(forKey: Self.storeKey)
            return
        }
        var changed = false
        for item in items {
            guard case .object(let entry) = item, case .string(let name) = entry[Self.nameField],
                case .object(let fields) = entry[Self.payloadField]
            else {
                AssignmentLog.warning("Dropped an unreadable stored event.")
                changed = true
                continue
            }
            guard var payload = Self.sendablePayload(fields) else {
                AssignmentLog.warning("Dropped a stored event that cannot be sent: " + name + ".")
                changed = true
                continue
            }
            let identity: EventIdentity
            if let stored = Self.storedIdentity(entry) {
                identity = stored
            } else {
                identity = newIdentity()
                // Unity 0.1.0 cut errors at 256 characters; ingestion would accept a longer string and drop it later.
                Self.capStrings(&payload)
                changed = true
            }
            var appVersion: String?
            if case .string(let stored) = entry[Self.appVersionField] {
                appVersion = stored
            }
            events.append(
                QueuedEvent(
                    name: name, eventId: identity.eventId, eventTimeMs: identity.eventTimeMs, userId: identity.userId,
                    appVersion: appVersion, payload: payload))
        }
        if changed {
            persist()
        }
    }

    func enqueue(_ event: QueuedEvent) {
        events.append(event)
        while events.count > Self.capacity {
            AssignmentLog.warning("Event queue is full; dropped the oldest event " + events[0].name + ".")
            events.removeFirst()
        }
        persist()
    }

    func peekBatch(max: Int) -> [QueuedEvent] {
        var batch: [QueuedEvent] = []
        for event in events {
            if batch.count == max || (!batch.isEmpty && !TextRules.ordinalEquals(event.userId, batch[0].userId)) {
                break
            }
            batch.append(event)
        }
        return batch
    }

    func remove(eventIds: [String]) {
        let countBefore = events.count
        events.removeAll { event in eventIds.contains { TextRules.ordinalEquals($0, event.eventId) } }
        if events.count < countBefore {
            persist()
        }
    }

    static func storedPayload(_ payload: EventPayload) -> JSONObject {
        var stored = JSONObject()
        for (key, value) in payload.entries {
            stored.add(JSONValue(value), forKey: key)
        }
        return stored
    }

    // A time that is not a whole number in the long range (or outside the double range) counts as missing.
    private static func storedIdentity(_ entry: JSONObject) -> EventIdentity? {
        guard case .string(let eventId) = entry[idField], case .number(let time) = entry[timeField],
            case .integer(let eventTimeMs)? = try? time.toLongOrDouble(), case .string(let userId) = entry[userField]
        else {
            return nil
        }
        return EventIdentity(eventId: eventId, eventTimeMs: eventTimeMs, userId: userId)
    }

    private static func capStrings(_ payload: inout JSONObject) {
        for (key, value) in payload.entries {
            if case .string(let text) = value {
                payload.set(.string(EventValidation.cap(text)), forKey: key)
            }
        }
    }

    // The payload with its top-level numbers read as long or double, or nil when it cannot be sent as stored. The
    // library stores flat payloads of numbers in the double range; a number nested in an object or array, or one
    // outside the double range, comes from edited or damaged storage. Same rule and warning as Unity and Android.
    private static func sendablePayload(_ fields: JSONObject) -> JSONObject? {
        var values = JSONObject()
        for (key, value) in fields.entries {
            if case .number(let number) = value {
                guard let converted = try? number.toLongOrDouble() else {
                    return nil
                }
                values.add(JSONValue(converted), forKey: key)
            } else if containsNumber(value) {
                return nil
            } else {
                values.add(value, forKey: key)
            }
        }
        return values
    }

    private static func containsNumber(_ value: JSONValue) -> Bool {
        switch value {
        case .number:
            return true
        case .object(let fields):
            return fields.entries.contains { containsNumber($0.value) }
        case .array(let items):
            return items.contains(where: containsNumber)
        case .null, .bool, .string:
            return false
        }
    }

    // Each event keeps its user id and full payload, game-supplied ids included, until it leaves the queue.
    private func persist() {
        if readFailed {
            return
        }
        let items = events.map { event -> JSONValue in
            .object([
                Self.nameField: .string(event.name),
                Self.payloadField: .object(event.payload),
                Self.idField: .string(event.eventId),
                Self.timeField: .number(JSONNumber(event.eventTimeMs)),
                Self.userField: .string(event.userId),
                Self.appVersionField: event.appVersion.map { .string($0) } ?? .null,
            ])
        }
        store.set(JSON.write(.array(items)), forKey: Self.storeKey)
        store.save()
    }
}

extension JSONValue {
    init(_ value: ABAssignment.EventValue) {
        switch value {
        case .string(let text):
            self = .string(text)
        case .bool(let flag):
            self = .bool(flag)
        case .integer(let number):
            self = .number(JSONNumber(number))
        case .double(let number):
            self = .number(JSONNumber(number))
        }
    }
}
