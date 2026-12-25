import AppKit
import SwiftUI
import EventKit
import Combine
import QuartzCore

// MARK: - Persistent model
struct Order: Codable, Identifiable {
    var id = UUID()
    var title: String
    var note: String = ""
    var created = Date()
    var scheduled: Date?
    var allDay = false
    var eventKey: String?
    var done = false
    var filed = false
    var dismissed: Bool? = nil
    var projectID: UUID? = nil
}
struct Ticket: Codable, Identifiable {
    var id = UUID()
    var printed = Date()
    var filed: Date?
    var orderIDs: [UUID]
    var detached = false
    var projectID: UUID? = nil
    var title: String? = nil
    var tags: [String]? = nil
    var focusSeconds: Int? = nil
    var focusSessions: Int? = nil
}
// A named ticket is a planning container. Its checklist uses the same
// Order IDs as the pad and printed receipts, so moving it never copies work.
struct NamedTicket: Codable, Identifiable {
    var id = UUID()
    var title: String
    var tags: [String] = []
    var due: Date? = nil
    var notes: String = ""
    var created = Date()
    var completed = false
    var dismissed = false
    var calendarKey: String? = nil
    var focusSeconds = 0
    var focusSessions = 0
}
struct ChecklistDraft: Identifiable {
    var id = UUID()
    var title: String = ""
    var done = false
}
enum RailDragPhase { case began, moved, ended }

struct Ledger: Codable {
    var orders: [Order] = []
    var active: Ticket?
    var archive: [Ticket] = []
    var preferredCalendar: String? // migration from earlier single-calendar preference
    var includedCalendarIDs: [String]? // nil means use initial defaults
    var namedTickets: [NamedTicket]? = nil
    var workingTicketID: UUID? = nil
    var railCalendarIDs: [String]? = nil
    var autoRailEvents: Bool? = nil
}
struct CalendarChoice: Identifiable {
    var id: String
    var name: String
    var defaultIncluded: Bool
    var defaultRail: Bool
}

// Paper typefaces come from the user's installed fonts. No third-party
// font files are redistributed. Resolve the PostScript name, not just the
// filename, since SwiftUI needs the installed font's internal name.
struct PaperFontOption {
    let label: String
    let face: String
}
enum PaperFonts {
    private static func resolve(_ label: String, names: [String]) -> PaperFontOption? {
        for name in names {
            if let font = NSFont(name: name, size: 14) {
                return PaperFontOption(label: label, face: font.fontName)
            }
        }
        return nil
    }
    static let rounded = resolve("Arial Rounded", names: ["ArialRoundedMTBold", "Arial Rounded MT Bold"])
    static let futura = resolve("Futura", names: ["Futura-Medium", "Futura"])
    // Font Book families, including fonts the user installs in the future.
    // Prefer the regular or medium face, rather than an arbitrary italic.
    static let installed: [PaperFontOption] = {
        let manager = NSFontManager.shared
        return manager.availableFontFamilies.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.compactMap { family in
            let members = (manager.availableMembers(ofFontFamily: family) ?? []).filter { $0.count >= 2 }
            let styles = ["regular", "normal", "roman", "book", "medium", "plain"]
            let preferred = styles.compactMap { style in
                members.first(where: { ($0[1] as? String)?.lowercased() == style })
            }.first
            guard let member = preferred ?? members.first, let name = member[0] as? String,
                  let font = NSFont(name: name, size: 14) else { return nil }
            return PaperFontOption(label: family, face: font.fontName)
        }
    }()
    static func font(_ selection: String, size: CGFloat) -> Font {
        if !selection.isEmpty, let font = NSFont(name: selection, size: size) {
            return .custom(font.fontName, fixedSize: size)
        }
        if let rounded = rounded { return .custom(rounded.face, fixedSize: size) }
        return .system(size: size, weight: .medium, design: .rounded)
    }
}


final class Desk: ObservableObject {
    @Published private(set) var ledger = Ledger()
    @Published var calendars: [CalendarChoice] = []
    @Published var calendarMessage = "Connect your Mac calendars to import today's events."
    @Published var calendarBusy = false
    @Published var storageError: String?
    @Published var isFiling = false
    @Published var spikeTargeted = false
    @Published var receiptHint: String?
    @Published var paperTension: CGFloat = 0
    @Published var draggingProjectID: UUID?
    @Published var railMessage: String?
    @Published var padTargeted = false
    @Published var railTargeted = false
    @Published var railPage = 0
    @Published var requestNameFocus = 0
    var requestNewCheck: (() -> Void)?
    var requestOpenCheck: ((UUID) -> Void)?
    var requestParkCheck: (() -> Void)?
    var railDrag: ((UUID, NSPoint, RailDragPhase) -> Void)?
    var timerAssociation: ((UUID?) -> Void)?
    var finishProjectFocus: ((UUID) -> Void)?
    @Published var paperFontName = UserDefaults.standard.string(forKey: "PaperTypeface") ?? ""
    func choosePaperFont(_ face: String) {
        paperFontName = face
        UserDefaults.standard.set(face, forKey: "PaperTypeface")
    }
    var paperMoved: ((NSPoint, Bool) -> Void)?
    var beginPaperDrag: (() -> Void)?
    var tearPaper: (() -> Void)?
    var requestFiling: (() -> Void)?
    private let store = EKEventStore()
    private var observer: NSObjectProtocol?
    private var timer: Timer?
    private let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("OrderUp", isDirectory: true)
    private var file: URL { folder.appendingPathComponent("ledger.json") }

    init() {
        if FileManager.default.fileExists(atPath: file.path) {
            do { ledger = try JSONDecoder().decode(Ledger.self, from: Data(contentsOf: file)) }
            catch { storageError = "Could not read the saved ledger. It has not been overwritten." }
        }
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            self?.syncIfAllowed()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.syncIfAllowed() }
        if EKEventStore.authorizationStatus(for: .event) == .fullAccess { syncIfAllowed() }
    }
    deinit {
        if let observer = observer { NotificationCenter.default.removeObserver(observer) }
        timer?.invalidate()
    }
    private func save() {
        if storageError?.contains("not been overwritten") == true { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(ledger).write(to: file, options: [.atomic])
            storageError = nil
        } catch { storageError = "Could not save changes: \(error.localizedDescription)" }
    }
    var openOrders: [Order] {
        ledger.orders.filter { !$0.filed && $0.dismissed != true && showsOrder($0) && $0.projectID == ledger.workingTicketID }.sorted {
            if $0.done != $1.done { return !$0.done }
            return ($0.scheduled ?? $0.created) < ($1.scheduled ?? $1.created)
        }
    }
    var projects: [NamedTicket] { ledger.namedTickets ?? [] }
    var workingProject: NamedTicket? { projects.first { $0.id == ledger.workingTicketID && !$0.completed && !$0.dismissed } }
    var railProjects: [NamedTicket] {
        projects.filter { !$0.completed && !$0.dismissed && $0.id != ledger.workingTicketID && projectVisible($0) }
            .sorted {
                if let a = $0.due, let b = $1.due, a != b { return a < b }
                if ($0.due != nil) != ($1.due != nil) { return $0.due != nil }
                return $0.created < $1.created
            }
    }
    func project(_ id: UUID?) -> NamedTicket? { projects.first { $0.id == id } }
    func checklist(_ id: UUID) -> [Order] {
        ledger.orders.filter { $0.projectID == id && !$0.filed && $0.dismissed != true }
    }
    private func projectVisible(_ ticket: NamedTicket) -> Bool {
        guard let source = ticket.calendarKey?.split(separator: "|", maxSplits: 1).first else { return true }
        if let ids = ledger.includedCalendarIDs { return ids.contains(String(source)) }
        return true
    }
    private func mutateProject(_ id: UUID, _ edit: (inout NamedTicket) -> Void) {
        guard let index = ledger.namedTickets?.firstIndex(where: { $0.id == id }) else { return }
        if var item = ledger.namedTickets?[index] {
            edit(&item)
            ledger.namedTickets?[index] = item
        }
    }
    func saveProject(id: UUID?, title: String, tags: String, due: Date?, notes: String, tasks: [ChecklistDraft]) {
        guard !isFiling, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let id = id, ledger.active?.projectID == id {
            railMessage = "Return the printed receipt before editing this ticket."; return
        }
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let labels = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let projectID = id ?? UUID()
        if id == nil {
            var ticket = NamedTicket(id: projectID, title: clean)
            ticket.tags = labels; ticket.due = due; ticket.notes = notes
            if ledger.namedTickets == nil { ledger.namedTickets = [] }
            ledger.namedTickets?.append(ticket)
        } else {
            mutateProject(projectID) { $0.title = clean; $0.tags = labels; $0.due = due; $0.notes = notes }
        }
        let cleaned = tasks.filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let keep = Set(cleaned.map(\.id))
        // Only unprinted/unfiled checklist entries are editable. Preserve
        // imported order records as dismissed so a later sync cannot duplicate.
        for i in ledger.orders.indices where ledger.orders[i].projectID == projectID && !ledger.orders[i].filed && !keep.contains(ledger.orders[i].id) {
            ledger.orders[i].dismissed = true
        }
        for task in cleaned {
            let name = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if let i = ledger.orders.firstIndex(where: { $0.id == task.id && $0.projectID == projectID && !$0.filed }) {
                ledger.orders[i].title = name; ledger.orders[i].done = task.done; ledger.orders[i].dismissed = false
            } else {
                ledger.orders.append(Order(id: task.id, title: name, done: task.done, projectID: projectID))
            }
        }
        save()
    }
    // Naming the current pad makes its existing visible orders a named
    // check. Starting a fresh check instead leaves the daily work untouched.
    @discardableResult
    func nameCurrentCheck(_ value: String, useDefault: Bool = false) -> UUID? {
        guard !isFiling else { return nil }
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = ledger.workingTicketID {
            if !clean.isEmpty && clean != project(id)?.title {
                mutateProject(id) { $0.title = clean }
                if ledger.active?.projectID == id { ledger.active?.title = clean }
                save()
            }
            return id
        }
        guard ledger.active == nil else {
            railMessage = "Return the printed receipt before naming this check."; return nil
        }
        if !useDefault && (clean.isEmpty || clean == "Guest check") { return nil }
        let title = clean.isEmpty || clean == "Guest check" ? "Guest check · " + Date().formatted(date: .abbreviated, time: .omitted) : clean
        let currentOrders = Set(openOrders.map(\.id))
        let item = NamedTicket(title: title)
        if ledger.namedTickets == nil { ledger.namedTickets = [] }
        ledger.namedTickets?.append(item)
        for index in ledger.orders.indices where currentOrders.contains(ledger.orders[index].id) {
            ledger.orders[index].projectID = item.id
        }
        ledger.workingTicketID = item.id
        save()
        return item.id
    }
    func startFreshCheck() {
        guard !isFiling, ledger.active == nil else {
            railMessage = "Return the existing receipt before starting a fresh check."; return
        }
        if let old = workingProject, old.title.isEmpty {
            if checklist(old.id).isEmpty { mutateProject(old.id) { $0.dismissed=true } }
            else { mutateProject(old.id) { $0.title="Untitled ticket" } }
        }
        let item = NamedTicket(title: "")
        if ledger.namedTickets == nil { ledger.namedTickets = [] }
        ledger.namedTickets?.append(item)
        ledger.workingTicketID = item.id
        requestNameFocus += 1
        railMessage = nil
        save()
    }
    func preparePeel() -> UUID? {
        if let id = ledger.workingTicketID {
            if project(id)?.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                _ = nameCurrentCheck("Guest check · " + Date().formatted(date: .abbreviated, time: .omitted))
            }
            return id
        }
        return nameCurrentCheck("Guest check", useDefault: true)
    }
    func parkLooseReceipt() {
        guard !isFiling, let active = ledger.active else { return }
        if let id = active.projectID {
            ledger.workingTicketID = id; parkProject(); return
        }
        let item = NamedTicket(title: "Guest check · " + active.printed.formatted(date: .abbreviated,time: .omitted))
        if ledger.namedTickets == nil { ledger.namedTickets = [] }
        ledger.namedTickets?.append(item)
        let orderIDs = Set(active.orderIDs)
        for i in ledger.orders.indices where orderIDs.contains(ledger.orders[i].id) { ledger.orders[i].projectID = item.id }
        ledger.workingTicketID = nil; ledger.active = nil; receiptHint = nil
        save()
    }
    func activateProject(_ id: UUID) {
        guard !isFiling, let item = project(id), !item.completed, !item.dismissed else { return }
        if let active = ledger.active, active.projectID != id {
            railMessage = "Return the current receipt to its pad before switching tickets."
            return
        }
        railMessage = nil
        ledger.workingTicketID = id
        save()
    }
    func parkProject() {
        guard !isFiling, let id = ledger.workingTicketID else { return }
        if ledger.active?.projectID == id { ledger.active = nil }
        ledger.workingTicketID = nil
        receiptHint = nil; railMessage = nil
        save()
    }
    func dismissProject(_ id: UUID) {
        guard !isFiling, ledger.active?.projectID != id else { return }
        mutateProject(id) { $0.dismissed = true }
        if ledger.workingTicketID == id { ledger.workingTicketID = nil }
        save()
    }
    func recordFocus(_ id: UUID?, seconds: Int, completedSession: Bool) {
        guard let id = id, seconds > 0 else { return }
        mutateProject(id) {
            $0.focusSeconds += seconds
            if completedSession { $0.focusSessions += 1 }
        }
        if ledger.active?.projectID == id, let item = project(id) {
            ledger.active?.focusSeconds = item.focusSeconds
            ledger.active?.focusSessions = item.focusSessions
        }
        save()
    }
    var railCalendarIDs: Set<String> {
        Set(ledger.railCalendarIDs ?? calendars.filter(\.defaultRail).map(\.id))
    }
    var autoRailEvents: Bool { ledger.autoRailEvents ?? true }
    func setAutoRail(_ enabled: Bool) {
        ledger.autoRailEvents = enabled; save(); syncIfAllowed()
    }
    func setRailCalendar(_ id: String, included: Bool) {
        var ids = railCalendarIDs
        if included { ids.insert(id) } else { ids.remove(id) }
        ledger.railCalendarIDs = ids.sorted(); save(); syncIfAllowed()
    }
    var activeOrders: [Order] {
        guard let ticket = ledger.active else { return [] }
        return ticket.orderIDs.compactMap { id in ledger.orders.first { $0.id == id } }
    }
    var pending: Int { openOrders.filter { !$0.done }.count }
    var canFile: Bool { ledger.active?.detached == true && !activeOrders.isEmpty && activeOrders.allSatisfy(\.done) }
    // Older receipts and manual work are never removed. Turning a calendar
    // off hides its unfiled orders, except those already on a printed sheet.
    private func showsOrder(_ order: Order) -> Bool {
        guard let source = order.eventKey?.split(separator: "|", maxSplits: 1).first else { return true }
        if ledger.active?.orderIDs.contains(order.id) == true || (order.projectID != nil && order.projectID == ledger.workingTicketID) { return true }
        if let ids = ledger.includedCalendarIDs { return ids.contains(String(source)) }
        if let old = ledger.preferredCalendar { return old == String(source) }
        return true
    }
    var includedCalendarIDs: Set<String> {
        if let ids = ledger.includedCalendarIDs { return Set(ids) }
        if let old = ledger.preferredCalendar { return [old] }
        return Set(calendars.filter(\.defaultIncluded).map(\.id))
    }
    func setCalendar(_ id: String, included: Bool) {
        var selected = includedCalendarIDs
        if included { selected.insert(id) } else { selected.remove(id) }
        setCalendars(selected)
    }
    func setCalendars(_ ids: Set<String>) {
        ledger.includedCalendarIDs = ids.sorted()
        ledger.preferredCalendar = nil
        save()
        syncIfAllowed()
    }
    private func includeByDefault(_ calendar: EKCalendar) -> Bool {
        let title = calendar.title.lowercased()
        let excluded = ["holiday", "birthday", "helgdag", "feiertag", "jour férié", "jours fériés"]
        return calendar.type != .birthday && !excluded.contains(where: { title.contains($0) })
    }
    func add(_ title: String, note: String = "") {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if ledger.workingTicketID != nil && ledger.active != nil { return }
        ledger.orders.append(Order(title: clean, note: note.trimmingCharacters(in: .whitespacesAndNewlines), projectID: ledger.workingTicketID))
        save()
    }
    func toggle(_ id: UUID) {
        guard !isFiling else { return }
        receiptHint = nil
        guard let index = ledger.orders.firstIndex(where: { $0.id == id && !$0.filed }) else { return }
        ledger.orders[index].done.toggle(); save()
    }
    func remove(_ id: UUID) {
        guard ledger.active?.orderIDs.contains(id) != true else { return }
        ledger.orders.removeAll { $0.id == id && !$0.filed && $0.eventKey == nil }
        save()
    }
    func dismissCalendarOrder(_ id: UUID) {
        guard ledger.active?.orderIDs.contains(id) != true,
              let i = ledger.orders.firstIndex(where: { $0.id == id && !$0.filed && $0.eventKey != nil })
        else { return }
        ledger.orders[i].dismissed = true
        save()
    }
    func printTicket() {
        guard !isFiling, ledger.active == nil, !openOrders.isEmpty else { return }
        if let id = ledger.workingTicketID, project(id)?.title.isEmpty == true {
            _ = nameCurrentCheck("Untitled ticket")
        }
        let item = workingProject
        ledger.active = Ticket(orderIDs: openOrders.map(\.id), projectID: item?.id, title: item?.title,
                               tags: item?.tags, focusSeconds: item?.focusSeconds, focusSessions: item?.focusSessions)
        save()
    }
    func detach() {
        guard ledger.active?.detached == false else { return }
        ledger.active?.detached = true; save()
    }
    func returnTicket() {
        guard !isFiling else { return }
        receiptHint = nil
        ledger.active = nil; save()
    }
    func fileTicket() {
        guard canFile, let active = ledger.active else { return }
        if let id = active.projectID { finishProjectFocus?(id) }
        guard var ticket = ledger.active else { return }
        ticket.filed = Date()
        if let id = ticket.projectID, let item = project(id) {
            ticket.focusSeconds = item.focusSeconds; ticket.focusSessions = item.focusSessions
            mutateProject(id) { $0.completed = true }
            ledger.workingTicketID = nil
        }
        for i in ledger.orders.indices where ticket.orderIDs.contains(ledger.orders[i].id) {
            ledger.orders[i].filed = true
        }
        ledger.archive.insert(ticket, at: 0); ledger.active = nil; save()
    }
    func undoLastFile() {
        guard !isFiling else { return }
        guard ledger.active == nil, !ledger.archive.isEmpty else { return }
        var ticket = ledger.archive.removeFirst()
        for i in ledger.orders.indices where ticket.orderIDs.contains(ledger.orders[i].id) {
            ledger.orders[i].filed = false
        }
        ticket.filed = nil
        if let id = ticket.projectID { mutateProject(id) { $0.completed = false } }
        ledger.workingTicketID = ticket.projectID
        ledger.active = ticket; save()
    }
    func orders(for ticket: Ticket) -> [Order] {
        ticket.orderIDs.compactMap { id in ledger.orders.first { $0.id == id } }
    }
    func connectCalendar() {
        guard !calendarBusy else { return }
        if EKEventStore.authorizationStatus(for: .event) == .fullAccess { syncIfAllowed(); return }
        calendarBusy = true
        store.requestFullAccessToEvents { [weak self] granted, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.calendarBusy = false
                if granted { self.syncIfAllowed() }
                else { self.calendarMessage = error?.localizedDescription ?? "Calendar access was not granted. Open System Settings > Privacy & Security > Calendars to enable it." }
            }
        }
    }
    func syncIfAllowed() {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return }
        let available = store.calendars(for: .event)
        calendars = available.map { calendar in
            CalendarChoice(id: calendar.calendarIdentifier,
                           name: "\(calendar.title) · \(calendar.source.title)",
                           defaultIncluded: includeByDefault(calendar),
                           defaultRail: ["homework", "assignment", "deadline"].contains { calendar.title.lowercased().contains($0) })
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        // Persist the initial defaults once, including the old single-choice
        // setting if present. Future changes are explicit and reversible.
        if ledger.includedCalendarIDs == nil && !available.isEmpty {
            ledger.includedCalendarIDs = includedCalendarIDs.sorted()
            ledger.preferredCalendar = nil
        }
        let selected = includedCalendarIDs
        let wanted = available.filter { selected.contains($0.calendarIdentifier) }
        if wanted.isEmpty {
            save()
            calendarMessage = available.isEmpty ? "No calendars found. Add your Google account in Apple Calendar." : "No calendars selected. Choose the calendars you want to import."
            return
        }
        let day = Calendar.current.startOfDay(for: Date())
        guard let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: day) else { return }
        let horizon = Calendar.current.date(byAdding: .day, value: 7, to: day) ?? tomorrow
        let predicate = store.predicateForEvents(withStart: day, end: autoRailEvents ? horizon : tomorrow, calendars: wanted)
        let events = store.events(matching: predicate).filter { $0.status != .canceled }
        let railIDs = autoRailEvents ? railCalendarIDs : []
        if ledger.railCalendarIDs == nil { ledger.railCalendarIDs = railCalendarIDs.sorted() }
        var added = 0
        for event in events {
            guard let start = event.startDate else { continue }
            let key = "\(event.calendar.calendarIdentifier)|\(event.calendarItemIdentifier)|\(Int(start.timeIntervalSince1970))"
            let title = event.title ?? "Untitled calendar event"
            let existingProject = projects.first { $0.calendarKey == key }
            if existingProject != nil { continue } // user edits and checkoffs stay intact
            if let i = ledger.orders.firstIndex(where: { $0.eventKey == key }) {
                if !ledger.orders[i].filed && ledger.orders[i].projectID == nil {
                    if railIDs.contains(event.calendar.calendarIdentifier),
                       ledger.orders[i].dismissed != true, ledger.active?.orderIDs.contains(ledger.orders[i].id) != true {
                        var item = NamedTicket(title: title, tags: [event.calendar.title], due: start, calendarKey: key)
                        item.created = day
                        if ledger.namedTickets == nil { ledger.namedTickets = [] }
                        ledger.namedTickets?.append(item)
                        ledger.orders[i].projectID = item.id
                    } else if start < tomorrow {
                        ledger.orders[i].title = title
                        ledger.orders[i].scheduled = start
                        ledger.orders[i].allDay = event.isAllDay
                    }
                }
            } else if railIDs.contains(event.calendar.calendarIdentifier) {
                var item = NamedTicket(title: title, tags: [event.calendar.title], due: start, calendarKey: key)
                item.created = day
                if ledger.namedTickets == nil { ledger.namedTickets = [] }
                ledger.namedTickets?.append(item)
                ledger.orders.append(Order(title: "Complete", note: event.calendar.title, scheduled: start,
                                           allDay: event.isAllDay, eventKey: key, projectID: item.id))
                added += 1
            } else if start < tomorrow {
                ledger.orders.append(Order(title: title, note: event.calendar.title, scheduled: start, allDay: event.isAllDay, eventKey: key))
                added += 1
            }
        }
        save()
        calendarMessage = "Synced \(wanted.count) calendars · \(added) new orders / tickets"
    }
}

