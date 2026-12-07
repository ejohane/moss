import Foundation
import EventKit
import MossCore

/// Reads today's events from Apple Calendar (any account set up in macOS) and upserts them as meetings.
/// Read only: Moss never writes to your calendar. Where calendar access is not allowed, screenshot import fills the day.
final class CalendarSync: @unchecked Sendable {
    enum Status: Equatable { case unknown, off, denied, synced(Int) }

    private let store = EKEventStore()

    static var enabled: Bool {
        get { AppModel.defaults.object(forKey: "calendarEnabled") as? Bool ?? false }
        set { AppModel.defaults.set(newValue, forKey: "calendarEnabled") }
    }

    func requestAccess() async -> Bool {
        do {
            if #available(macOS 14.0, *) { return try await store.requestFullAccessToEvents() }
            return try await store.requestAccess(to: .event)
        } catch { return false }
    }

    func sync(moss: Moss, day: Date = Date()) async -> Status {
        guard Self.enabled else { return .off }
        let auth = EKEventStore.authorizationStatus(for: .event)
        if #available(macOS 14.0, *) {
            guard auth == .fullAccess else { return .denied }
        } else {
            guard auth == .authorized else { return .denied }
        }
        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start)!
        let events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .filter { !$0.isAllDay && $0.status != .canceled }
        var count = 0
        for e in events {
            let attendees = (e.attendees ?? []).compactMap { $0.name }.filter { !$0.contains("@") }
            let existing = moss.index.meeting(source: "calendar", externalID: e.calendarItemIdentifier)
            if let existing, existing.title == (e.title ?? ""), existing.start == e.startDate, existing.end == e.endDate { count += 1; continue }
            _ = try? await moss.run("meeting.upsert", ["title": .string(e.title ?? "Busy"), "start": .string(Dates.format(e.startDate)), "end": .string(Dates.format(e.endDate)),
                                                       "attendees": .array(attendees.map(JSON.string)), "source": "calendar",
                                                       "external_id": .string(e.calendarItemIdentifier)],
                                    CommandContext(actor: .system, reason: "calendar sync"))
            count += 1
        }
        return .synced(count)
    }
}
