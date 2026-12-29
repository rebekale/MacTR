// AgendaCollector.swift — Appointments and tasks from macOS Calendar and Reminders
//
// Reads through EventKit, so every account added in System Settings (iCloud, Google,
// Exchange) shows up. Refreshes on change notifications and once a minute.

import CoreGraphics
import EventKit
import Foundation

struct AgendaEvent: Sendable {
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let place: String?
    let color: CGColor
}

struct AgendaTask: Sendable {
    let title: String
    let due: Date?
    let hasTime: Bool
    let color: CGColor
}

struct Agenda: Sendable {
    /// Today and the next 6 days, by start time.
    var events: [AgendaEvent] = []
    /// Incomplete tasks: earliest due date first, undated last.
    var tasks: [AgendaTask] = []
    /// Why a list cannot be read, or nil when it can.
    var eventsProblem: String?
    var tasksProblem: String?
}

final class AgendaCollector: @unchecked Sendable {

    private let store = EKEventStore()
    private let queue = DispatchQueue(label: "com.thermalvision.agenda")
    private let lock = NSLock()
    private var _agenda = Agenda()
    private var timer: DispatchSourceTimer?
    private var lastSummary = ""

    var agenda: Agenda { lock.withLock { _agenda } }

    init() {
        NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.queue.async { if self.lock.withLock({ self.timer != nil }) { self.refresh() } }
        }
    }

    /// Safe to call on every frame. The first call asks for permission.
    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 60)
        t.setEventHandler { [weak self] in self?.refresh() }
        t.resume()
        timer = t

        // One prompt after the other, so the second does not cover the first.
        store.requestFullAccessToEvents { [weak self] _, error in
            if let error { log("[Agenda] Calendar access: \(error.localizedDescription)") }
            guard let self else { return }
            self.store.requestFullAccessToReminders { _, error in
                if let error { log("[Agenda] Reminders access: \(error.localizedDescription)") }
                self.queue.async { self.refresh() }
            }
        }
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        timer?.cancel()
        timer = nil
    }

    // MARK: - Private (on queue)

    private func refresh() {
        let eventsProblem = Self.problem(for: .event, name: "Calendars")
        let tasksProblem = Self.problem(for: .reminder, name: "Reminders")
        store.refreshSourcesIfNecessary()

        let events = eventsProblem == nil ? readEvents() : []
        lock.withLock {
            _agenda.events = events
            _agenda.eventsProblem = eventsProblem
            _agenda.tasksProblem = tasksProblem
            if tasksProblem != nil { _agenda.tasks = [] }
        }
        guard tasksProblem == nil else { return logSummary() }

        let predicate = store.predicateForIncompleteReminders(
            withDueDateStarting: nil, ending: nil, calendars: nil)
        store.fetchReminders(matching: predicate) { [weak self] reminders in
            guard let self, let reminders else { return }
            let tasks = reminders.map { r in
                AgendaTask(title: r.title ?? "Untitled",
                           due: r.dueDateComponents.flatMap(Calendar.current.date(from:)),
                           hasTime: r.dueDateComponents?.hour != nil,
                           color: r.calendar?.cgColor ?? Color.blue)
            }.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
            self.lock.withLock { self._agenda.tasks = tasks }
            self.queue.async { self.logSummary() }
        }
    }

    private func readEvents() -> [AgendaEvent] {
        let today = Calendar.current.startOfDay(for: Date())
        guard let end = Calendar.current.date(byAdding: .day, value: 7, to: today) else { return [] }
        return store.events(matching: store.predicateForEvents(withStart: today, end: end, calendars: nil))
            .filter { event in
                event.status != .canceled && !(event.attendees ?? []).contains {
                    $0.isCurrentUser && $0.participantStatus == .declined
                }
            }
            .map { event in
                // Meeting links are too long to read on the panel.
                let place = event.location?.split(whereSeparator: \.isNewline).first.map(String.init)
                return AgendaEvent(title: event.title ?? "Untitled",
                                   start: event.startDate, end: event.endDate,
                                   allDay: event.isAllDay,
                                   place: place?.contains("://") == true ? nil : place,
                                   color: event.calendar?.cgColor ?? Color.blue)
            }
            .sorted { $0.start < $1.start }
    }

    private static func problem(for type: EKEntityType, name: String) -> String? {
        switch EKEventStore.authorizationStatus(for: type) {
        case .fullAccess: nil
        case .notDetermined: "Waiting for permission: allow \(name) on your main screen"
        default: "Allow MacTR in System Settings › Privacy & Security › \(name)"
        }
    }

    /// Counts only: titles are private and the system log is not.
    private func logSummary() {
        let a = agenda
        let summary = "\(a.events.count) events, \(a.tasks.count) tasks, "
            + "\(a.eventsProblem == nil ? store.calendars(for: .event).count : 0) calendars"
            + (a.eventsProblem.map { ". \($0)" } ?? "") + (a.tasksProblem.map { ". \($0)" } ?? "")
        guard summary != lastSummary else { return }
        lastSummary = summary
        log("[Agenda] \(summary)")
    }
}