// MARK: - Desktop objects
let ink = Color(red: 0.16, green: 0.22, blue: 0.21)
let green = Color(red: 0.20, green: 0.37, blue: 0.30)
let paper = Color(red: 0.99, green: 0.97, blue: 0.91)
let muted = Color(red: 0.40, green: 0.43, blue: 0.39)
let padWidth: CGFloat = 285
let padHeight: CGFloat = 440
let printerWidth: CGFloat = 298
let printerIdleHeight: CGFloat = 202
let spikeWidth: CGFloat = 208
let spikeHeight: CGFloat = 280

// Dedicated, invisible grab handles let the actual objects be dragged without
// interfering with the text fields, paper checkboxes or physical feed button.
final class GripView: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
}
struct ObjectGrip: NSViewRepresentable {
    func makeNSView(context: Context) -> GripView { GripView() }
    func updateNSView(_ nsView: GripView, context: Context) {}
}

struct Perforation: View {
    var body: some View {
        GeometryReader { g in
            Path { p in
                p.move(to: CGPoint(x: 0, y: 1))
                p.addLine(to: CGPoint(x: g.size.width, y: 1))
            }.stroke(ink.opacity(0.32), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }.frame(height: 2)
    }
}
struct TicketEdge: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let w = r.width, h = r.height
        guard w > 4, h > 6 else { return p }
        let teeth = max(1, Int(w / 7.5))
        // Slightly irregular cut at the top; the slot casts a shadow over
        // it until the receipt is pulled free.
        p.move(to: CGPoint(x: r.minX+1.6, y: r.minY+1.6))
        for index in 0..<teeth {
            let x = r.minX+CGFloat(index+1)*w/CGFloat(teeth)
            p.addLine(to: CGPoint(x: x-w/CGFloat(teeth)*0.45, y: r.minY+0.6))
            p.addLine(to: CGPoint(x: min(r.maxX-1.6,x), y: r.minY+1.6))
        }
        p.addQuadCurve(to: CGPoint(x: r.maxX-2, y: r.maxY-6),
                       control: CGPoint(x: r.maxX+0.9, y: r.midY))
        // The lower corners lift slightly, like paper fresh off a roll.
        for index in (0..<teeth).reversed() {
            let x = r.minX+CGFloat(index)*w/CGFloat(teeth)
            let mid = x+w/CGFloat(teeth)/2
            let bow = 3.2*pow((mid-r.midX)/(w/2),2)
            p.addLine(to: CGPoint(x: mid, y: r.maxY-1.0-bow))
            p.addLine(to: CGPoint(x: max(r.minX+2,x), y: r.maxY-2.8-bow))
        }
        p.addQuadCurve(to: CGPoint(x: r.minX+1.6, y: r.minY+1.6),
                       control: CGPoint(x: r.minX-0.9, y: r.minY+h*0.55))
        p.closeSubpath()
        return p
    }
}

// Restore the earlier, understated matte receipt finish. Depth comes
// from the silhouette and movement, not dark bands painted on the sheet.
struct PaperFinish: View {
    var body: some View {
        TicketEdge().fill(LinearGradient(colors: [
            Color(red: 0.96, green: 0.94, blue: 0.87),
            paper,
            Color.white.opacity(0.96)
        ], startPoint: .top, endPoint: .bottom))
    }
}

struct PaperRules: View {
    var body: some View {
        GeometryReader { geo in
            Path { p in
                for y in stride(from: CGFloat(15), to: geo.size.height, by: 23) {
                    p.move(to: CGPoint(x: 0, y: y))
                    p.addLine(to: CGPoint(x: geo.size.width, y: y))
                }
            }.stroke(Color(red: 0.45, green: 0.65, blue: 0.59).opacity(0.23), lineWidth: 0.6)
        }.allowsHitTesting(false)
    }
}

struct OrderLine: View {
    var order: Order
    var thermal = false
    var paperFontName = ""
    var action: () -> Void
    private var timeLabel: String {
        if order.allDay { return "ALL DAY" }
        if let date = order.scheduled {
            return Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(date: .abbreviated, time: .shortened)
        }
        return ""
    }
    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 1).stroke(ink.opacity(0.58), lineWidth: 0.8).frame(width: 12, height: 12)
                    if order.done {
                        Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(green).rotationEffect(.degrees(-8))
                    }
                }.padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(order.title)
                        .font(PaperFonts.font(paperFontName, size: thermal ? 11.5 : 14))
                        .strikethrough(order.done, color: green).foregroundStyle(order.done ? muted : ink)
                        .fixedSize(horizontal: false, vertical: true)
                    if !thermal && !order.note.isEmpty {
                        Text(order.note).font(PaperFonts.font(paperFontName, size: 11)).foregroundStyle(muted)
                    }
                }
                Spacer(minLength: 0)
                if !timeLabel.isEmpty {
                    Text(timeLabel).font(.system(size: 8, design: .monospaced)).foregroundStyle(muted).lineLimit(1)
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel("\(order.title), \(order.done ? "completed" : "not completed")")
    }
}

