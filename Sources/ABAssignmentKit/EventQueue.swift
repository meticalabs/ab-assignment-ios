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

@MainActor
final class EventQueue {
    static let capacity = 100
    static let storeKey = "metica_assignment_queue_v1"

    private static let nameField = "name"
    private static let payloadField = "payload"
    private static let idField = "id"
    private static let timeField = "time"
    private static let userField = "user"
    // Absent in queues stored by Unity 2.2.1 and earlier; such events are sent without an app version.
    private static let appVersionField = "app_version"

    private let store: KeyValueStore
    private var events: [QueuedEvent] = []

    init(store: KeyValueStore) {
        self.store = store
    }

    var count: Int { events.count }

    func load() throws {
        events.removeAll()
        let stored = try store.string(forKey: Self.storeKey)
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
        for item in items {
            guard let event = try Self.event(from: item) else {
                AssignmentLog.warning("Dropped an unreadable stored event.")
                continue
            }
            events.append(event)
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

    private static func event(from item: JSONValue) throws -> QueuedEvent? {
        guard case .object(let entry) = item, case .string(let name) = entry[nameField],
            case .object(let fields) = entry[payloadField]
        else {
            return nil
        }
        let payload = try normalizedNumbers(fields)
        guard case .string(let eventId) = entry[idField], case .number(let time) = entry[timeField],
            case .integer(let eventTimeMs) = try time.toLongOrDouble(), case .string(let userId) = entry[userField]
        else {
            return nil
        }
        var appVersion: String?
        if case .string(let stored) = entry[appVersionField] {
            appVersion = stored
        }
        return QueuedEvent(
            name: name, eventId: eventId, eventTimeMs: eventTimeMs, userId: userId, appVersion: appVersion,
            payload: payload)
    }

    private static func normalizedNumbers(_ fields: JSONObject) throws -> JSONObject {
        var values = JSONObject()
        for (key, value) in fields.entries {
            if case .number(let number) = value {
                values.add(JSONValue(try number.toLongOrDouble()), forKey: key)
            } else {
                values.add(value, forKey: key)
            }
        }
        return values
    }

    private func persist() {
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