// MARK: - Real paper server pad
struct PaperCorner: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x:0,y:0))
        p.addQuadCurve(to:CGPoint(x:r.maxX,y:r.maxY),control:CGPoint(x:r.width*0.84,y:r.height*0.13))
        p.addLine(to:CGPoint(x:0,y:r.maxY))
        p.closeSubpath();return p
    }
}
struct PadView: View {
    @ObservedObject var desk: Desk
    @State private var draft = ""
    @State private var note = ""
    @State private var showCalendar = false
    @State private var editWorking = false
    @State private var titleDraft = "Guest check"
    @State private var peelID: UUID?
    @SwiftUI.FocusState private var titleFocused: Bool
    var body: some View {
        ZStack(alignment: .topLeading) {
            // Kraft backing and the exposed edges of the unused paper stack.
            RoundedRectangle(cornerRadius: 4).fill(Color(red: 0.37, green: 0.30, blue: 0.21))
                .frame(width: 248, height: 408).offset(x: 17, y: 20)
                .shadow(color: .black.opacity(0.32), radius: 7, x: 2, y: 5)
            ForEach(0..<4, id: \.self) { index in
                Rectangle().fill(index % 2 == 0 ? Color(red: 0.86, green: 0.84, blue: 0.76) : paper)
                    .frame(width: 247, height: 401).offset(x: 17 + CGFloat(index) * 0.25, y: 21 - CGFloat(index) * 1.5)
            }
            VStack(spacing: 0) {
                // This is printed on a glued, dark green binding; it is also
                // the grab handle for moving the whole notepad.
                ZStack {
                    LinearGradient(colors: [Color(red: 0.22, green: 0.37, blue: 0.30), Color(red: 0.12, green: 0.24, blue: 0.19)], startPoint: .top, endPoint: .bottom)
                    HStack {
                        Text("O R D E R   U P").font(.system(size: 9, weight: .semibold, design: .monospaced)).tracking(1)
                        Spacer()
                        Image(systemName: "line.3.horizontal").font(.system(size: 10, weight: .medium))
                    }.foregroundStyle(.white.opacity(0.7)).padding(.horizontal, 13)
                    ObjectGrip()
                }.frame(height: 26)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 4) {
                                TextField("Name this check…", text: $titleDraft)
                                    .textFieldStyle(.plain)
                                    .font(PaperFonts.font(desk.paperFontName, size: 20))
                                    .foregroundStyle(green)
                                    .focused($titleFocused)
                                    .onSubmit { commitTitle(); titleFocused = false }
                                    .help("Type a name here and press Return")
                                Button { titleFocused = true } label: {
                                    Image(systemName: "pencil").font(.system(size: 9)).foregroundStyle(muted)
                                }.buttonStyle(.plain).help("Rename this check")
                            }
                            if let item = desk.workingProject, !item.tags.isEmpty {
                                Text(item.tags.joined(separator: " · ")).font(.system(size: 9, design: .monospaced)).lineLimit(1)
                            } else {
                                Text(Date().formatted(date: .abbreviated, time: .omitted)).font(.system(size: 10, design: .monospaced))
                            }
                        }
                        Spacer(minLength: 1)
                        Text("No. \(String(format: "%03d", desk.ledger.archive.count + 1))")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(Color(red: 0.65, green: 0.24, blue: 0.21))
                    }.foregroundStyle(green)
                    if let item = desk.workingProject {
                        HStack(spacing: 8) {
                            Button { commitTitle(); desk.requestParkCheck?() } label: { Label("RAIL", systemImage: "arrow.uturn.backward") }
                            Button { editWorking = true } label: { Image(systemName: "tag") }.disabled(desk.ledger.active != nil).help("Tags, due date and ticket details")
                            Button { desk.timerAssociation?(item.id) } label: { Image(systemName: "timer") }
                            Spacer()
                            if item.focusSeconds > 0 { Text(focusLabel(item.focusSeconds)) }
                            if let due = item.due { Text(due.formatted(date: .abbreviated, time: .omitted)).lineLimit(1) }
                        }.buttonStyle(.plain).font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundStyle(green)
                            .popover(isPresented: $editWorking) {
                                NamedTicketEditor(desk: desk, original: item, dismiss: { editWorking = false }).id(item.id)
                            }
                    }
                    Rectangle().fill(green.opacity(0.7)).frame(height: 0.8)
                    HStack {
                        Text("ORDER").font(.system(size: 9, weight: .bold, design: .monospaced))
                        Button { commitTitle(); desk.requestNewCheck?() } label: {
                            Image(systemName: "doc.badge.plus").font(.system(size: 12))
                        }.buttonStyle(.plain).help("Start a fresh named check (keeps existing orders)")
                        Spacer()
                        Text("\(desk.pending) OPEN").font(.system(size: 9, weight: .bold, design: .monospaced))
                    }.foregroundStyle(green)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 5) {
                            TextField("Write a new order…", text: $draft).textFieldStyle(.plain).font(PaperFonts.font(desk.paperFontName, size: 14)).foregroundStyle(ink).onSubmit(add)
                            Button(action: add) {
                                Image(systemName: "plus").font(.system(size: 12, weight: .bold)).foregroundStyle(green)
                            }.buttonStyle(.plain).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).help("Add order")
                        }.frame(height: 23)
                        TextField("Note (optional)", text: $note).textFieldStyle(.plain).font(PaperFonts.font(desk.paperFontName, size: 12)).foregroundStyle(muted).onSubmit(add).frame(height: 19)
                    }.background(PaperRules())
                    Rectangle().fill(green.opacity(0.5)).frame(height: 0.6)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(desk.openOrders) { order in
                                OrderLine(order: order, paperFontName: desk.paperFontName) { desk.toggle(order.id) }
                                    .padding(.vertical, 4)
                                    .contextMenu {
                                        if desk.ledger.active?.orderIDs.contains(order.id) != true {
                                            if order.eventKey == nil {
                                                Button("Remove order", role: .destructive) { desk.remove(order.id) }
                                            } else {
                                                Button("Dismiss local calendar order") { desk.dismissCalendarOrder(order.id) }
                                            }
                                        }
                                    }
                                Rectangle().fill(green.opacity(0.20)).frame(height: 0.5)
                            }
                            if desk.openOrders.isEmpty {
                                Text("Your shift starts here.").font(PaperFonts.font(desk.paperFontName, size: 13)).foregroundStyle(muted).padding(.top, 5)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.background(PaperRules())
                    Spacer(minLength: 2)
                    Rectangle().fill(green.opacity(0.7)).frame(height: 0.8)
                    HStack {
                        Button { showCalendar.toggle() } label: {
                            Label("CALENDAR", systemImage: "calendar").font(.system(size: 9, weight: .semibold, design: .monospaced))
                        }.buttonStyle(.plain).foregroundStyle(green)
                        .popover(isPresented: $showCalendar) { calendarPopover }
                        Spacer()
                        Button { commitTitle(); desk.printTicket() } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "printer")
                                Text("PRINT")
                            }.font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .overlay(Rectangle().strokeBorder(green.opacity(0.55), lineWidth: 1))
                        }.buttonStyle(.plain).foregroundStyle(green)
                            .disabled(desk.openOrders.isEmpty || desk.ledger.active != nil)
                    }
                    if let error = desk.storageError {
                        Text(error).font(.system(size: 9)).foregroundStyle(.red).lineLimit(2)
                    }
                }
                .padding(.horizontal, 14).padding(.top, 9).padding(.bottom, 17)
                .background(
                    LinearGradient(colors: [Color(red: 0.97, green: 0.96, blue: 0.87), paper, Color(red: 0.97, green: 0.96, blue: 0.88)], startPoint: .topLeading, endPoint: .bottomTrailing)
                )
                .opacity(desk.draggingProjectID != nil && desk.draggingProjectID == desk.ledger.workingTicketID ? 0 : 1)
                .background(PaperRules().padding(14).background(paper))
            }.frame(width: 247, height: 401).offset(x: 17, y: 12)
            // Always available peel corner. It is part of the check's sheet,
            // not the binding; native pointer capture persists during a drag.
            ZStack(alignment: .bottomLeading) {
                PaperCorner().fill(LinearGradient(colors:[Color(red:0.78,green:0.75,blue:0.67),paper,Color(red:0.98,green:0.97,blue:0.90)],startPoint:.bottomLeading,endPoint:.topTrailing))
                    .frame(width:21,height:21).shadow(color:.black.opacity(0.18),radius:1.5,x:1,y:-1)
                PaperCorner().stroke(Color.black.opacity(0.12),lineWidth:0.45).frame(width:21,height:21)
                RailGrip(action: { point, phase in
                    switch phase {
                    case .began:
                        commitTitle()
                        peelID = desk.preparePeel()
                        if let id = peelID { desk.railDrag?(id, point, .began) }
                    case .moved:
                        if let id = peelID { desk.railDrag?(id, point, .moved) }
                    case .ended:
                        if let id = peelID { desk.railDrag?(id, point, .ended) }
                        peelID = nil
                    }
                }, edit: { commitTitle(); desk.requestParkCheck?() })
            }.frame(width: 28,height: 28).offset(x: 17,y: 385)
                .help("Grab this paper corner and peel the check onto the order rail")
                .opacity(desk.draggingProjectID != nil && desk.draggingProjectID == desk.ledger.workingTicketID ? 0 : 1)
            if desk.padTargeted {
                RoundedRectangle(cornerRadius: 4).stroke(.green.opacity(0.8), lineWidth: 2)
                    .frame(width: 248, height: 403).offset(x: 17,y: 12).allowsHitTesting(false)
            }
        }.frame(width: padWidth, height: padHeight, alignment: .topLeading)
            .onAppear { syncTitle() }
            .onChange(of: desk.ledger.workingTicketID) { _ in syncTitle() }
            .onChange(of: desk.workingProject?.title) { _ in if !titleFocused { syncTitle() } }
            .onChange(of: titleFocused) { focused in if !focused { commitTitle() } }
            .onChange(of: desk.requestNameFocus) { _ in syncTitle(); titleFocused = true }
    }
    private func syncTitle() { titleDraft = desk.workingProject?.title ?? "Guest check" }
    private func commitTitle() {
        let name = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty && name != (desk.workingProject?.title ?? "Guest check") {
            _ = desk.nameCurrentCheck(name)
        }
    }
    private var calendarPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Calendar sources").font(.headline)
            Text("Choose the calendar sources. Today's events populate the pad; selected planning calendars can send the next seven days to the rail.")
                .font(.caption).fixedSize(horizontal: false, vertical: true)
            Button(desk.calendarBusy ? "Connecting…" : "Connect / refresh calendars") { desk.connectCalendar() }.disabled(desk.calendarBusy)
            if !desk.calendars.isEmpty {
                HStack {
                    Button("All") { desk.setCalendars(Set(desk.calendars.map(\.id))) }
                    Button("None") { desk.setCalendars([]) }
                    Button("Hide holidays") {
                        let excluded = Set(desk.calendars.filter { !$0.defaultIncluded }.map(\.id))
                        desk.setCalendars(desk.includedCalendarIDs.subtracting(excluded))
                    }.help("Uncheck holiday and birthday sources without enabling any other calendar")
                    Spacer()
                }.buttonStyle(.borderless).font(.caption)
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(desk.calendars) { calendar in
                            Toggle(isOn: Binding(
                                get: { desk.includedCalendarIDs.contains(calendar.id) },
                                set: { desk.setCalendar(calendar.id, included: $0) }
                            )) {
                                Text(calendar.name).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                            }.toggleStyle(.checkbox)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
                }.frame(maxHeight: 195)
                Divider()
                Toggle("Send upcoming assignments to rail", isOn: Binding(get: { desk.autoRailEvents }, set: { desk.setAutoRail($0) }))
                    .toggleStyle(.checkbox).font(.caption)
                if desk.autoRailEvents {
                    Text("Rail sources · next 7 days").font(.caption2).foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(desk.calendars.filter { desk.includedCalendarIDs.contains($0.id) }) { calendar in
                                Toggle(calendar.name, isOn: Binding(get: { desk.railCalendarIDs.contains(calendar.id) },
                                     set: { desk.setRailCalendar(calendar.id, included: $0) }))
                                    .toggleStyle(.checkbox).font(.caption)
                            }
                        }
                    }.frame(maxHeight: 90)
                }
                Text("Turning off a source hides its unfiled orders; printed receipts remain intact.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text(desk.calendarMessage).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(18).frame(width: 320)
    }
    private func add() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if desk.workingProject != nil && desk.ledger.active != nil {
            desk.railMessage = "Return the printed receipt before adding a step."; return
        }
        commitTitle()
        desk.add(draft, note: note); draft = ""; note = ""
    }
}

func artwork(_ name: String) -> NSImage? {
    guard let url = Bundle.main.url(forResource: name, withExtension: "png") else { return nil }
    return NSImage(contentsOf: url)
}
struct PrinterMachine: View {
    let desk: Desk
    var body: some View {
        ZStack(alignment: .topLeading) {
            if let asset = artwork("printer") {
                Image(nsImage: asset).resizable().scaledToFit().frame(width: printerWidth, height: printerIdleHeight)
                    .accessibilityHidden(true)
            } else {
                RoundedRectangle(cornerRadius: 24).fill(Color(red: 0.90, green: 0.87, blue: 0.81)).frame(width: 220, height: 150).offset(x: 39, y: 22)
                Capsule().fill(.black).frame(width: 166, height: 6).offset(x: 66, y: 123)
                Circle().fill(green).frame(width: 18, height: 18).offset(x: 210, y: 138)
            }
            // Drag the printer's chassis. Feed controls stay interactive.
            ObjectGrip().frame(width: 186, height: 93).offset(x: 56, y: 22)
            Text("order up").font(.system(size: 10, weight: .medium, design: .rounded)).tracking(1)
                .foregroundStyle(muted.opacity(0.72)).offset(x: 68, y: 93).allowsHitTesting(false)
            Button { desk.printTicket() } label: {
                Circle().fill(Color.clear).contentShape(Circle()).frame(width: 27, height: 27)
                    .overlay(Circle().strokeBorder(desk.openOrders.isEmpty || desk.ledger.active != nil ? .clear : Color.white.opacity(0.60), lineWidth: 1))
            }.buttonStyle(.plain).disabled(desk.openOrders.isEmpty || desk.ledger.active != nil)
                .offset(x: 206, y: 132)
                .accessibilityLabel("Feed paper and print orders").help("Print orders")
        }.frame(width: printerWidth, height: printerIdleHeight, alignment: .topLeading)
    }
}
// MARK: - One physical sheet, attached or loose
let receiptWidth: CGFloat = 154
let receiptMargin: CGFloat = 10
let printerMouthY: CGFloat = 125.5
func receiptListHeight(_ count: Int) -> CGFloat { min(160, max(30, CGFloat(count) * 34)) }
func receiptHeight(_ count: Int) -> CGFloat { 145 + receiptListHeight(count) }
func receiptWindowSize(_ ticket: Ticket) -> NSSize {
    NSSize(width: receiptWidth + 2 * receiptMargin, height: receiptHeight(ticket.orderIDs.count) + 2 * receiptMargin)
}

final class ReceiptDragView: NSView {
    var started: (() -> Void)?
    var attached: (() -> Bool)?
    var tension: ((CGFloat) -> Void)?
    var clicked: (() -> Void)?
    var moved: ((NSPoint, Bool) -> Void)?
    private var startPointer = NSPoint.zero
    private var startOrigin = NSPoint.zero
    private var didDrag = false
    private var previousLevel: NSWindow.Level = .normal
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) {
        guard let window = window else { return }
        startPointer = NSEvent.mouseLocation
        startOrigin = window.frame.origin
        previousLevel = window.level
        didDrag = false
        tension?(0)
        window.makeKeyAndOrderFront(nil)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let window = window else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - startPointer.x
        let dy = now.y - startPointer.y
        let distance = hypot(dx, dy)
        let threshold: CGFloat = attached?() == true ? 8 : 3
        if !didDrag && distance < threshold {
            tension?(attached?() == true ? min(1, distance/threshold) : 0)
            return
        }
        if !didDrag {
            didDrag = true
            tension?(0)
            // Unparent the SAME native window before moving it. The printer
            // never resizes, and the drag does not replace this grip.
            started?()
            window.level = .floating
            window.orderFrontRegardless()
            NSCursor.closedHand.set()
        }
        window.setFrameOrigin(NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy))
        moved?(now, false)
    }
    override func mouseUp(with event: NSEvent) {
        tension?(0)
        if !didDrag { clicked?(); return }
        window?.level = previousLevel
        didDrag = false
        NSCursor.openHand.set()
        moved?(NSEvent.mouseLocation, true)
    }
}
struct ReceiptGrip: NSViewRepresentable {
    let started: () -> Void
    let attached: () -> Bool
    let tension: (CGFloat) -> Void
    var clicked: (() -> Void)? = nil
    let moved: (NSPoint, Bool) -> Void
    func makeNSView(context: Context) -> ReceiptDragView {
        let view = ReceiptDragView()
        updateNSView(view, context: context)
        return view
    }
    func updateNSView(_ nsView: ReceiptDragView, context: Context) {
        nsView.started = started
        nsView.attached = attached
        nsView.tension = tension
        nsView.clicked = clicked
        nsView.moved = moved
    }
}

struct ReceiptBody: View {
    @ObservedObject var desk: Desk
    let ticket: Ticket
    var interactive = true
    var archived = false
    var orders: [Order] { desk.orders(for: ticket) }
    var detached: Bool { desk.ledger.active?.detached ?? ticket.detached }
    private func grip(click: (() -> Void)? = nil) -> some View {
        ReceiptGrip(started: { desk.beginPaperDrag?() }, attached: { desk.ledger.active?.detached == false },
                    tension: { desk.paperTension = $0 }, clicked: click,
                    moved: { point, ended in desk.paperMoved?(point, ended) })
    }
    private var receiptRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(orders) { order in
                OrderLine(order: order, thermal: true, paperFontName: desk.paperFontName) { desk.toggle(order.id) }
            }
        }
    }
    var body: some View {
        VStack(spacing: 6) {
            VStack(spacing: 4) {
                Text(ticket.title ?? "Order up").font(PaperFonts.font(desk.paperFontName, size: 16)).lineLimit(1).minimumScaleFactor(0.75)
                Text(ticket.printed.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 8, design: .monospaced))
            }.frame(maxWidth: .infinity).frame(height: 31)
                .overlay { if interactive { grip() } }
                .help("Grab the paper here to pull it free and drag it")
            Perforation()
            Group {
                if interactive {
                    ScrollView { receiptRows }.scrollIndicators(.hidden)
                } else {
                    receiptRows.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
                }
            }.frame(height: receiptListHeight(ticket.orderIDs.count))
                .allowsHitTesting(interactive)
            Perforation()
            HStack {
                Text("DONE")
                Spacer()
                if ticket.projectID != nil {
                    let seconds = archived ? (ticket.focusSeconds ?? 0) : (desk.project(ticket.projectID)?.focusSeconds ?? ticket.focusSeconds ?? 0)
                    if seconds > 0 { Text(focusLabel(seconds)).font(.system(size: 8, design: .monospaced)) }
                }
                Text("\(orders.filter(\.done).count)/\(orders.count)")
            }.font(.system(size: 10, weight: .bold, design: .monospaced)).frame(height: 13)
                .overlay { if interactive { grip() } }
            HStack(spacing: 1) {
                ForEach(0..<33, id: \.self) { i in
                    Rectangle().fill(ink).frame(width: i.isMultiple(of: 3) ? 2 : 1, height: 12)
                }
            }.opacity(0.8).frame(maxWidth: .infinity).frame(height: 16)
                .overlay { if interactive { grip() } }
            Group {
                if archived {
                    Text("FILED")
                } else if desk.receiptHint != nil {
                    Text("FINISH ALL ITEMS").foregroundStyle(.red)
                } else {
                    Text(detached ? "DRAG TO SPIKE" : "↓ PULL TO TEAR ↓")
                }
            }.font(.system(size: 9, weight: .bold, design: .monospaced))
                .frame(maxWidth: .infinity).frame(height: 24)
                .overlay {
                    if interactive {
                        grip(click: {
                            if !detached { desk.tearPaper?() }
                            else if desk.canFile { desk.requestFiling?() }
                        })
                    }
                }
        }.foregroundStyle(ink)
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 11)
            .frame(width: receiptWidth, height: receiptHeight(ticket.orderIDs.count))
            .background(PaperFinish()
                .shadow(color: .black.opacity(interactive ? 0.28 : 0), radius: 4, x: 1, y: 3))
            .contextMenu {
                if interactive {
                    Button("Return orders to pad") { desk.returnTicket() }.disabled(desk.isFiling)
                    Button("Tear off receipt") { desk.tearPaper?() }.disabled(detached || desk.isFiling)
                    Button("File on spike") { desk.requestFiling?() }.disabled(!desk.canFile || desk.isFiling)
                }
            }
    }
}

struct PrinterView: View {
    @ObservedObject var desk: Desk
    var body: some View { PrinterMachine(desk: desk) }
}

struct LiveReceiptView: View {
    @ObservedObject var desk: Desk
    let ticket: Ticket
    @State private var fed: CGFloat = 0
    @State private var ready = false
    @State private var started = false
    private var attached: Bool { desk.ledger.active?.detached == false }
    private var height: CGFloat { receiptHeight(ticket.orderIDs.count) }
    var body: some View {
        ZStack(alignment: .top) {
            // A full-size sheet travels downward from behind the mouth.
            // The fixed mask at the actual slot reveals it progressively:
            // unlike scaling a rectangle, every printed letter stays full size.
            ReceiptBody(desk: desk, ticket: ticket)
                .offset(y: -height*(1-fed))
                .mask(alignment: .top) {
                    Rectangle().frame(width: receiptWidth+2*receiptMargin,
                                      height: max(0, height*fed+8))
                }
            // Contact shadow from the exit and cutter, removed the moment
            // the sheet tears free. The dark lip makes the sheet originate
            // from inside the existing physical printer rather than on top.
            LinearGradient(colors: [.black.opacity(0.13), .black.opacity(0.035), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(width: receiptWidth-3, height: 7)
                .mask(alignment: .top) { Rectangle().frame(height: max(0, height*fed)) }
                .opacity(attached ? min(1, fed*9) : 0)
                .animation(.easeOut(duration: 0.15), value: attached)
                .allowsHitTesting(false)
        }
        .frame(width: receiptWidth, height: height, alignment: .top)
        .rotation3DEffect(.degrees(attached ? 5+12*Double(1-fed)+Double(desk.paperTension)*5 : 0),
                          axis: (x: 1, y: 0, z: 0), anchor: .top, perspective: 0.22)
        .animation(.easeOut(duration: 0.09), value: desk.paperTension)
        .animation(.easeOut(duration: 0.14), value: attached)
        .padding(receiptMargin)
        .frame(width: receiptWindowSize(ticket).width, height: receiptWindowSize(ticket).height, alignment: .top)
        .allowsHitTesting(ready && !desk.isFiling)
        .onAppear {
            guard !started else { return }
            started = true
            if ticket.detached { fed = 1; ready = true; return }
            // A short roller start, two feed intervals and a gentle stop.
            withAnimation(.easeIn(duration: 0.18)) { fed = 0.21 }
            DispatchQueue.main.asyncAfter(deadline: .now()+0.205) {
                withAnimation(.linear(duration: 0.30)) { fed = 0.72 }
            }
            DispatchQueue.main.asyncAfter(deadline: .now()+0.53) {
                withAnimation(.easeOut(duration: 0.22)) { fed = 1 }
            }
            DispatchQueue.main.asyncAfter(deadline: .now()+0.76) { ready = true }
        }
    }
}

// MARK: - Flexible paper surface
let spikeTipY: CGFloat = 3
let stackScale: CGFloat = 0.96
let stackPitch: Double = 79
func settledY(_ rank: Int) -> CGFloat { 237 - CGFloat(min(max(rank, 0), 10)) * 4.5 }
func settledRotation(_ rank: Int) -> Double { Double((rank * 7) % 19 - 9) }

// These six parameters interpolate together. The middle of the sheet is the
// fixed point, allowing the edges to bow while the needle holds its center.
struct PaperPose: VectorArithmetic {
    var pitch: Double = 0
    var rotation: Double = 0
    var sizeScale: Double = 1
    var flex: Double = 0
    var crease: Double = 0
    var flutter: Double = 0
    static var zero: PaperPose { PaperPose(sizeScale: 0) }
    static func + (l: PaperPose, r: PaperPose) -> PaperPose {
        PaperPose(pitch: l.pitch+r.pitch, rotation: l.rotation+r.rotation, sizeScale: l.sizeScale+r.sizeScale,
                  flex: l.flex+r.flex, crease: l.crease+r.crease, flutter: l.flutter+r.flutter)
    }
    static func - (l: PaperPose, r: PaperPose) -> PaperPose {
        PaperPose(pitch: l.pitch-r.pitch, rotation: l.rotation-r.rotation, sizeScale: l.sizeScale-r.sizeScale,
                  flex: l.flex-r.flex, crease: l.crease-r.crease, flutter: l.flutter-r.flutter)
    }
    mutating func scale(by rhs: Double) {
        pitch *= rhs; rotation *= rhs; sizeScale *= rhs
        flex *= rhs; crease *= rhs; flutter *= rhs
    }
    var magnitudeSquared: Double {
        pitch*pitch + rotation*rotation + sizeScale*sizeScale + flex*flex + crease*crease + flutter*flutter
    }
}
func settledPose(_ rank: Int) -> PaperPose {
    PaperPose(pitch: stackPitch, rotation: settledRotation(rank), sizeScale: Double(stackScale),
              flex: 0.16, crease: 0.34 + Double(rank % 3) * 0.05, flutter: 0)
}

// A small triangle mesh maps the SAME printed receipt to a locally curved
// sheet. Canvas uses a SwiftUI symbol; no screenshot, frame-by-frame image
// generation, external assets, or Metal compiler is needed.
struct PaperSurface: View, Animatable {
    let desk: Desk
    let ticket: Ticket
    var pose: PaperPose
    var archived = false
    var animatableData: PaperPose {
        get { pose }
        set { pose = newValue }
    }
    private var sheetSize: CGSize { CGSize(width: receiptWidth, height: receiptHeight(ticket.orderIDs.count)) }
    private var canvasSize: CGSize { CGSize(width: sheetSize.width + 72, height: sheetSize.height + 72) }

    private func relief(_ point: CGPoint) -> CGFloat {
        let x = Double((point.x - sheetSize.width/2) / (sheetSize.width/2))
        let y = Double((point.y - sheetSize.height/2) / (sheetSize.height/2))
        // Soft tenting around the fixed center, a pair of gentle diagonal
        // folds, and small asymmetric ripples that relax after landing.
        let bow = pose.flex * (11 * abs(x) + 14 * abs(y))
        let wrinkle = pose.crease * (3.4 * sin(4.3*x + 2.4*y) + 2.0 * sin(4.4*y - 3.0*x))
        let ripple = pose.flutter * (4.4 * x * abs(y) + 3.1 * y * abs(x))
        return CGFloat(bow + wrinkle + ripple)
    }
    private func project(_ point: CGPoint, center: CGPoint) -> CGPoint {
        let x = point.x - sheetSize.width/2
        let y = point.y - sheetSize.height/2
        let z = relief(point)
        let p = CGFloat(pose.pitch * .pi / 180)
        let r = CGFloat(pose.rotation * .pi / 180)
        let depth = y*sin(p) - z*cos(p)
        let perspective = max(0.85, min(1.15, 1 + depth/1350))
        let px = x * perspective * CGFloat(pose.sizeScale)
        let py = (y*cos(p) + z*sin(p)) * perspective * CGFloat(pose.sizeScale)
        return CGPoint(x: center.x + px*cos(r) - py*sin(r),
                       y: center.y + px*sin(r) + py*cos(r))
    }
    private func transform(from s: [CGPoint], to d: [CGPoint]) -> CGAffineTransform? {
        let ux = s[1].x-s[0].x, uy = s[1].y-s[0].y
        let vx = s[2].x-s[0].x, vy = s[2].y-s[0].y
        let dx1 = d[1].x-d[0].x, dy1 = d[1].y-d[0].y
        let dx2 = d[2].x-d[0].x, dy2 = d[2].y-d[0].y
        let det = ux*vy-uy*vx
        guard abs(det) > 0.001 else { return nil }
        let a = (dx1*vy-dx2*uy)/det, b = (dy1*vy-dy2*uy)/det
        let c = (dx2*ux-dx1*vx)/det, e = (dy2*ux-dy1*vx)/det
        return CGAffineTransform(a: a, b: b, c: c, d: e,
                                 tx: d[0].x-a*s[0].x-c*s[0].y,
                                 ty: d[0].y-b*s[0].x-e*s[0].y)
    }
    private func triangle(_ points: [CGPoint], overlap: CGFloat = 0) -> Path {
        let center = CGPoint(x: (points[0].x+points[1].x+points[2].x)/3,
                             y: (points[0].y+points[1].y+points[2].y)/3)
        var path = Path()
        for (i, point) in points.enumerated() {
            let dx = point.x-center.x, dy = point.y-center.y
            let distance = max(0.01, hypot(dx,dy))
            let p = CGPoint(x: point.x+overlap*dx/distance, y: point.y+overlap*dy/distance)
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
        return path
    }
    private func drawTriangle(_ source: [CGPoint], center: CGPoint, context: GraphicsContext,
                              symbol: GraphicsContext.ResolvedSymbol, sheetPath: Path) {
        let dest = source.map { project($0, center: center) }
        guard let matrix = transform(from: source, to: dest) else { return }
        var layer = context
        // A fractional overlap prevents hairline seams at mesh boundaries.
        layer.clip(to: triangle(dest, overlap: 0.28))
        layer.concatenate(matrix)
        layer.clip(to: sheetPath)
        layer.draw(symbol, at: .zero, anchor: .topLeading)
        // Soft directional light from a single fixed source. Sample the
        // surface normal near the triangle's center, rather than comparing
        // arbitrarily ordered vertices (which caused alternating patches).
        let mid = CGPoint(x: (source[0].x+source[1].x+source[2].x)/3,
                          y: (source[0].y+source[1].y+source[2].y)/3)
        let step: CGFloat = 5
        let gx = (relief(CGPoint(x: mid.x+step, y: mid.y)) -
                  relief(CGPoint(x: mid.x-step, y: mid.y))) / (2*step)
        let gy = (relief(CGPoint(x: mid.x, y: mid.y+step)) -
                  relief(CGPoint(x: mid.x, y: mid.y-step))) / (2*step)
        let light = max(-0.037, min(0.031, Double(-0.54*gx - 0.42*gy)*0.18))
        // Keep the crease facets; reduce their contrast and blend in one
        // consistent paper color. No high-contrast per-triangle overlays.
        if abs(light) > 0.001 {
            layer.fill(sheetPath, with: .color(light < 0 ? Color.black.opacity(-light) : Color.white.opacity(light)))
        }
    }
    var body: some View {
        Canvas { context, size in
            guard let symbol = context.resolveSymbol(id: 0) else { return }
            let center = CGPoint(x: size.width/2, y: size.height/2)
            if abs(pose.pitch) < 0.001 && abs(pose.rotation) < 0.001 &&
                abs(pose.flex) < 0.001 && abs(pose.crease) < 0.001 && abs(pose.flutter) < 0.001 &&
                abs(pose.sizeScale-1) < 0.001 {
                context.draw(symbol, at: center)
                return
            }
            let sheetPath = TicketEdge().path(in: CGRect(origin: .zero, size: sheetSize))
            // Even subdivisions guarantee a center vertex, exactly at the pin.
            let columns = 6, rows = 10
            for row in 0..<rows {
                for column in 0..<columns {
                    let x0 = sheetSize.width*CGFloat(column)/CGFloat(columns)
                    let x1 = sheetSize.width*CGFloat(column+1)/CGFloat(columns)
                    let y0 = sheetSize.height*CGFloat(row)/CGFloat(rows)
                    let y1 = sheetSize.height*CGFloat(row+1)/CGFloat(rows)
                    let tl = CGPoint(x:x0,y:y0), tr = CGPoint(x:x1,y:y0)
                    let bl = CGPoint(x:x0,y:y1), br = CGPoint(x:x1,y:y1)
                    // Alternate diagonals to avoid a uniform bias in the creases.
                    let triangles = (row+column).isMultiple(of: 2) ? [[tl,tr,br],[tl,br,bl]] : [[tl,tr,bl],[tr,br,bl]]
                    for points in triangles {
                        drawTriangle(points, center: center, context: context, symbol: symbol, sheetPath: sheetPath)
                    }
                }
            }
        } symbols: {
            ReceiptBody(desk: desk, ticket: ticket, interactive: false, archived: archived)
                .frame(width: sheetSize.width, height: sheetSize.height).tag(0)
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .shadow(color: .black.opacity(0.24), radius: 3.5, x: 1, y: 3)
        .allowsHitTesting(false)
    }
}

final class FilingFlight: ObservableObject {
    @Published var center: CGPoint
    @Published var pose = PaperPose()
    @Published var pierced = false
    init(center: CGPoint) { self.center = center }
}

// Tiny torn paper lips around the hole; the metal in front is drawn from
// the actual spike artwork, not a disconnected floating capsule.
struct PaperPuncture: View {
    var body: some View {
        ZStack {
            Ellipse().fill(Color.black.opacity(0.65)).frame(width: 6.5, height: 3.8)
            Path { p in
                p.move(to: CGPoint(x: 1, y: 4))
                p.addLine(to: CGPoint(x: 4, y: 2))
                p.addLine(to: CGPoint(x: 5.2, y: 4.8))
                p.addLine(to: CGPoint(x: 3, y: 5.6))
                p.closeSubpath()
            }.fill(Color(red: 0.93, green: 0.91, blue: 0.83))
            Path { p in
                p.move(to: CGPoint(x: 6, y: 5))
                p.addLine(to: CGPoint(x: 9, y: 6.5))
                p.move(to: CGPoint(x: 3, y: 4))
                p.addLine(to: CGPoint(x: 0.5, y: 2.5))
            }.stroke(Color.black.opacity(0.38), lineWidth: 0.45)
        }.frame(width: 10, height: 8).allowsHitTesting(false)
    }
}
struct NeedleForeground: View {
    let throughY: CGFloat
    var body: some View {
        ZStack(alignment: .topLeading) {
            if let asset = artwork("spike") {
                Image(nsImage: asset).resizable().scaledToFit()
                    .frame(width: spikeWidth, height: spikeHeight)
            } else {
                Capsule().fill(LinearGradient(colors: [.gray, .white, .gray], startPoint: .leading, endPoint: .trailing))
                    .frame(width: 5, height: 237-spikeTipY).offset(x: spikeWidth/2-2.5, y: spikeTipY)
            }
        }.frame(width: spikeWidth, height: spikeHeight, alignment: .topLeading)
            .mask(alignment: .topLeading) {
                Rectangle().frame(width: 9, height: max(0, min(237, throughY)-spikeTipY))
                    .offset(x: spikeWidth/2-4.5, y: spikeTipY)
            }.allowsHitTesting(false)
    }
}
struct FilingFlightView: View {
    @ObservedObject var flight: FilingFlight
    @ObservedObject var desk: Desk
    let ticket: Ticket
    let size: CGSize
    let spikeOrigin: CGPoint
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            PaperSurface(desk: desk, ticket: ticket, pose: flight.pose)
                .position(flight.center)
            if flight.pierced {
                PaperPuncture().position(flight.center).transition(.identity)
                NeedleForeground(throughY: flight.center.y-spikeOrigin.y)
                    .position(x: spikeOrigin.x+spikeWidth/2, y: spikeOrigin.y+spikeHeight/2)
                    .transition(.identity)
            }
        }.frame(width: size.width, height: size.height).allowsHitTesting(false)
    }
}

struct SpikeArtwork: View {
    @ObservedObject var desk: Desk
    var body: some View {
        ZStack(alignment: .topLeading) {
            if let asset = artwork("spike") {
                Image(nsImage: asset).resizable().scaledToFit()
                    .frame(width: spikeWidth, height: spikeHeight)
                    .accessibilityHidden(true)
            } else {
                ZStack(alignment: .bottom) {
                    Ellipse().fill(.black.opacity(0.16)).frame(width: 155, height: 22).blur(radius: 6).offset(y: 5)
                    Ellipse().fill(LinearGradient(colors: [.white, .gray, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)).frame(width: 155, height: 36)
                    Capsule().fill(LinearGradient(colors: [.gray, .white, .gray], startPoint: .leading, endPoint: .trailing)).frame(width: 5, height: 205).padding(.bottom, 23)
                }.frame(width: spikeWidth, height: spikeHeight)
            }
            let stack = Array(desk.ledger.archive.prefix(11).reversed())
            ForEach(stack.indices, id: \.self) { rank in
                let ticket = stack[rank]
                PaperSurface(desk: desk, ticket: ticket, pose: settledPose(rank), archived: true)
                    .position(x: spikeWidth / 2, y: settledY(rank))
                    .allowsHitTesting(false)
            }
            if !stack.isEmpty {
                PaperPuncture().position(x: spikeWidth / 2, y: settledY(stack.count - 1))
                NeedleForeground(throughY: settledY(stack.count - 1))
                    .position(x: spikeWidth/2, y: spikeHeight/2)
            }
            if desk.spikeTargeted && !desk.isFiling {
                // Only appears while a valid paper is being held over the spike.
                Circle().strokeBorder(Color(red: 0.23, green: 0.68, blue: 0.43), lineWidth: 2)
                    .frame(width: 22, height: 22)
                    .shadow(color: .green.opacity(0.35), radius: 3)
                    .position(x: spikeWidth / 2, y: spikeTipY + 8)
                    .allowsHitTesting(false)
            }
        }.frame(width: spikeWidth, height: spikeHeight, alignment: .topLeading)
    }
}

struct SpikeView: View {
    @ObservedObject var desk: Desk
    @State private var showArchive = false
    @State private var selected: Ticket?
    var today: [Ticket] { desk.ledger.archive.filter { $0.filed.map { Calendar.current.isDateInToday($0) } ?? false } }
    var body: some View {
        ZStack(alignment: .topLeading) {
            SpikeArtwork(desk: desk)
            ObjectGrip().frame(width: 25, height: 148).offset(x: 91, y: 12).allowsHitTesting(!desk.isFiling)
            Button {
                if desk.canFile { desk.requestFiling?() }
                else { selected = nil; showArchive.toggle() }
            } label: {
                Rectangle().fill(Color.clear).contentShape(Rectangle()).frame(width: 143, height: 104)
            }.buttonStyle(.plain).offset(x: 32, y: 176)
                .accessibilityLabel(desk.canFile ? "Spike completed receipt" : "Open receipt archive")
                .help(desk.canFile ? "File completed receipt" : "View \(desk.ledger.archive.count) filed receipts")
                .popover(isPresented: $showArchive) { archivePopover }
                .contextMenu {
                    Button("Open receipt archive") { selected = nil; showArchive = true }
                    Button("Undo last filing") { desk.undoLastFile() }.disabled(desk.ledger.archive.isEmpty || desk.ledger.active != nil || desk.isFiling)
                }
                .disabled(desk.isFiling)
        }.frame(width: spikeWidth, height: spikeHeight, alignment: .topLeading)
    }
    private var archivePopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let ticket = selected {
                Button { selected = nil } label: { Label("All receipts", systemImage: "chevron.left") }.buttonStyle(.plain)
                Text(ticket.title ?? "Receipt").font(.headline)
                Text((ticket.filed ?? ticket.printed).formatted()).font(.caption)
                if let seconds = ticket.focusSeconds, seconds > 0 {
                    Text("Focus: \(focusLabel(seconds)) · \(ticket.focusSessions ?? 0) sessions").font(.caption)
                }
                if let tags = ticket.tags, !tags.isEmpty { Text(tags.joined(separator: " · ")).font(.caption2) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(desk.orders(for: ticket)) { order in
                            Label(order.title, systemImage: "checkmark.circle.fill").foregroundStyle(green)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text("Receipt archive").font(.title3.weight(.semibold))
                Text("\(today.count) tickets · \(today.reduce(0) { $0 + $1.orderIDs.count }) orders completed today").font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        if desk.ledger.archive.isEmpty { Text("No filed receipts yet.").font(.caption).foregroundStyle(.secondary) }
                        ForEach(desk.ledger.archive) { ticket in
                            Button { selected = ticket } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(ticket.title ?? (ticket.filed ?? ticket.printed).formatted(date: .abbreviated, time: .shortened)).font(.caption)
                                        if let seconds = ticket.focusSeconds, seconds > 0 {
                                            Text(focusLabel(seconds) + " focus").font(.caption2)
                                        }
                                        Text("\(ticket.orderIDs.count) completed orders").font(.caption2).foregroundStyle(.secondary)
                                    }
                                    Spacer(); Image(systemName: "chevron.right").font(.caption2)
                                }.padding(7).background(paper)
                            }.buttonStyle(.plain)
                        }
                    }
                }
                Button("Undo last filing") { desk.undoLastFile() }.disabled(desk.ledger.archive.isEmpty || desk.ledger.active != nil)
            }
        }.padding(15).frame(width: 260, height: 300)
    }
}

// MARK: - Kitchen rail and focus timer
let railWidth: CGFloat = 510
let railHeight: CGFloat = 250
let timerWidth: CGFloat = 214
let timerHeight: CGFloat = 211

private enum KitchenArt {
    static let source: CGImage? = {
        guard let art = artwork("kitchen") else { return nil }
        var rect = NSRect(origin: .zero, size: art.size)
        return art.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }()
    // All three original assets share one transparent sheet. Crop at render
    // time without changing the source image.
    static func crop(_ box: CGRect) -> NSImage? {
        guard let image = source else { return nil }
        let sx = CGFloat(image.width)/1254, sy = CGFloat(image.height)/1254
        let rect = CGRect(x: box.minX*sx, y: box.minY*sy, width: box.width*sx, height: box.height*sy).integral
        guard let region = image.cropping(to: rect) else { return nil }
        return NSImage(cgImage: region, size: NSSize(width: CGFloat(region.width), height: CGFloat(region.height)))
    }
    static let rail = crop(CGRect(x: 12, y: 250, width: 603, height: 150))
    static let tomato = artwork("tomato-rotary")
}
func focusLabel(_ seconds: Int) -> String {
    if seconds < 60 { return "\(seconds)s" }
    let m = seconds/60
    return m >= 60 ? "\(m/60)h \(m%60)m" : "\(m)m"
}

final class RailGestureView: NSView {
    var action: ((NSPoint, RailDragPhase) -> Void)?
    var edit: (() -> Void)?
    private var start = NSPoint.zero
    private var dragging = false
    private var clicks = 0
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) {
        start = NSEvent.mouseLocation; dragging = false; clicks = event.clickCount
        window?.makeKeyAndOrderFront(nil)
    }
    override func mouseDragged(with event: NSEvent) {
        let point = NSEvent.mouseLocation
        if !dragging {
            guard hypot(point.x-start.x, point.y-start.y) > 4 else { return }
            dragging = true
            NSCursor.closedHand.set()
            action?(point, .began)
        }
        action?(point, .moved)
    }
    override func mouseUp(with event: NSEvent) {
        if dragging { action?(NSEvent.mouseLocation, .ended); NSCursor.openHand.set() }
        else if clicks >= 2 { edit?() }
        dragging = false
    }
}
struct RailGrip: NSViewRepresentable {
    let action: (NSPoint, RailDragPhase) -> Void
    let edit: () -> Void
    func makeNSView(context: Context) -> RailGestureView { let v = RailGestureView(); updateNSView(v, context: context); return v }
    func updateNSView(_ nsView: RailGestureView, context: Context) { nsView.action = action; nsView.edit = edit }
}

struct NamedTicketEditor: View {
    @ObservedObject var desk: Desk
    let original: NamedTicket?
    let dismiss: () -> Void
    @State private var title: String
    @State private var tags: String
    @State private var hasDue: Bool
    @State private var due: Date
    @State private var notes: String
    @State private var tasks: [ChecklistDraft]
    init(desk: Desk, original: NamedTicket?, dismiss: @escaping () -> Void) {
        self.desk = desk; self.original = original; self.dismiss = dismiss
        _title = State(initialValue: original?.title ?? "")
        _tags = State(initialValue: original?.tags.joined(separator: ", ") ?? "")
        _hasDue = State(initialValue: original?.due != nil)
        _due = State(initialValue: original?.due ?? Date())
        _notes = State(initialValue: original?.notes ?? "")
        _tasks = State(initialValue: original.map { desk.checklist($0.id).map { ChecklistDraft(id: $0.id, title: $0.title, done: $0.done) } } ?? [ChecklistDraft()])
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(original == nil ? "New kitchen ticket" : "Edit ticket").font(.headline)
            TextField("Ticket name", text: $title)
            TextField("Tags (comma separated)", text: $tags)
            Toggle("Due date", isOn: $hasDue).toggleStyle(.checkbox)
            if hasDue { DatePicker("Due", selection: $due, displayedComponents: [.date]).datePickerStyle(.compact) }
            TextField("Notes (optional)", text: $notes, axis: .vertical).lineLimit(1...3)
            Divider()
            HStack {
                Text("Checklist").font(.subheadline.weight(.semibold))
                Spacer()
                Button { tasks.append(ChecklistDraft()) } label: { Image(systemName: "plus.circle") }.buttonStyle(.plain)
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach($tasks) { $task in
                        HStack {
                            Toggle("", isOn: $task.done).labelsHidden().toggleStyle(.checkbox)
                            TextField("Add a step", text: $task.title)
                            Button { let id = task.id; tasks.removeAll { $0.id == id } } label: { Image(systemName: "xmark.circle").foregroundStyle(.secondary) }.buttonStyle(.plain)
                        }
                    }
                }
            }.frame(height: 108)
            HStack {
                Button("Cancel", action: dismiss)
                Spacer()
                Button("Save ticket") {
                    desk.saveProject(id: original?.id, title: title, tags: tags, due: hasDue ? due : nil, notes: notes, tasks: tasks)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(17).frame(width: 330)
    }
}

// The hanging ticket is a miniature of the same ruled guest-check page,
// not a separate form or a thermal receipt.
struct GuestCheckFace: View {
    @ObservedObject var desk: Desk
    let ticket: NamedTicket
    var body: some View {
        let tasks = desk.checklist(ticket.id)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ticket.title.isEmpty ? "Untitled ticket" : ticket.title)
                        .font(PaperFonts.font(desk.paperFontName, size: 23)).lineLimit(2).minimumScaleFactor(0.75)
                    if !ticket.tags.isEmpty {
                        Text(ticket.tags.joined(separator: " · ")).font(.system(size: 11, design: .monospaced)).lineLimit(1)
                    }
                    if let due = ticket.due {
                        Text("Due "+due.formatted(date: .abbreviated, time: .omitted))
                            .font(.system(size: 10, design: .monospaced))
                    }
                }
                Spacer(minLength: 2)
            }.foregroundStyle(green)
            Rectangle().fill(green.opacity(0.65)).frame(height: 0.8)
            HStack {
                Text("ORDER")
                Spacer()
                Text("\(tasks.filter { !$0.done }.count) OPEN")
            }.font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(green)
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(tasks.prefix(8))) { task in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: task.done ? "checkmark.square" : "square").font(.system(size: 13))
                        Text(task.title).font(PaperFonts.font(desk.paperFontName, size: 16))
                            .strikethrough(task.done).lineLimit(2)
                        Spacer(minLength: 0)
                    }.foregroundStyle(task.done ? muted : ink)
                    Rectangle().fill(green.opacity(0.20)).frame(height: 0.5)
                }
                if tasks.count > 8 { Text("+\(tasks.count-8) more").font(.system(size: 10, design: .monospaced)).foregroundStyle(muted) }
                Spacer(minLength: 0)
            }.background(PaperRules()).clipped()
            Rectangle().fill(green.opacity(0.65)).frame(height: 0.8)
            HStack {
                Text("\(tasks.filter(\.done).count)/\(tasks.count) DONE")
                Spacer()
                if ticket.focusSeconds > 0 { Text(focusLabel(ticket.focusSeconds)) }
            }.font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(green)
        }.padding(14).frame(width:247,height:375,alignment:.topLeading)
            .background(LinearGradient(colors: [Color(red: 0.97,green: 0.96,blue: 0.87),paper,Color(red: 0.97,green: 0.96,blue: 0.88)],startPoint:.topLeading,endPoint:.bottomTrailing))
            .clipShape(RoundedRectangle(cornerRadius: 1))
    }
}
struct RailSlot {
    let width: CGFloat
    let height: CGFloat
    let x: CGFloat
    let y: CGFloat
    let tilt: Double
    init(ticket: NamedTicket, index: Int, taskCount: Int) {
        let seed = ticket.id.uuidString.utf8.reduce(0) { ($0*31+Int($1)) % 997 }
        width = CGFloat(111+seed%17)
        height = CGFloat(min(182,139+taskCount*7+seed%15))
        x = 20+CGFloat(index)*91+CGFloat(seed%9-4)
        y = 53+CGFloat(seed%5)
        tilt = Double(seed%83-41)/10
    }
}
struct RailTicketPaper: View {
    @ObservedObject var desk: Desk
    let ticket: NamedTicket
    var width: CGFloat = 118
    var height: CGFloat = 168
    var body: some View {
        GuestCheckFace(desk:desk,ticket:ticket)
            .scaleEffect(x:width/247,y:height/375)
            .frame(width:width,height:height)
            .shadow(color:.black.opacity(0.28),radius:3,x:2,y:4)
    }
}
final class CheckTransferPose: ObservableObject {
    @Published var scaleX: CGFloat
    @Published var scaleY: CGFloat
    @Published var tilt: Double
    @Published var lift: Double = 0
    @Published var peel: Double = 0
    init(scaleX:CGFloat = 1,scaleY:CGFloat = 1,tilt:Double = 0){
        self.scaleX=scaleX;self.scaleY=scaleY;self.tilt=tilt
    }
}
// A progressive diagonal peel. Each triangle carries the actual sheet
// content, so text and rules bend along with the paper. The fold front
// travels from the bottom-left toward the glued top edge, then relaxes.
struct CheckPeelSurface: View, Animatable {
    let desk: Desk
    let ticket: NamedTicket
    let snapshot: NSImage?
    var peel: Double
    var lift: Double
    var animatableData: AnimatablePair<Double,Double> {
        get { AnimatablePair(peel,lift) }
        set { peel=newValue.first;lift=newValue.second }
    }
    private let w:CGFloat=247
    private let h:CGFloat=375
    private func deformation(_ p:CGPoint) -> (CGPoint,CGFloat) {
        let progress=CGFloat(max(0,min(1,peel)))
        let normal=CGPoint(x:0.60,y:-0.80)
        let front=progress*438
        let distance=max(0,front-(normal.x*p.x+normal.y*(p.y-h)))
        let radius:CGFloat=38+progress*24
        let limit:CGFloat=1.08-progress*0.26
        let angle=min(limit,distance/radius)
        let tail=max(0,distance-radius*limit)
        let along=radius*sin(angle)+tail*cos(angle)
        let roll=distance-along
        let depth=radius*(1-cos(angle))+tail*sin(angle)
        let x=p.x+normal.x*roll
        let y=p.y+normal.y*roll
        // Free flight is a modest cross-sheet bow and a flutter at the
        // unbound edge, not the same stiff rectangle tilted in 3D.
        let u=p.x/w, v=p.y/h
        let free=CGFloat(max(0,min(1,lift)))*(1-progress)
        let curve:CGFloat=9*sin(CGFloat.pi*u)*v
        let ripple:CGFloat=3*sin(2*CGFloat.pi*u)*v*v
        let bow=free*(curve+ripple)
        let scale=1+min(0.07,depth/2300)
        return (CGPoint(x:150+(x-w/2)*scale+free*2*sin(CGFloat.pi*v),
                        y:210+(y-h/2)*scale-depth*0.09-bow),depth+bow)
    }
    private func matrix(_ a:[CGPoint],_ b:[CGPoint])->CGAffineTransform? {
        let ux=a[1].x-a[0].x,uy=a[1].y-a[0].y
        let vx=a[2].x-a[0].x,vy=a[2].y-a[0].y
        let X=b[1].x-b[0].x,Y=b[1].y-b[0].y
        let U=b[2].x-b[0].x,V=b[2].y-b[0].y
        let det=ux*vy-uy*vx
        guard abs(det)>0.001 else{return nil}
        let m=(X*vy-U*uy)/det,n=(Y*vy-V*uy)/det
        let q=(U*ux-X*vx)/det,r=(V*ux-Y*vx)/det
        return CGAffineTransform(a:m,b:n,c:q,d:r,tx:b[0].x-m*a[0].x-q*a[0].y,ty:b[0].y-n*a[0].x-r*a[0].y)
    }
    private func triangle(_ pts:[CGPoint])->Path {
        let c=CGPoint(x:(pts[0].x+pts[1].x+pts[2].x)/3,y:(pts[0].y+pts[1].y+pts[2].y)/3)
        var p=Path()
        for (i,x) in pts.enumerated() {
            let length=max(0.01,hypot(x.x-c.x,x.y-c.y))
            let q=CGPoint(x:x.x+(x.x-c.x)*0.24/length,y:x.y+(x.y-c.y)*0.24/length)
            if i==0 {p.move(to:q)} else {p.addLine(to:q)}
        }
        p.closeSubpath();return p
    }
    private func draw(_ source:[CGPoint],context:GraphicsContext,symbol:GraphicsContext.ResolvedSymbol) {
        let dest=source.map{deformation($0).0}
        guard let m=matrix(source,dest) else{return}
        var layer=context
        layer.clip(to:triangle(dest))
        layer.concatenate(m)
        let rect=Path(CGRect(x:0,y:0,width:w,height:h))
        layer.clip(to:rect)
        layer.draw(symbol,at:.zero,anchor:.topLeading)
        let c=CGPoint(x:(source[0].x+source[1].x+source[2].x)/3,y:(source[0].y+source[1].y+source[2].y)/3)
        let dx=(deformation(CGPoint(x:c.x+3,y:c.y)).1-deformation(CGPoint(x:c.x-3,y:c.y)).1)/6
        let dy=(deformation(CGPoint(x:c.x,y:c.y+3)).1-deformation(CGPoint(x:c.x,y:c.y-3)).1)/6
        let shade=max(-0.075,min(0.045,Double(-0.12*dx-0.07*dy)))
        if abs(shade)>0.001 {
            layer.fill(rect,with:.color(shade<0 ? Color.black.opacity(-shade):Color.white.opacity(shade)))
        }
    }
    var body: some View {
        Canvas { context,size in
            guard let symbol=context.resolveSymbol(id:0) else{return}
            if abs(peel)<0.001 && abs(lift)<0.001 {
                context.draw(symbol,at:CGPoint(x:150,y:210));return
            }
            let columns=9,rows=13
            for j in 0..<rows {
                for i in 0..<columns {
                    let x0=w*CGFloat(i)/CGFloat(columns),x1=w*CGFloat(i+1)/CGFloat(columns)
                    let y0=h*CGFloat(j)/CGFloat(rows),y1=h*CGFloat(j+1)/CGFloat(rows)
                    let a=CGPoint(x:x0,y:y0),b=CGPoint(x:x1,y:y0),c=CGPoint(x:x0,y:y1),d=CGPoint(x:x1,y:y1)
                    draw([a,b,d],context:context,symbol:symbol);draw([a,d,c],context:context,symbol:symbol)
                }
            }
        } symbols: {
            Group {
                if let snapshot=snapshot {
                    Image(nsImage:snapshot).resizable().frame(width:w,height:h)
                } else {GuestCheckFace(desk:desk,ticket:ticket)}
            }.frame(width:w,height:h).tag(0)
        }.frame(width:300,height:420)
    }
}
struct CheckTransferView: View {
    @ObservedObject var desk: Desk
    @ObservedObject var pose: CheckTransferPose
    let ticket: NamedTicket
    let snapshot: NSImage?
    var body: some View {
        CheckPeelSurface(desk:desk,ticket:ticket,snapshot:snapshot,peel:pose.peel,lift:pose.lift)
            .rotationEffect(.degrees(pose.tilt+2*pose.lift))
            .scaleEffect(x:pose.scaleX,y:pose.scaleY)
            .shadow(color:.black.opacity(0.08+pose.peel*0.12+pose.lift*0.15),
                    radius:2+CGFloat(pose.peel)*5+CGFloat(pose.lift)*5,x:2,y:2+CGFloat(pose.lift)*5)
            .frame(width:300,height:420)
            .allowsHitTesting(false)
    }
}
struct RailView: View {
    @ObservedObject var desk: Desk
    @State private var showTicketList = false
    var body: some View {
        let projects = desk.railProjects
        let start = min(desk.railPage*5, max(0, ((projects.count-1)/5)*5))
        let visible = Array(projects.dropFirst(start).prefix(5))
        ZStack(alignment: .topLeading) {
            // Deterministic variety: different lengths, angles and offsets,
            // anchored at the rail slot rather than a grid of equal cards.
            ForEach(visible) { ticket in
                railCard(ticket, index: visible.firstIndex(where: { $0.id == ticket.id }) ?? 0)
            }
            if let rail = KitchenArt.rail {
                Image(nsImage: rail).resizable().frame(width: 488, height: 65)
                    .offset(x: 11, y: 3).allowsHitTesting(false)
            } else {
                RoundedRectangle(cornerRadius: 5).fill(LinearGradient(colors: [.gray,.white,.gray], startPoint: .top, endPoint: .bottom))
                    .frame(width: 480, height: 48).offset(x: 15,y: 8)
            }
            ObjectGrip().frame(width: 318,height: 30).offset(x: 98,y: 10)
            Button { desk.requestNewCheck?() } label: {
                Image(systemName: "plus").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 29, height: 28).background(.black.opacity(0.33), in: RoundedRectangle(cornerRadius: 5))
            }.buttonStyle(.plain).offset(x: 48,y: 13).help("Write a fresh check on the server pad")
            Button { showTicketList.toggle() } label: {
                Image(systemName: "list.bullet").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 29,height: 28).background(.black.opacity(0.33), in: RoundedRectangle(cornerRadius: 5))
            }.buttonStyle(.plain).offset(x: 436,y: 13).help("All rail tickets")
                .popover(isPresented: $showTicketList) { ticketList }
            if projects.count > 5 {
                Button { desk.railPage = max(0, start/5-1) } label: { Image(systemName: "chevron.left.circle.fill").font(.system(size: 18)) }
                    .buttonStyle(.plain).foregroundStyle(.white).offset(x: 16,y: 32).disabled(start == 0)
                Button { desk.railPage = start/5+1 } label: { Image(systemName: "chevron.right.circle.fill").font(.system(size: 18)) }
                    .buttonStyle(.plain).foregroundStyle(.white).offset(x: 477,y: 32).disabled(start+5 >= projects.count)
            }
            if desk.railTargeted {
                RoundedRectangle(cornerRadius: 6).stroke(Color.green.opacity(0.8), lineWidth: 2)
                    .frame(width: 485, height: 63).offset(x: 12,y: 5).allowsHitTesting(false)
            }
            if let message = desk.railMessage {
                Text(message).font(.caption).padding(7).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
                    .offset(x: 18, y: 76)
            }
        }.frame(width: railWidth, height: railHeight, alignment: .topLeading)
    }
    private func railCard(_ ticket: NamedTicket, index: Int) -> some View {
        let slot = RailSlot(ticket: ticket,index:index,taskCount:desk.checklist(ticket.id).count)
        return RailTicketPaper(desk:desk,ticket:ticket,width:slot.width,height:slot.height)
            .overlay {
                RailGrip(action: { point, phase in desk.railDrag?(ticket.id, point, phase) },
                         edit: { openEditor(ticket) })
            }
            .rotationEffect(.degrees(slot.tilt), anchor: .top)
            .offset(x: slot.x, y: slot.y)
            .opacity(desk.draggingProjectID == ticket.id ? 0.18 : 1)
            .contextMenu {
                Button("Work on ticket") { desk.requestOpenCheck?(ticket.id) }
                Button("Edit ticket") { openEditor(ticket) }
                Button("Associate timer") { desk.timerAssociation?(ticket.id) }
                Button("Remove from rail", role: .destructive) { desk.dismissProject(ticket.id) }
            }.help("Double-click to open on the pad. Drag to the pad or timer.")
    }
    private func openEditor(_ ticket: NamedTicket?) {
        if let item = ticket { desk.requestOpenCheck?(item.id) }
        else { desk.requestNewCheck?() }
    }
    private var ticketList: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Tickets on the rail").font(.headline)
            if desk.railProjects.isEmpty { Text("No tickets yet.").font(.caption) }
            ScrollView {
                ForEach(desk.railProjects) { item in
                    HStack {
                        Text(item.title).lineLimit(1)
                        Spacer()
                        Button("Work") { showTicketList = false; desk.requestOpenCheck?(item.id) }
                        Button("Edit") { showTicketList = false; DispatchQueue.main.asyncAfter(deadline: .now()+0.15) { openEditor(item) } }
                        Menu {
                            Button("Associate timer") { desk.timerAssociation?(item.id) }
                            Button("Remove ticket", role: .destructive) { desk.dismissProject(item.id) }
                        } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton)
                    }.font(.caption)
                }
            }.frame(maxHeight: 210)
        }.padding(15).frame(width: 310)
    }
}

enum FocusPhase: String, Codable { case focus, rest }
struct KitchenSessionState: Codable {
    var focusMinutes = 25
    var restMinutes = 5
    var phase = FocusPhase.focus
    var remaining = 25*60
    var deadline: Date?
    var association: UUID?
    var sessionProject: UUID?
    var sessionLength: Int?
}
final class FocusClock: ObservableObject {
    @Published private(set) var state = KitchenSessionState()
    @Published private(set) var remaining = 25*60
    var onRecord: ((UUID?, Int, Bool) -> Void)?
    private var ticker: Timer?
    private let key = "KitchenFocusState"
    init() {
        if let data = UserDefaults.standard.data(forKey: key), let old = try? JSONDecoder().decode(KitchenSessionState.self, from: data) {
            state = old; remaining = old.remaining
        }
    }
    var running: Bool { state.deadline != nil }
    var selectedMinutes: Int { state.phase == .focus ? state.focusMinutes : state.restMinutes }
    func beginClock() {
        tick()
        let t = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common); ticker = t
    }
    deinit { ticker?.invalidate() }
    private func save() {
        if let data = try? JSONEncoder().encode(state) { UserDefaults.standard.set(data, forKey: key) }
    }
    func associate(_ id: UUID?) {
        guard state.sessionLength == nil else { return }
        state.association = id; save()
    }
    private func tick() {
        guard let end = state.deadline else { return }
        let value = max(0, Int(ceil(end.timeIntervalSinceNow)))
        if remaining != value { remaining = value }
        if value == 0 {
            let length = state.sessionLength ?? selectedMinutes*60
            let phase = state.phase
            let project = state.sessionProject
            state.deadline = nil; state.sessionLength = nil; state.sessionProject = nil
            state.phase = phase == .focus ? .rest : .focus
            state.remaining = selectedMinutes*60; remaining = state.remaining
            save()
            if phase == .focus { onRecord?(project, length, true) }
        }
    }
    func playPause(defaultProject: UUID?) {
        tick()
        if running {
            state.remaining = remaining; state.deadline = nil; save()
        } else {
            if state.sessionLength == nil {
                state.sessionLength = state.remaining
                state.sessionProject = state.phase == .focus ? (state.association ?? defaultProject) : nil
            }
            state.deadline = Date().addingTimeInterval(Double(max(1,state.remaining))); save()
        }
    }
    func reset(recordPartial: Bool = true) {
        tick()
        let elapsed = max(0, (state.sessionLength ?? remaining)-remaining)
        let linked = state.sessionProject
        let shouldRecord = recordPartial && state.phase == .focus && elapsed > 0
        state.deadline = nil; state.sessionLength = nil; state.sessionProject = nil
        state.remaining = selectedMinutes*60; remaining = state.remaining
        save()
        if shouldRecord { onRecord?(linked, elapsed, false) }
    }
    func setMinutes(_ minutes: Int) {
        guard !running else { return }
        if state.sessionLength != nil { reset() }
        let amount = max(1,min(60,minutes))
        if state.phase == .focus { state.focusMinutes = amount } else { state.restMinutes = amount }
        state.remaining = amount*60; remaining = state.remaining; save()
    }
    func selectPhase(_ phase: FocusPhase) {
        guard state.phase != phase else { return }
        reset(); state.phase = phase; state.remaining = selectedMinutes*60; remaining = state.remaining; save()
    }
    func settleProject(_ id: UUID) {
        if state.phase == .focus && state.sessionProject == id { reset() }
        if state.association == id { state.association = nil; save() }
    }
}
struct TrianglePointer: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path(); p.move(to: CGPoint(x:r.midX,y:r.maxY))
        p.addLine(to: CGPoint(x:r.minX,y:r.minY)); p.addLine(to: CGPoint(x:r.maxX,y:r.minY)); p.closeSubpath(); return p
    }
}
// MARK: - Mechanical tomato winding band
struct TomatoCapMask: Shape {
    let upper: Bool
    func path(in r: CGRect) -> Path {
        var p=Path()
        // The band curves downward toward the middle in this front view.
        let edge=r.height*0.485, middle=r.height*0.603
        if upper {
            p.move(to: .zero); p.addLine(to:CGPoint(x:r.maxX,y:0))
            p.addLine(to:CGPoint(x:r.maxX,y:edge))
            p.addQuadCurve(to:CGPoint(x:0,y:edge),control:CGPoint(x:r.midX,y:2*middle-edge))
        } else {
            p.move(to:CGPoint(x:0,y:edge))
            p.addQuadCurve(to:CGPoint(x:r.maxX,y:edge),control:CGPoint(x:r.midX,y:2*middle-edge))
            p.addLine(to:CGPoint(x:r.maxX,y:r.maxY));p.addLine(to:CGPoint(x:0,y:r.maxY))
        }
        p.closeSubpath();return p
    }
}
struct TomatoMechanicalFace: View {
    @ObservedObject var clock: FocusClock
    @State private var lastAngle: Double?
    @State private var lastX: CGFloat = 0
    @State private var horizontal = false
    @State private var accumulator: Double = 25
    let width:CGFloat=194
    let height:CGFloat=177
    var body: some View {
        let turn = Double(clock.remaining)/10
        ZStack(alignment:.topLeading) {
            if let asset = KitchenArt.tomato {
                Image(nsImage:asset).resizable().frame(width:width,height:height)
                    .mask(TomatoCapMask(upper:false))
                Image(nsImage:asset).resizable().frame(width:width,height:height)
                    .mask(TomatoCapMask(upper:true))
                    // Simulated vertical-axis rotation of the physical cap:
                    // the base and cream band stay fixed in place.
                    .rotation3DEffect(.degrees(-5*sin(turn * .pi/180)),axis:(x:0,y:1,z:0),perspective:0.10)
                    .animation(.linear(duration:0.18),value:turn)
            }
            // The real measuring scale wraps around the front of the narrow
            // ring. Digits are projected onto a cylindrical surface and
            // scroll in the direction you wind; no circular digital face.
            Canvas { context,size in
                for mark in 0..<60 {
                    let t=(Double(mark)*6-turn) * .pi/180
                    let depth=cos(t)
                    guard depth>0.18 else {continue}
                    let x=size.width/2+CGFloat(sin(t))*86
                    let y:CGFloat=16-16*CGFloat(1-depth)
                    let tickLength:CGFloat=mark.isMultiple(of:5) ? 5 : 2.5
                    var path=Path();path.move(to:CGPoint(x:x,y:y-7));path.addLine(to:CGPoint(x:x,y:y-7+tickLength))
                    let opacity=0.42+0.45*depth
                    context.stroke(path,with:.color(ink.opacity(opacity)),lineWidth:mark.isMultiple(of:5) ? 0.9 : 0.55)
                    if mark.isMultiple(of:5) {
                        var layer=context
                        layer.opacity=opacity
                        layer.draw(Text("\(mark)").font(.system(size:8,weight:.semibold,design:.monospaced)).foregroundColor(ink),
                                   at:CGPoint(x:x,y:y+2),anchor:.center)
                    }
                }
            }.frame(width:180,height:24).position(x:width/2,y:114)
            TrianglePointer().fill(Color(red:0.16,green:0.24,blue:0.17))
                .frame(width:7,height:8).position(x:width/2,y:104)
            // Drag the cap in a circle, or slide the measuring belt directly.
            // Both directions agree with the visible clockwise dial motion.
            Color.clear.contentShape(Rectangle()).frame(width:176,height:113).offset(x:9,y:12)
                .gesture(DragGesture(minimumDistance:1).onChanged { value in
                    guard !clock.running else {return}
                    let x=value.location.x, y=value.location.y
                    let angle=atan2(Double(y-48),Double(x-88))
                    if let prior=lastAngle {
                        if horizontal { accumulator -= Double(x-lastX)*0.23 }
                        else {
                            var diff=angle-prior
                            if diff > .pi {diff -= 2 * .pi}
                            if diff < -.pi {diff += 2 * .pi}
                            accumulator += diff*30 / .pi
                        }
                        accumulator=max(1,min(60,accumulator))
                        let minutes=Int(accumulator.rounded())
                        if minutes != clock.selectedMinutes {clock.setMinutes(minutes)}
                    } else {
                        accumulator=Double(clock.selectedMinutes)
                        horizontal=value.startLocation.y>87
                    }
                    lastAngle=angle;lastX=x
                }.onEnded { _ in lastAngle=nil })
                .help(clock.running ? "Pause to wind the timer" : "Turn the tomato cap, or drag the cream measuring band")
        }.frame(width:width,height:height,alignment:.topLeading)
    }
}

struct KitchenTimerView: View {
    @ObservedObject var desk: Desk
    @ObservedObject var clock: FocusClock
    var body: some View {
        let link = clock.state.sessionProject ?? clock.state.association ?? desk.ledger.workingTicketID
        let title = desk.project(link)?.title
        ZStack(alignment: .topLeading) {
            TomatoMechanicalFace(clock:clock).offset(x:10,y:11)
            // Tap the stem to start or pause. Drag the lower body to reposition.
            Button { clock.playPause(defaultProject: desk.ledger.workingTicketID) } label: {
                Color.clear.contentShape(Rectangle()).frame(width:48,height:30)
            }.buttonStyle(.plain).position(x:timerWidth/2,y:23).help("Start or pause")
            ObjectGrip().frame(width:140,height:43).position(x:timerWidth/2,y:159)
                .help("Move timer")
            // Only the essential countdown and start/pause affordance remain.
            // They are printed directly on the tomato; no panel or material.
            Button { clock.playPause(defaultProject:desk.ledger.workingTicketID) } label: {
                HStack(spacing:4) {
                    Image(systemName:clock.running ? "pause.fill" : "play.fill").font(.system(size:7,weight:.semibold))
                    Text(String(format:"%02d:%02d",clock.remaining/60,clock.remaining%60))
                        .font(.system(size:11,weight:.semibold,design:.monospaced)).monospacedDigit()
                }.foregroundStyle(Color.white.opacity(0.90))
                    .shadow(color:.black.opacity(0.32),radius:1,x:0,y:1)
                    .padding(5).contentShape(Rectangle())
            }.buttonStyle(.plain).position(x:timerWidth/2,y:153)
                .help("\(clock.state.phase == .focus ? "Focus" : "Break") · \(title ?? "No ticket selected") · click to start or pause; right-click for settings")
            if let title = title {
                Text(title).font(.system(size:9,weight:.medium)).lineLimit(1)
                    .foregroundStyle(.white.opacity(0.82)).shadow(color:.black.opacity(0.3),radius:1,x:0,y:1)
                    .frame(maxWidth:130).position(x:timerWidth/2,y:167).allowsHitTesting(false)
            }
        }.frame(width:timerWidth,height:timerHeight,alignment:.topLeading)
            .contextMenu {
                Button(clock.running ? "Pause timer" : "Start timer") { clock.playPause(defaultProject:desk.ledger.workingTicketID) }
                Button("Reset timer") { clock.reset() }
                Divider()
                Button(clock.state.phase == .focus ? "✓ Focus" : "Focus") { clock.selectPhase(.focus) }
                Button(clock.state.phase == .rest ? "✓ Break" : "Break") { clock.selectPhase(.rest) }
                Menu("Set duration") {
                    ForEach([5,15,25,50,60],id:\.self) { minutes in
                        Button("\(minutes) minutes") { clock.setMinutes(minutes) }.disabled(clock.running)
                    }
                }
                Menu("Linked ticket") {
                    Button("Use working ticket automatically") { clock.associate(nil) }.disabled(clock.state.sessionLength != nil)
                    ForEach(desk.projects.filter { !$0.completed && !$0.dismissed }) { item in
                        Button(item.title) { clock.associate(item.id) }.disabled(clock.state.sessionLength != nil)
                    }
                }
            }
    }
}

// MARK: - Transparent desktop windows
final class ObjectPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let desk = Desk()
    let clock = FocusClock()
    var panels: [NSPanel] = []
    var status: NSStatusItem?
    var pinned = false
    private var ledgerObserver: AnyCancellable?
    private var paperFontMenu: NSMenu?
    private var receiptPanel: NSPanel?
    private var receiptID: UUID?
    private var flightPanel: NSPanel?
    private var stationsHidden = false
    private var railPreview: NSPanel?
    private var railPreviewID: UUID?
    private var transferPose: CheckTransferPose?
    private var transferOffset = CGPoint.zero
    private var transferStart = CGPoint.zero
    private var transferFromPad = false
    private var transferGrab = CGPoint.zero
    private var transferReleased = false
    private var transferBusy = false
    private var railEnabled = UserDefaults.standard.object(forKey: "RailEnabled") as? Bool ?? true
    private var timerEnabled = UserDefaults.standard.object(forKey: "TimerEnabled") as? Bool ?? true
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1100, height: 750)
        let total = padWidth + printerWidth + spikeWidth + 25
        let x = max(screen.minX + 8, screen.midX - total / 2)
        let top = min(screen.maxY - 20, screen.midY + 240)
        panels = [
            makePanel("Server pad", root: PadView(desk: desk).preferredColorScheme(.light), origin: NSPoint(x: x, y: top - padHeight), size: NSSize(width: padWidth, height: padHeight)),
            makePanel("Printer", root: PrinterView(desk: desk).preferredColorScheme(.light), origin: NSPoint(x: x + padWidth + 8, y: top - printerIdleHeight), size: NSSize(width: printerWidth, height: printerIdleHeight)),
            makePanel("Ticket spike", root: SpikeView(desk: desk).preferredColorScheme(.light), origin: NSPoint(x: x + padWidth + printerWidth + 17, y: top - padHeight + 16), size: NSSize(width: spikeWidth, height: spikeHeight))
        ]
        let railOrigin = clampedOrigin(NSPoint(x: screen.midX-railWidth/2, y: screen.maxY-railHeight-9),
                                       size: NSSize(width: railWidth,height: railHeight))
        let timerOrigin = clampedOrigin(NSPoint(x: screen.maxX-timerWidth-14, y: screen.minY+18),
                                        size: NSSize(width: timerWidth,height: timerHeight))
        panels.append(makePanel("Order rail", root: RailView(desk: desk).preferredColorScheme(.light),
                                origin: railOrigin, size: NSSize(width: railWidth,height: railHeight)))
        panels.append(makePanel("Kitchen timer", root: KitchenTimerView(desk: desk, clock: clock).preferredColorScheme(.light),
                                origin: timerOrigin, size: NSSize(width: timerWidth,height: timerHeight)))
        desk.railDrag = { [weak self] id, point, phase in self?.railDragged(id, point: point, phase: phase) }
        desk.requestNewCheck = { [weak self] in
            guard let self = self else { return }
            self.desk.startFreshCheck(); self.panels.first?.makeKeyAndOrderFront(nil)
        }
        desk.requestOpenCheck = { [weak self] id in self?.openFromRail(id) }
        desk.requestParkCheck = { [weak self] in self?.hangCurrentCheck() }
        desk.timerAssociation = { [weak self] id in self?.associateTimer(id) }
        desk.finishProjectFocus = { [weak self] id in self?.clock.settleProject(id) }
        clock.onRecord = { [weak self] id, seconds, completed in self?.desk.recordFocus(id, seconds: seconds, completedSession: completed) }
        clock.beginClock()
        desk.paperMoved = { [weak self] point, ended in self?.paperMoved(point, ended: ended) }
        desk.beginPaperDrag = { [weak self] in self?.detachPaper() }
        desk.tearPaper = { [weak self] in self?.detachPaper(nudge: true) }
        desk.requestFiling = { [weak self] in self?.beginFiling() }
        ledgerObserver = desk.$ledger.map { ledger -> String in
            guard let ticket = ledger.active else { return "none" }
            return ticket.id.uuidString + (ticket.detached ? ":loose" : ":attached")
        }.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.syncReceiptWindows() }
        }
        syncReceiptWindows()
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Show Order Up", action: #selector(showAll), keyEquivalent: "1").target = self
        appMenu.addItem(withTitle: "Hide stations", action: #selector(hideAll), keyEquivalent: "2").target = self
        appMenu.addItem(withTitle: "Quit Order Up", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu; menu.addItem(appItem); NSApp.mainMenu = menu
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status?.button?.image = NSImage(systemSymbolName: "receipt", accessibilityDescription: "Order Up")
        status?.button?.title = " Order Up"
        let pop = NSMenu()
        pop.addItem(withTitle: "Show all stations", action: #selector(showAll), keyEquivalent: "").target = self
        pop.addItem(withTitle: "Hide stations", action: #selector(hideAll), keyEquivalent: "").target = self
        pop.addItem(withTitle: "Keep stations above other windows", action: #selector(togglePin(_:)), keyEquivalent: "").target = self
        pop.addItem(withTitle: "Refresh calendar", action: #selector(refreshCalendar), keyEquivalent: "").target = self
        let railItem = pop.addItem(withTitle: "Show order rail", action: #selector(toggleRail(_:)), keyEquivalent: "")
        railItem.target = self; railItem.state = railEnabled ? .on : .off
        let timerItem = pop.addItem(withTitle: "Show kitchen timer", action: #selector(toggleTimer(_:)), keyEquivalent: "")
        timerItem.target = self; timerItem.state = timerEnabled ? .on : .off
        let timerControls = NSMenuItem(title:"Kitchen timer controls",action:nil,keyEquivalent:"")
        let timerMenu = NSMenu(title:"Kitchen timer controls")
        timerMenu.addItem(withTitle:"Start / pause",action:#selector(timerToggle),keyEquivalent:"").target=self
        timerMenu.addItem(withTitle:"Reset",action:#selector(timerReset),keyEquivalent:"").target=self
        timerMenu.addItem(withTitle:"Focus",action:#selector(timerFocus),keyEquivalent:"").target=self
        timerMenu.addItem(withTitle:"Break",action:#selector(timerBreak),keyEquivalent:"").target=self
        timerControls.submenu=timerMenu;pop.addItem(timerControls)

        let fontItem = NSMenuItem(title: "Paper font", action: nil, keyEquivalent: "")
        let fontMenu = NSMenu(title: "Paper font")
        fontMenu.autoenablesItems = false
        paperFontMenu = fontMenu
        let defaultLabel = PaperFonts.rounded != nil ? "Arial Rounded (default)" : "System Rounded (default)"
        fontMenu.addItem(makeFontItem(defaultLabel, face: ""))
        if let futura = PaperFonts.futura {
            fontMenu.addItem(makeFontItem(futura.label, face: futura.face))
        }
        fontMenu.addItem(.separator())
        let allItem = NSMenuItem(title: "Other Font Book fonts", action: nil, keyEquivalent: "")
        let allMenu = NSMenu(title: "Other Font Book fonts")
        allMenu.autoenablesItems = false
        // Group by first letter so even large personal font libraries stay easy to browse.
        let otherFonts = PaperFonts.installed.filter { $0.face != PaperFonts.rounded?.face && $0.face != PaperFonts.futura?.face }
        let groups = Dictionary(grouping: otherFonts) { String($0.label.prefix(1)).uppercased() }
        for letter in groups.keys.sorted() {
            let groupItem = NSMenuItem(title: letter, action: nil, keyEquivalent: "")
            let groupMenu = NSMenu(title: letter)
            groupMenu.autoenablesItems = false
            for option in groups[letter] ?? [] {
                groupMenu.addItem(makeFontItem(option.label, face: option.face))
            }
            groupItem.submenu = groupMenu
            allMenu.addItem(groupItem)
        }
        allItem.submenu = allMenu
        fontMenu.addItem(allItem)
        fontItem.submenu = fontMenu
        updateFontMenuChecks(fontMenu)
        pop.addItem(fontItem)
        pop.addItem(.separator())
        pop.addItem(withTitle: "Quit Order Up", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status?.menu = pop
        showAll()
    }
    func makePanel<V: View>(_ title: String, root: V, origin: NSPoint, size: NSSize, restorePosition: Bool = true) -> NSPanel {
        let p = ObjectPanel(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        p.title = title
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.isMovable = true; p.isMovableByWindowBackground = false; p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
        p.contentView = NSHostingView(rootView: root)
        p.setContentSize(size)
        p.setFrameOrigin(origin)
        if restorePosition, let stored = UserDefaults.standard.string(forKey: "ObjectFrames.\(title)") {
            let frame = NSRectFromString(stored)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
                p.setFrameOrigin(NSPoint(x: frame.minX, y: frame.maxY - size.height))
            }
        }
        p.level = pinned ? .floating : .normal
        return p
    }
    // Attach the sheet as a child panel so moving the printer carries it
    // along. The first paper drag removes that relationship in place.
    private func detachPaper(nudge: Bool = false) {
        guard !desk.isFiling, desk.ledger.active?.detached == false,
              let p = receiptPanel else { return }
        let frame = p.frame
        p.parent?.removeChildWindow(p)
        p.setFrameOrigin(frame.origin)
        desk.paperTension = 0
        desk.detach()
        if nudge {
            let origin = NSPoint(x: frame.minX, y: frame.minY - 18)
            p.setFrameOrigin(clampedOrigin(origin, size: frame.size))
        }
        p.orderFrontRegardless()
    }
    private func discardReceiptPanel() {
        if let panel = receiptPanel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        receiptPanel = nil
        receiptID = nil
    }
    private func syncReceiptWindows() {
        guard panels.count >= 3 else { return }
        guard let ticket = desk.ledger.active else {
            discardReceiptPanel()
            desk.spikeTargeted = false
            return
        }
        if receiptID == ticket.id, let existing = receiptPanel {
            if ticket.detached, let parent = existing.parent {
                let location = existing.frame.origin
                parent.removeChildWindow(existing)
                existing.setFrameOrigin(location)
            }
            return
        }
        discardReceiptPanel()
        receiptID = ticket.id
        let printer = panels[1]
        let size = receiptWindowSize(ticket)
        let initial = NSPoint(x: printer.frame.minX + 69 - receiptMargin,
                              y: printer.frame.maxY - printerMouthY + receiptMargin - size.height)
        let origin = ticket.detached ? clampedOrigin(initial, size: size) : initial
        let p = makePanel("Receipt", root: LiveReceiptView(desk: desk, ticket: ticket).preferredColorScheme(.light),
                          origin: origin, size: size, restorePosition: false)
        receiptPanel = p
        if !ticket.detached { printer.addChildWindow(p, ordered: .above) }
        if !stationsHidden { p.makeKeyAndOrderFront(nil) }
        else { p.orderOut(nil) }
    }
    private func associateTimer(_ id: UUID?) {
        guard clock.state.sessionLength == nil else {
            desk.railMessage = "Finish or reset the current timer before changing its ticket."
            return
        }
        clock.associate(id)
        if panels.count >= 5 && !stationsHidden && timerEnabled { panels[4].orderFrontRegardless() }
        desk.railMessage = nil
    }
    private func positionOfPadPage() -> CGPoint {
        CGPoint(x:panels[0].frame.minX+17+247/2,y:panels[0].frame.maxY-12-26-375/2)
    }
    private func railPosition(_ item: NamedTicket, include: Bool) -> (CGPoint,RailSlot,Int) {
        var tickets = desk.railProjects
        if include && !tickets.contains(where:{$0.id==item.id}) {
            tickets.append(item)
            tickets.sort {
                if let a = $0.due,let b = $1.due,a != b { return a < b }
                if ($0.due != nil) != ($1.due != nil) { return $0.due != nil }
                return $0.created < $1.created
            }
        }
        let index = tickets.firstIndex(where:{$0.id==item.id}) ?? 0
        let slot = RailSlot(ticket:item,index:index%5,taskCount:desk.checklist(item.id).count)
        let f = panels[3].frame
        // Rotation is anchored at the top, so compensate for the center.
        let radians = slot.tilt * .pi/180
        let px = slot.x+slot.width/2-CGFloat(sin(radians))*slot.height/2
        let py = slot.y+CGFloat(cos(radians))*slot.height/2
        return (CGPoint(x:f.minX+px,y:f.maxY-py),slot,index/5)
    }
    private func snapshotPadPage() -> NSImage? {
        guard let view=panels.first?.contentView else{return nil}
        let y:CGFloat=view.isFlipped ? 38 : view.bounds.height-413
        let rect=NSRect(x:17,y:y,width:247,height:375)
        guard let bitmap=view.bitmapImageRepForCachingDisplay(in:rect) else{return nil}
        view.cacheDisplay(in:rect,to:bitmap)
        let image=NSImage(size:rect.size)
        image.addRepresentation(bitmap)
        return image
    }
    private func beginCheckFlight(_ id: UUID, point: CGPoint) -> Bool {
        guard !transferBusy, !desk.isFiling, let item = desk.project(id), !item.completed, !item.dismissed else { return false }
        railPreview?.orderOut(nil)
        transferFromPad = desk.ledger.workingTicketID == id
        let (railCenter,slot,_) = railPosition(item,include:false)
        let center = transferFromPad ? positionOfPadPage() : railCenter
        let pose = transferFromPad ? CheckTransferPose() : CheckTransferPose(scaleX:slot.width/247,scaleY:slot.height/375,tilt:slot.tilt)
        transferPose = pose; transferStart = center
        transferOffset = CGPoint(x:center.x-point.x,y:center.y-point.y)
        transferGrab=point;transferReleased = !transferFromPad
        let snapshot=transferFromPad ? snapshotPadPage() : nil
        desk.draggingProjectID = id; railPreviewID = id
        let p = makePanel("Moving check",root:CheckTransferView(desk:desk,pose:pose,ticket:item,snapshot:snapshot).preferredColorScheme(.light),
                          origin:NSPoint(x:center.x-150,y:center.y-210),size:NSSize(width:300,height:420),restorePosition:false)
        p.ignoresMouseEvents = true
        p.level = NSWindow.Level(rawValue:NSWindow.Level.floating.rawValue+2)
        railPreview = p; p.orderFrontRegardless()
        if transferFromPad {
            withAnimation(.easeOut(duration:0.14)) { pose.peel=0.14 }
        } else {
            withAnimation(.spring(response:0.26,dampingFraction:0.78)) { pose.lift=1 }
        }
        return true
    }
    private func clearCheckFlight() {
        railPreview?.orderOut(nil);railPreview=nil;railPreviewID=nil;transferPose=nil
        desk.draggingProjectID=nil;desk.padTargeted=false;desk.railTargeted=false;transferBusy=false
    }
    private func finishCheckFlight(to center: CGPoint, scaleX: CGFloat, scaleY: CGFloat, tilt: Double,
                                   completion: @escaping () -> Void) {
        guard let pose = transferPose, let preview = railPreview else { completion();clearCheckFlight();return }
        transferBusy=true
        desk.padTargeted=false;desk.railTargeted=false
        withAnimation(.easeInOut(duration:0.33)) {
            pose.scaleX=scaleX;pose.scaleY=scaleY;pose.tilt=tilt;pose.lift=0;pose.peel=0
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration=0.33
            context.timingFunction=CAMediaTimingFunction(name:.easeInEaseOut)
            preview.animator().setFrameOrigin(NSPoint(x:center.x-150,y:center.y-210))
        }, completionHandler:nil)
        DispatchQueue.main.asyncAfter(deadline:.now()+0.35) { [weak self] in
            guard let self = self else {return}
            completion()
            self.clearCheckFlight()
        }
    }
    private func attachCurrentCheck(_ id:UUID) {
        guard let item=desk.project(id) else {clearCheckFlight();return}
        let (center,slot,page)=railPosition(item,include:true)
        desk.railPage=page
        finishCheckFlight(to:center,scaleX:slot.width/247,scaleY:slot.height/375,tilt:slot.tilt) { [weak self] in
            self?.desk.parkProject()
            if let self=self {self.panels[3].orderFrontRegardless()}
        }
    }
    private func openFromRail(_ id:UUID) {
        guard !transferBusy, let item=desk.project(id) else{return}
        if let active=desk.ledger.active,active.projectID != id {
            desk.railMessage="Return the current receipt before moving another check.";return
        }
        let (center,_,_)=railPosition(item,include:false)
        guard beginCheckFlight(id,point:center) else{return}
        finishCheckFlight(to:positionOfPadPage(),scaleX:1,scaleY:1,tilt:0){[weak self] in
            self?.desk.activateProject(id)
            self?.panels.first?.makeKeyAndOrderFront(nil)
        }
    }
    private func hangCurrentCheck() {
        guard !transferBusy, let id=desk.preparePeel() else{return}
        if !railEnabled {
            railEnabled=true
            UserDefaults.standard.set(true,forKey:"RailEnabled")
            status?.menu?.items.first(where:{$0.title=="Show order rail"})?.state = .on
        }
        panels[3].orderFrontRegardless()
        guard beginCheckFlight(id,point:positionOfPadPage()),let pose=transferPose else{return}
        transferBusy=true
        withAnimation(.easeInOut(duration:0.25)) {pose.peel=0.90}
        DispatchQueue.main.asyncAfter(deadline:.now()+0.26) { [weak self] in
            guard let self=self else{return}
            self.transferReleased=true
            withAnimation(.easeOut(duration:0.12)) {pose.peel=0.08;pose.lift=1}
            DispatchQueue.main.asyncAfter(deadline:.now()+0.13) {[weak self] in self?.attachCurrentCheck(id)}
        }
    }
    private func railDragged(_ id:UUID,point:NSPoint,phase:RailDragPhase) {
        guard panels.count>=5,!desk.isFiling,!transferBusy else{return}
        let onPad=panels[0].isVisible && panels[0].frame.insetBy(dx:-10,dy:-10).contains(point)
        let onRail=panels[3].isVisible && panels[3].frame.contains(point)
        let onTimer=panels[4].isVisible && panels[4].frame.contains(point)
        switch phase {
        case .began:
            _=beginCheckFlight(id,point:point)
        case .moved:
            guard railPreviewID==id else{return}
            if transferFromPad && !transferReleased,let pose=transferPose {
                let dx=point.x-transferGrab.x,dy=point.y-transferGrab.y
                let distance=hypot(dx,dy)
                let progress=min(1,distance/72)
                if progress<1 {
                    pose.peel=0.14+0.82*Double(progress)
                    // Sheet remains fixed at the glue edge until the peel
                    // front reaches it; the corner visibly rises first.
                    railPreview?.setFrameOrigin(NSPoint(x:transferStart.x-150,y:transferStart.y-210))
                } else {
                    transferReleased=true
                    // Keep the original grab offset: the lifted corner
                    // catches up to the pointer as the final glued edge lets go.
                    withAnimation(.spring(response:0.23,dampingFraction:0.67)) {pose.peel=0;pose.lift=1}
                    let destination=NSPoint(x:point.x+transferOffset.x-150,y:point.y+transferOffset.y-210)
                    NSAnimationContext.runAnimationGroup({ context in
                        context.duration=0.12
                        context.timingFunction=CAMediaTimingFunction(name:.easeOut)
                        self.railPreview?.animator().setFrameOrigin(destination)
                    },completionHandler:nil)
                }
            } else {
                railPreview?.setFrameOrigin(NSPoint(x:point.x+transferOffset.x-150,y:point.y+transferOffset.y-210))
            }
            desk.padTargeted=onPad && !transferFromPad
            desk.railTargeted=onRail && transferFromPad
        case .ended:
            guard railPreviewID==id,let item=desk.project(id) else{clearCheckFlight();return}
            if onTimer {associateTimer(id)}
            else if onRail && transferFromPad {attachCurrentCheck(id);return}
            else if onPad && !transferFromPad {
                if desk.ledger.active==nil || desk.ledger.active?.projectID==id {
                    finishCheckFlight(to:positionOfPadPage(),scaleX:1,scaleY:1,tilt:0){[weak self] in
                        self?.desk.activateProject(id);self?.panels.first?.makeKeyAndOrderFront(nil)
                    }
                    return
                }
                desk.railMessage="Return the current receipt before moving another check."
            }
            let slot=railPosition(item,include:false).1
            finishCheckFlight(to:transferStart,scaleX:transferFromPad ? 1 : slot.width/247,
                              scaleY:transferFromPad ? 1 : slot.height/375,tilt:transferFromPad ? 0 : slot.tilt){}
        }
    }
    private func clampedOrigin(_ origin: NSPoint, size: NSSize) -> NSPoint {
        let center = NSPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main else { return origin }
        let f = screen.visibleFrame
        return NSPoint(x: min(max(origin.x, f.minX), max(f.minX, f.maxX - size.width)),
                       y: min(max(origin.y, f.minY), max(f.minY, f.maxY - size.height)))
    }
    private var spikeDropBounds: NSRect? {
        guard panels.count >= 3, panels[2].isVisible else { return nil }
        let f = panels[2].frame
        // Generous physical target: the pin, the pile and the base, not just a
        // tiny hidden text rectangle. Padding makes a near miss forgiving.
        return NSRect(x: f.midX - 70, y: f.minY + 8, width: 140, height: f.height - 10).insetBy(dx: -12, dy: -10)
    }
    private func paperMoved(_ point: NSPoint, ended: Bool) {
        if !desk.isFiling, panels.count >= 4, panels[3].isVisible,
           NSRect(x:panels[3].frame.minX,y:panels[3].frame.maxY-95,width:panels[3].frame.width,height:95).contains(point) {
            desk.spikeTargeted=false; desk.railTargeted = !ended
            if ended { desk.parkLooseReceipt(); desk.railTargeted=false; panels[3].orderFrontRegardless() }
            return
        }
        desk.railTargeted=false
        guard !desk.isFiling, let paper = receiptPanel, let bounds = spikeDropBounds else {
            desk.spikeTargeted = false
            return
        }
        let actualPaper = paper.frame.insetBy(dx: receiptMargin, dy: receiptMargin)
        // Accept either a cursor over the spike or a sheet whose center/lower
        // half overlaps the physical target. Both are in AppKit screen space.
        let center = NSPoint(x: actualPaper.midX, y: actualPaper.midY)
        let overlap = actualPaper.intersection(bounds)
        let overlapArea = overlap.isNull ? CGFloat(0) : overlap.width * overlap.height
        let over = bounds.contains(point) || bounds.contains(center) || overlapArea > actualPaper.width * actualPaper.height * 0.16
        desk.spikeTargeted = over && desk.canFile && !ended
        if !ended { desk.receiptHint = nil; return }
        guard over else { return }
        if desk.canFile { beginFiling() }
        else {
            desk.receiptHint = "Finish every item before filing."
            paper.orderFrontRegardless()
        }
    }
    private func beginFiling() {
        guard desk.canFile, !desk.isFiling, let ticket = desk.ledger.active,
              panels.count >= 3, let paper = receiptPanel else { return }
        desk.isFiling = true
        desk.spikeTargeted = false
        desk.receiptHint = nil
        let spike = panels[2]
        if !spike.isVisible { spike.orderFrontRegardless() }
        let f = spike.frame
        let rank = min(desk.ledger.archive.count, 10)
        // A single transparent animation surface spans the entire trajectory.
        // The sheet is drawn with its exact original size and content, no
        // shrinking, fading or substitute thumbnail at the handoff.
        let area = paper.frame.union(f).insetBy(dx: -receiptHeight(ticket.orderIDs.count)/2,
                                               dy: -receiptHeight(ticket.orderIDs.count)/2)
        func local(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x - area.minX, y: area.maxY - point.y)
        }
        let flight = FilingFlight(center: local(CGPoint(x: paper.frame.midX, y: paper.frame.midY)))
        let overlay = makePanel("Filing animation",
            root: FilingFlightView(flight: flight, desk: desk, ticket: ticket, size: area.size,
                                   spikeOrigin: local(CGPoint(x: f.minX, y: f.maxY))).preferredColorScheme(.light),
            origin: area.origin, size: area.size, restorePosition: false)
        overlay.ignoresMouseEvents = true
        overlay.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        flightPanel = overlay
        overlay.orderFrontRegardless()
        paper.orderOut(nil)
        let tip = local(CGPoint(x: f.midX, y: f.maxY - spikeTipY))
        let base = local(CGPoint(x: f.midX, y: f.maxY - settledY(rank)))
        func stage(_ delay: Double, _ animation: Animation, _ update: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now()+delay) { [weak self] in
                guard let self = self, self.desk.isFiling, self.desk.ledger.active?.id == ticket.id else { return }
                withAnimation(animation) { update() }
            }
        }
        // Raise the paper just above the actual tip and bank it slightly.
        stage(0.035, .easeInOut(duration: 0.28)) {
            flight.center = CGPoint(x: tip.x, y: tip.y-6)
            flight.pose = PaperPose(pitch: 62, rotation: settledRotation(rank)*0.45,
                                    sizeScale: 1, flex: 0.08, crease: 0.03, flutter: 0.45)
        }
        // The point catches the middle. Its center stops while the loose
        // edges press down, so the paper tents under pressure before tearing.
        stage(0.315, .easeOut(duration: 0.17)) {
            flight.center = tip
            flight.pose = PaperPose(pitch: 69, rotation: settledRotation(rank)*0.65,
                                    sizeScale: 1, flex: 1.0, crease: 0.85, flutter: -0.22)
        }
        // Momentary resistance, then a quick give as the point breaks through.
        stage(0.525, .easeIn(duration: 0.105)) {
            flight.pierced = true
            flight.center = CGPoint(x: tip.x, y: tip.y+17)
            flight.pose = PaperPose(pitch: 76, rotation: settledRotation(rank)+2.5,
                                    sizeScale: 0.97, flex: 0.26, crease: 0.94, flutter: 0.6)
        }
        // The center stays on the shaft. The edges flutter with the release.
        stage(0.63, .timingCurve(0.42, 0.02, 0.76, 0.96, duration: 0.39)) {
            flight.center = CGPoint(x: base.x, y: base.y-4)
            flight.pose = PaperPose(pitch: 74, rotation: settledRotation(rank)-2.0,
                                    sizeScale: Double(stackScale), flex: 0.55, crease: 0.65, flutter: -0.55)
        }
        // Soft impact: a quick compression, a tiny rebound, then permanent
        // subtle creases on the finished stack rather than a pristine sheet.
        stage(1.02, .easeIn(duration: 0.095)) {
            flight.center = base
            flight.pose = PaperPose(pitch: 76, rotation: settledRotation(rank),
                                    sizeScale: Double(stackScale), flex: 0.54, crease: 0.69, flutter: 0.17)
        }
        stage(1.115, .easeOut(duration: 0.12)) {
            flight.center = CGPoint(x: base.x, y: base.y-2.5)
            flight.pose = PaperPose(pitch: 76, rotation: settledRotation(rank)+0.8,
                                    sizeScale: Double(stackScale), flex: 0.24, crease: 0.42, flutter: -0.13)
        }
        stage(1.235, .easeInOut(duration: 0.17)) {
            flight.center = base
            flight.pose = settledPose(rank)
        }
        DispatchQueue.main.asyncAfter(deadline: .now()+1.43) { [weak self] in
            guard let self = self, self.desk.ledger.active?.id == ticket.id else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { self.desk.fileTicket() }
            DispatchQueue.main.asyncAfter(deadline: .now()+0.035) { [weak self] in
                overlay.orderOut(nil)
                self?.flightPanel = nil
                self?.desk.isFiling = false
            }
        }
    }
    @objc func showAll() {
        stationsHidden = false
        NSApp.activate(ignoringOtherApps: true)
        for (index, p) in panels.enumerated().reversed() {
            if (index == 3 && !railEnabled) || (index == 4 && !timerEnabled) { p.orderOut(nil) }
            else { p.orderFrontRegardless() }
        }
        panels.first?.makeKeyAndOrderFront(nil)
        if railEnabled && panels.count >= 4 { panels[3].orderFrontRegardless() }
        if !desk.isFiling { receiptPanel?.makeKeyAndOrderFront(nil) }
        else { flightPanel?.orderFrontRegardless() }
    }
    @objc func hideAll() {
        stationsHidden = true
        panels.forEach { $0.orderOut(nil) }
        receiptPanel?.orderOut(nil)
        flightPanel?.orderOut(nil)
        railPreview?.orderOut(nil)
    }
    @objc func timerToggle() { clock.playPause(defaultProject:desk.ledger.workingTicketID) }
    @objc func timerReset() { clock.reset() }
    @objc func timerFocus() { clock.selectPhase(.focus) }
    @objc func timerBreak() { clock.selectPhase(.rest) }
    @objc func toggleRail(_ item: NSMenuItem) {
        railEnabled.toggle(); item.state = railEnabled ? .on : .off
        UserDefaults.standard.set(railEnabled, forKey: "RailEnabled")
        if panels.count >= 4 { if railEnabled { showAll(); panels[3].orderFrontRegardless() } else { panels[3].orderOut(nil) } }
    }
    @objc func toggleTimer(_ item: NSMenuItem) {
        timerEnabled.toggle(); item.state = timerEnabled ? .on : .off
        UserDefaults.standard.set(timerEnabled, forKey: "TimerEnabled")
        if panels.count >= 5 { if timerEnabled { showAll(); panels[4].orderFrontRegardless() } else { panels[4].orderOut(nil) } }
    }
    @objc func togglePin(_ sender: NSMenuItem) {
        pinned.toggle(); sender.state = pinned ? .on : .off
        panels.forEach { $0.level = pinned ? .floating : .normal }
        if !desk.isFiling { receiptPanel?.level = pinned ? .floating : .normal }
    }
    private func makeFontItem(_ title: String, face: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(selectPaperFont(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = face
        return item
    }
    private func updateFontMenuChecks(_ menu: NSMenu) {
        let stored = desk.paperFontName
        let selected = !stored.isEmpty && NSFont(name: stored, size: 14) != nil ? stored : ""
        for item in menu.items {
            if let face = item.representedObject as? String {
                item.state = face == selected ? .on : .off
            }
            if let submenu = item.submenu { updateFontMenuChecks(submenu) }
        }
    }
    @objc func selectPaperFont(_ sender: NSMenuItem) {
        guard !desk.isFiling, let face = sender.representedObject as? String else { return }
        desk.choosePaperFont(face)
        if let menu = paperFontMenu { updateFontMenuChecks(menu) }
    }
    @objc func refreshCalendar() { desk.connectCalendar() }
    func applicationWillTerminate(_ notification: Notification) {
        for panel in panels { UserDefaults.standard.set(NSStringFromRect(panel.frame), forKey: "ObjectFrames.\(panel.title)") }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showAll(); return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
