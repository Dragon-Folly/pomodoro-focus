// Pomodoro — a single-file SwiftUI app for macOS. Build with ./build.sh
import SwiftUI
import AppKit
import AVFoundation
import UserNotifications
import Charts
import UniformTypeIdentifiers

// MARK: - Models

enum SessionKind: String, Codable, CaseIterable {
    case work, shortBreak, longBreak
    var title: String {
        switch self { case .work: "Focus"; case .shortBreak: "Short Break"; case .longBreak: "Long Break" }
    }
}

enum Priority: Int, Codable, CaseIterable, Identifiable {
    case none = 0, low, medium, high
    var id: Int { rawValue }
    var label: String { ["None", "Low", "Medium", "High"][rawValue] }
    var color: Color { [Color.secondary, .blue, .orange, .red][rawValue] }
    var symbol: String { String(repeating: "!", count: rawValue) }
}

enum Recurrence: String, Codable, CaseIterable {
    case none, daily, weekdays, weekly, monthly
    var label: String { rawValue == "none" ? "Never" : rawValue.capitalized }
    func next(after d: Date) -> Date {
        let cal = Calendar.current
        switch self {
        case .none: return d
        case .daily: return cal.date(byAdding: .day, value: 1, to: d)!
        case .weekdays:
            var n = cal.date(byAdding: .day, value: 1, to: d)!
            while cal.isDateInWeekend(n) { n = cal.date(byAdding: .day, value: 1, to: n)! }
            return n
        case .weekly: return cal.date(byAdding: .day, value: 7, to: d)!
        case .monthly: return cal.date(byAdding: .month, value: 1, to: d)!
        }
    }
}

struct Subtask: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var done = false
    var due: Date?
}

struct TaskItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var notes = ""
    var priority: Priority = .none
    var done = false
    var completedAt: Date?
    var project: String?            // nil = no project
    var tags: [String] = []
    var subtasks: [Subtask] = []
    var plannedPomodoros = 1
    var completedPomodoros = 0
    var dueDate: Date?
    var reminder: Date?
    var reminderFired = false
    var recurrence: Recurrence = .none
    var created = Date()
    var isEvent = false               // calendar event (errand, appointment…) rather than a focus task
    var durationMinutes: Int?         // nil = automatic (planned pomodoros, or the default event length)
    var color: String?                // nil = automatic (priority / event color)
    var isStudy = false               // a planned study session (green), as opposed to a due date (accent red)
    var group: UUID?                  // the bubble it sits in (nil = ungrouped)
    var order: Double = 0             // its place when tasks are in your own order (drag to change)
}

extension TaskItem {
    /// Tolerant decoding: fields missing from older data files fall back to defaults instead of failing.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        priority = try c.decodeIfPresent(Priority.self, forKey: .priority) ?? .none
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
        project = try c.decodeIfPresent(String.self, forKey: .project)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        subtasks = try c.decodeIfPresent([Subtask].self, forKey: .subtasks) ?? []
        plannedPomodoros = try c.decodeIfPresent(Int.self, forKey: .plannedPomodoros) ?? 1
        completedPomodoros = try c.decodeIfPresent(Int.self, forKey: .completedPomodoros) ?? 0
        dueDate = try c.decodeIfPresent(Date.self, forKey: .dueDate)
        reminder = try c.decodeIfPresent(Date.self, forKey: .reminder)
        reminderFired = try c.decodeIfPresent(Bool.self, forKey: .reminderFired) ?? false
        recurrence = try c.decodeIfPresent(Recurrence.self, forKey: .recurrence) ?? .none
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        isEvent = try c.decodeIfPresent(Bool.self, forKey: .isEvent) ?? false
        durationMinutes = try c.decodeIfPresent(Int.self, forKey: .durationMinutes)
        color = try c.decodeIfPresent(String.self, forKey: .color)
        isStudy = try c.decodeIfPresent(Bool.self, forKey: .isStudy) ?? false
        group = try c.decodeIfPresent(UUID.self, forKey: .group)
        order = try c.decodeIfPresent(Double.self, forKey: .order) ?? 0
    }
}

/// What a calendar item is: a task with a due date (accent strip), a planned study session (green strip),
/// or an event (tinted card). Stored as `isEvent` / `isStudy` on the task.
enum ItemKind: String, CaseIterable, Identifiable {
    case task, study, event
    var id: String { rawValue }
    var label: String { switch self { case .task: "Due date"; case .study: "Study session"; case .event: "Event" } }
    var short: String { switch self { case .task: "Task"; case .study: "Study"; case .event: "Event" } }
    var icon: String { switch self { case .task: "timer"; case .study: "book-open-text"; case .event: "calendar" } }
}

extension TaskItem {
    var kind: ItemKind {
        get { isEvent ? .event : isStudy ? .study : .task }
        set { isEvent = newValue == .event; isStudy = newValue == .study }
    }
}

/// A bubble of tasks (replaces projects). Its place in `AppData.groups` is its order on All Tasks.
struct TaskGroup: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var color = "#7C8CF8"
    var collapsed = false

    static let palette: [(name: String, hex: String)] = [
        ("Red", "#E5484D"), ("Orange", "#F76B15"), ("Amber", "#E2A336"), ("Green", "#30A46C"),
        ("Teal", "#12A594"), ("Blue", "#0090FF"), ("Indigo", "#7C8CF8"), ("Purple", "#8E4EC6"),
        ("Pink", "#D6409F"), ("Gray", "#8B8D98"),
    ]
}

extension TaskGroup {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Group"
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? "#7C8CF8"
        collapsed = try c.decodeIfPresent(Bool.self, forKey: .collapsed) ?? false
    }
}

struct SessionRecord: Codable, Identifiable {
    var id = UUID()
    var start: Date
    var end: Date
    var kind: SessionKind
    var minutes: Double
    var taskID: UUID?
    var completed: Bool
    var pauses: Int
    var notes: String?                // what you did; completed tasks are added automatically
    var overtimeMinutes: Double?      // legacy (old data only): time past the planned length, already included in `minutes`
    var flower: String?               // "Design|#hex" of the flower grown during this focus session
    var open: Bool?                   // an uninterrupted session: no countdown, it ran until you finished it
}

extension SessionRecord {
    var isOpen: Bool { open == true }
    var label: String { kind == .work ? (isOpen ? "Uninterrupted" : "Focus") : kind == .shortBreak ? "Break" : "Long break" }
}

/// A note in the Notes tab. The first line is its title.
struct Note: Codable, Identifiable, Hashable {
    var id = UUID()
    var body = ""
    var created = Date()
    var modified = Date()
    var pinned = false

    var title: String {
        let t = body.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return t.isEmpty ? "New Note" : t
    }
    var snippet: String {
        let lines = body.split(separator: "\n", omittingEmptySubsequences: true).dropFirst()
        return lines.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "No additional text"
    }
}

/// One coin flip, kept so the journal can mention it. result: "W" work · "R" relax · "E" edge.
struct CoinFlipRecord: Codable, Identifiable {
    var id = UUID()
    var date: Date
    var result: String
}

struct Distraction: Codable, Identifiable {
    var id = UUID()
    var date: Date
    var minutes: Double               // 0 = just a moment
    var note: String
    var duringFocus: Bool
}

struct AppData: Codable {
    var tasks: [TaskItem] = []
    var sessions: [SessionRecord] = []
    var projects: [String] = ["Personal", "Work"]   // legacy: became groups
    var groups: [TaskGroup] = []
    var groupsMigrated = false
    var distractions: [Distraction] = []
    var dayNotes: [String: String] = [:]   // "yyyy-MM-dd" → notes for that day
    var notebook = ""                      // legacy: the old Garden notebook (copied into Notes once)
    var notebookMigrated = false
    var notes: [Note] = []
    var dayMarks: [String: String] = [:]   // "yyyy-MM-dd" → "productive" | "unproductive"
    var dayHours: [String: Double] = [:]   // "yyyy-MM-dd" → hours worked without the timer, entered by hand
    var coinFlips: [CoinFlipRecord] = []
}

extension AppData {
    /// Tolerant decoding: older data files without the newer fields still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tasks = try c.decodeIfPresent([TaskItem].self, forKey: .tasks) ?? []
        sessions = try c.decodeIfPresent([SessionRecord].self, forKey: .sessions) ?? []
        projects = try c.decodeIfPresent([String].self, forKey: .projects) ?? ["Personal", "Work"]
        groups = try c.decodeIfPresent([TaskGroup].self, forKey: .groups) ?? []
        groupsMigrated = try c.decodeIfPresent(Bool.self, forKey: .groupsMigrated) ?? false
        distractions = try c.decodeIfPresent([Distraction].self, forKey: .distractions) ?? []
        dayNotes = try c.decodeIfPresent([String: String].self, forKey: .dayNotes) ?? [:]
        notebook = try c.decodeIfPresent(String.self, forKey: .notebook) ?? ""
        notebookMigrated = try c.decodeIfPresent(Bool.self, forKey: .notebookMigrated) ?? false
        notes = try c.decodeIfPresent([Note].self, forKey: .notes) ?? []
        dayMarks = try c.decodeIfPresent([String: String].self, forKey: .dayMarks) ?? [:]
        dayHours = try c.decodeIfPresent([String: Double].self, forKey: .dayHours) ?? [:]
        coinFlips = try c.decodeIfPresent([CoinFlipRecord].self, forKey: .coinFlips) ?? []
    }
}

struct Preset: Codable, Hashable, Identifiable {
    var id: String { name }
    var name: String
    var work: Double
    var shortBreak: Double
    var longBreak: Double
    var longEvery: Int
}

enum ShortcutAction: String, CaseIterable {
    case startPause = "Start / Pause", skip = "Skip", reset = "Reset", focusMode = "Focus Mode",
         fullScreen = "Full-Screen Timer", newTask = "New Task", timer = "Show Timer",
         tasks = "Show Tasks", calendar = "Show Calendar", stats = "Show Statistics",
         garden = "Show Garden", notes = "Show Notes", distraction = "Log Distraction"
    var defaultKeys: String {
        switch self {
        case .startPause: "cmd+return"
        case .skip: "cmd+shift+right"
        case .reset: "cmd+shift+r"
        case .focusMode: "cmd+shift+d"
        case .fullScreen: "cmd+shift+f"
        case .newTask: "cmd+n"
        case .timer: "cmd+1"
        case .tasks: "cmd+2"
        case .calendar: "cmd+3"
        case .stats: "cmd+4"
        case .garden: "cmd+5"
        case .notes: "cmd+6"
        case .distraction: "cmd+shift+x"
        }
    }
}

/// Every option in the app. Also editable as raw JSON (Settings ▸ Data ▸ Edit settings.json).
/// Missing keys fall back to these defaults, so partial files are fine.
struct Settings: Codable, Equatable {
    // Timer
    var workMinutes = 25.0
    var shortBreakMinutes = 5.0
    var longBreakMinutes = 15.0
    var longBreakEvery = 4
    var autoStartBreaks = false
    var autoStartWork = false
    var dailyGoal = 8
    var quickStartMinutes = [5.0, 15.0, 25.0, 45.0, 60.0]
    var presets = [
        Preset(name: "Classic 25/5", work: 25, shortBreak: 5, longBreak: 15, longEvery: 4),
        Preset(name: "Deep 50/10", work: 50, shortBreak: 10, longBreak: 30, longEvery: 3),
        Preset(name: "Sprint 15/3", work: 15, shortBreak: 3, longBreak: 10, longEvery: 4),
    ]
    // Journal & garden
    var dayStartHour = 4                 // a "day" runs until this hour, so journaling at 1 AM still counts for the day you're finishing
    var fullFruitHours = 6.0             // hours in a day that grow a full-size fruit
    // Accountability
    var maxPausesPerSession = 0          // 0 = unlimited
    var confirmSkipOrReset = true
    // Sounds & alerts
    var soundEnabled = true
    var workEndSound = "Glass"           // system sound name, or a file path
    var breakEndSound = "Hero"
    var reminderSound = "Ping"
    var soundVolume = 1.0
    var soundRepeats = 1
    var tickSound = false
    var tickVolume = 0.15
    var notificationsEnabled = true
    var visualFlash = true
    var flashIntensity = 0.45
    var bounceDock = true
    // Focus
    var focusModeOnStart = false
    var focusHideControls = true
    var ambientSound = "Off"             // Off, White noise, Pink noise, Brown noise, Custom file
    var ambientFile = ""
    var ambientVolume = 0.3
    var ambientOnlyDuringFocus = true
    var blockApps = false
    var appBlockAction = "hide"          // hide | quit
    var blockedApps = ["Messages", "Discord", "Slack"]
    var blockWebsites = false
    var siteBlockMethod = "browser"      // browser: clears blocked tabs in Safari/Chrome-family (no password) · hosts: system-wide, needs admin password
    var blockedSites = ["youtube.com", "twitter.com", "x.com", "reddit.com", "instagram.com"]
    // Appearance
    var theme = "system"                 // system | light | dark
    var workColor = "#E5484D"
    var shortBreakColor = "#30A46C"
    var longBreakColor = "#0090FF"
    var accentColor = "#E5484D"
    var backgroundColor = ""
    var backgroundImagePath = ""
    var backgroundOpacity = 0.3
    var tintBackground = true
    var timerStyle = "ring"              // ring | bar | digits
    var ringWidth = 14.0
    var timerFont = "rounded"            // rounded | monospaced | serif | default
    var timerWeight = "Light"
    var timerScale = 1.0
    var showSeconds = true
    var showSessionDots = true
    var reduceMotion = false
    var uiScale = 1.0
    var showMenuBar = true
    var menuBarShowsTime = true
    var hideDockIcon = false
    // Shortcuts ("cmd+shift+f" style)
    var shortcuts: [String: String] = [:]
    // Tasks & data
    var defaultDueHour = 17
    // Assistant (see Assistant.swift). The API key is in the Keychain, not here.
    var aiModel = "claude-haiku-5-5"
    var aiEffort = "low"                 // low | medium
    var aiQuickCommandsFirst = true      // plain commands run on this Mac, free
    var dragModifier = "none"            // none | shift | option | command | control: hold it to drag tasks and views
    // Calendar events
    var eventColor = "#7BC47F"           // soft green
    var studyColor = "#30A46C"           // the strip on planned study sessions
    var eventOpacity = 0.22              // background strength, so events sit behind focus tasks
    var defaultEventMinutes = 60
    var eventsInToday = true
    var calendarHourHeight = 56.0
    var calendarStartHour = 7
    var focusSidebarTint = true
    var flowerEnabled = true
    var flowerDesign = "Cosmos"          // Cosmos | Daisy | Tulip | Poppy | Random
    var flowerColor = "Lavender"         // preset name, "Random", or "#RRGGBB"
    var flowerStayDuringBreak = true
    var focusSidebarColor = "#FF6B6B"
    var focusSidebarOpacity = 0.16
    var dataFolder = ""                  // empty = ~/Library/Application Support/Pomodoro
    var backupsToKeep = 14
}

enum TaskFilter: Hashable { case today, all, completed, group(UUID), tag(String) }
enum Page: Hashable { case timer, stats, calendar, journal, notes, coin, assistant, tasks(TaskFilter) }
enum TaskSort: String, CaseIterable {
    case manual = "Your order", priority = "Priority", due = "Due date", created = "Created", title = "Title"

    func inOrder(_ a: TaskItem, _ b: TaskItem) -> Bool {
        switch self {
        case .manual:
            if a.order != b.order { return a.order < b.order }
            return a.created < b.created
        case .priority:
            if a.priority != b.priority { return a.priority.rawValue > b.priority.rawValue }
            return (a.dueDate ?? .distantFuture) < (b.dueDate ?? .distantFuture)
        case .due: return (a.dueDate ?? .distantFuture) < (b.dueDate ?? .distantFuture)
        case .created: return a.created > b.created
        case .title: return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        }
    }
}

extension Page {
    /// A stable text form, for remembering side views and for dragging a view out of the sidebar.
    var key: String {
        switch self {
        case .timer: "timer"
        case .stats: "stats"
        case .calendar: "calendar"
        case .journal: "journal"
        case .notes: "notes"
        case .coin: "coin"
        case .assistant: "assistant"
        case .tasks(.today): "today"
        case .tasks(.all): "all"
        case .tasks(.completed): "completed"
        case .tasks(.group(let id)): "group:" + id.uuidString
        case .tasks(.tag(let t)): "tag:" + t
        }
    }

    init?(key: String) {
        switch key {
        case "timer": self = .timer
        case "stats": self = .stats
        case "calendar": self = .calendar
        case "journal": self = .journal
        case "notes": self = .notes
        case "coin": self = .coin
        case "assistant": self = .assistant
        case "today": self = .tasks(.today)
        case "all": self = .tasks(.all)
        case "completed": self = .tasks(.completed)
        default:
            if key.hasPrefix("group:"), let id = UUID(uuidString: String(key.dropFirst(6))) { self = .tasks(.group(id)) }
            else if key.hasPrefix("tag:"), key.count > 4 { self = .tasks(.tag(String(key.dropFirst(4)))) }
            else { return nil }
        }
    }

    func title(_ app: AppState) -> String {
        switch self {
        case .timer: "Timer"
        case .stats: "Statistics"
        case .calendar: "Calendar"
        case .journal: "Garden"
        case .notes: "Notes"
        case .coin: "Coin Flip"
        case .assistant: "Assistant"
        case .tasks(.today): "Today"
        case .tasks(.all): "All Tasks"
        case .tasks(.completed): "Completed"
        case .tasks(.group(let id)): app.group(id)?.name ?? "Group"
        case .tasks(.tag(let t)): "#" + t
        }
    }

    var icon: String {
        switch self {
        case .timer: "timer"
        case .stats: "chart-no-axes-column"
        case .calendar: "calendar"
        case .journal: "sprout"
        case .notes: "notepad-text"
        case .coin: "coins"
        case .assistant: "sparkles"
        case .tasks(.today): "sun"
        case .tasks(.all): "list-todo"
        case .tasks(.completed): "circle-check"
        case .tasks(.group): "folder"
        case .tasks(.tag): "hash"
        }
    }
}

/// What the current drag carries, so drop targets can react before the drop (spring-loading, the side-view zone).
enum DragKind { case task, page, group }

/// Where a dragged task would land in a list: next to `row` (nil = the end of the list), inside `container`.
struct DropSpot: Equatable {
    var container: String
    var row: UUID?
    var after = false
}

struct InSidePaneKey: EnvironmentKey { static let defaultValue = false }
struct InlineControlsKey: EnvironmentKey { static let defaultValue = false }

/// How many controls the page put in its strip (so the main view only makes room for one when there is one).
struct PaneItemCountKey: PreferenceKey {
    static var defaultValue = 0
    static func reduce(value: inout Int, nextValue: () -> Int) { value += nextValue() }
}
extension EnvironmentValues {
    /// The view is shown in a side view next to the main one: it keeps its controls to itself instead of the window toolbar.
    var inSidePane: Bool {
        get { self[InSidePaneKey.self] }
        set { self[InSidePaneKey.self] = newValue }
    }
    /// The main window has no toolbar: pages put their controls in a strip at their own top instead.
    var inlineControls: Bool {
        get { self[InlineControlsKey.self] }
        set { self[InlineControlsKey.self] = newValue }
    }
}

/// Toolbar items from the views inside a side view, collected so the side view can show them in its own header.
struct PaneItemsKey: PreferenceKey {
    static var defaultValue: [AnyView] = []
    static func reduce(value: inout [AnyView], nextValue: () -> [AnyView]) { value += nextValue() }
}

struct PaneToolbar<Items: View>: ViewModifier {
    @Environment(\.inSidePane) private var inSidePane
    @Environment(\.inlineControls) private var inline
    let items: Items
    func body(content: Content) -> some View {
        if inSidePane || inline {
            content
                .preference(key: PaneItemsKey.self, value: [AnyView(items)])
                .preference(key: PaneItemCountKey.self, value: 1)
        } else {
            content.toolbar { items }
        }
    }
}

struct PaneTitle: ViewModifier {
    @Environment(\.inSidePane) private var inSidePane
    @Environment(\.inlineControls) private var inline
    let title: String
    func body(content: Content) -> some View {
        if inSidePane || inline { content } else { content.navigationTitle(title) }
    }
}

extension View {
    /// `.toolbar` for a page: in the window toolbar normally, in the side view's own header when it's a side view.
    func paneToolbar<Items: View>(@ViewBuilder _ items: () -> Items) -> some View { modifier(PaneToolbar(items: items())) }
    func paneTitle(_ title: String) -> some View { modifier(PaneTitle(title: title)) }
}

/// Tracks whether the key you chose to hold for dragging (Settings ▸ Shortcuts) is down.
final class DragGate: ObservableObject {
    static let shared = DragGate()
    @Published private(set) var held = false
    private var monitor: Any?
    private var flag: NSEvent.ModifierFlags = []

    /// Called whenever the setting changes. "none" needs no watching, so nothing redraws while you type.
    func configure(_ setting: String) {
        let f: NSEvent.ModifierFlags = switch setting {
        case "shift": .shift
        case "option": .option
        case "command": .command
        case "control": .control
        default: []
        }
        guard f != flag || (monitor == nil && !f.isEmpty) else { return }
        flag = f
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        held = false
        guard !f.isEmpty else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            guard let self else { return e }
            let down = e.modifierFlags.contains(self.flag)
            if down != self.held { self.held = down }
            return e
        }
    }
}

// MARK: - Helpers

extension Font {
    /// The app's typeface, Familjen Grotesk (bundled, SIL Open Font License), at any weight.
    static func app(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom(AppFont.family, size: size).weight(weight)
    }
}

enum AppFont {
    static let family = "Familjen Grotesk"
    /// Makes the bundled font available to the app (once, at launch).
    static func register() {
        guard let url = Bundle.main.url(forResource: "FamiljenGrotesk", withExtension: "ttf", subdirectory: "Fonts") else { return }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }
    static func ns(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let base = NSFontDescriptor(fontAttributes: [.family: family])
            .addingAttributes([.traits: [NSFontDescriptor.TraitKey.weight: weight]])
        return NSFont(descriptor: base, size: size) ?? .systemFont(ofSize: size, weight: weight)
    }
}

extension Animation {
    /// The app's one motion curve for UI changes: quick, and settles without bouncing.
    static let ui = Animation.spring(response: 0.28, dampingFraction: 0.9)
}

/// Interface icons are Lucide (lucide.dev, ISC license, see icons/LICENSE), bundled as SVGs in the app's Resources/Icons.
/// They draw as template images, so they take the color of the text around them.
enum Lucide {
    private static var cache: [String: NSImage] = [:]

    static func image(_ name: String, size: CGFloat) -> NSImage? {
        let pt = (size * 2).rounded() / 2
        let key = "\(name)@\(pt)"
        if let hit = cache[key] { return hit }
        guard let url = Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "Icons"),
              let img = NSImage(contentsOf: url) else { return nil }
        img.size = NSSize(width: pt, height: pt)
        img.isTemplate = true
        cache[key] = img
        return img
    }
}

extension Image {
    /// A Lucide icon, `size` points square before the interface scale is applied.
    static func lucide(_ name: String, size: CGFloat = 14) -> Image {
        guard let img = Lucide.image(name, size: size * AppState.shared.settings.uiScale) else {
            return Image(systemName: "questionmark.square.dashed")
        }
        return Image(nsImage: img).renderingMode(.template)
    }
}

extension Label where Title == Text, Icon == Image {
    init<S: StringProtocol>(_ title: S, lucide name: String, size: CGFloat = 14) {
        self.init { Text(title) } icon: { Image.lucide(name, size: size) }
    }
}

extension Notification.Name {
    /// Editors that hold unsaved keystrokes write them to the app state when this is posted (e.g. before quitting).
    static let flushEdits = Notification.Name("pomodoro.flushEdits")
}

extension Color {
    init(hex: String) {
        let s = hex.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        if s.count == 6 {
            self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
        } else { self = .gray }
    }
    var hex: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .gray
        return String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}

func hexBinding(_ b: Binding<String>) -> Binding<Color> {
    Binding(get: { Color(hex: b.wrappedValue) }, set: { b.wrappedValue = $0.hex })
}

func fmtClock(_ t: TimeInterval, seconds: Bool) -> String {
    if !seconds { return "\(Int(ceil(t / 60))) min" }
    let s = Int(ceil(t)), h = s / 3600, m = (s % 3600) / 60, sec = s % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
}

func fmtMinutes(_ m: Double) -> String {
    let mi = Int(m.rounded())
    return mi >= 60 ? "\(mi / 60)h \(mi % 60)m" : "\(mi)m"
}

/// "45m", "1h", "1h30", "90" → minutes
func parseDuration(_ raw: String) -> Int? {
    let s = raw.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "min", with: "m")
    if let n = Int(s.hasSuffix("m") ? String(s.dropLast()) : s) { return n > 0 ? n : nil }
    let parts = s.split(separator: "h", omittingEmptySubsequences: false)
    guard parts.count == 2, let h = Int(parts[0]) else { return nil }
    let m = parts[1].isEmpty ? 0 : Int(parts[1].replacingOccurrences(of: "m", with: "")) ?? -1
    return m >= 0 && h * 60 + m > 0 ? h * 60 + m : nil
}

func fmtDuration(_ m: Int) -> String { m >= 60 ? (m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h \(m % 60)m") : "\(m)m" }

/// "7:30 AM", "7:30am", "7pm", "19:30", "730p", "noon" → (hour, minute)
func parseTime(_ raw: String) -> (Int, Int)? {
    var s = raw.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ".", with: ":")
    let words = ["noon": (12, 0), "midnight": (0, 0), "morning": (9, 0), "afternoon": (14, 0),
                 "evening": (18, 0), "tonight": (20, 0), "eod": (17, 0)]
    if let w = words[s] { return w }
    var pm: Bool?
    for (suffix, isPM) in [("am", false), ("pm", true), ("a", false), ("p", true)] where s.hasSuffix(suffix) {
        pm = isPM
        s.removeLast(suffix.count)
        break
    }
    var h: Int, m = 0
    let parts = s.split(separator: ":", omittingEmptySubsequences: false)
    if parts.count == 2, let a = Int(parts[0]), let b = Int(parts[1]) { h = a; m = b }
    else if parts.count == 1, let n = Int(parts[0]), !parts[0].isEmpty { if parts[0].count >= 3 { h = n / 100; m = n % 100 } else { h = n } }
    else { return nil }
    guard (0...23).contains(h), (0...59).contains(m) else { return nil }
    if let pm {
        guard (1...12).contains(h) else { return nil }
        if pm && h < 12 { h += 12 }
        if !pm && h == 12 { h = 0 }
    }
    return (h, m)
}

/// "today", "tomorrow" (and typos like "tommorw"), "fri", "next monday", "in 3 days", "+2", "3d", "2w", "9/30", "Oct 3" → start of that day
func parseDay(_ raw: String, now: Date = Date()) -> Date? {
    let cal = Calendar.current
    let today = cal.startOfDay(for: now)
    var s = raw.lowercased().trimmingCharacters(in: .whitespaces)
    guard !s.isEmpty else { return nil }
    func add(_ d: Int) -> Date { cal.date(byAdding: .day, value: d, to: today)! }
    if ["today", "tod", "tdy", "now", "tonight"].contains(s) { return today }
    if s.hasPrefix("tom") || s.hasPrefix("tmr") || s.hasPrefix("tmw") || s == "tm" { return add(1) }
    if s.hasPrefix("yest") { return add(-1) }
    if s == "next week" { return add(7) }
    if s == "weekend" || s == "this weekend" { s = "sat" }
    for p in ["next ", "this ", "on "] where s.hasPrefix(p) { s.removeFirst(p.count) }
    let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    if s.count >= 2, let idx = names.firstIndex(where: { $0.hasPrefix(s) || (s.count > 3 && s.hasPrefix(String($0.prefix(3)))) }) {
        let cur = cal.component(.weekday, from: today) - 1
        var diff = (idx - cur + 7) % 7
        if diff == 0 { diff = 7 }
        return add(diff)
    }
    // relative: "in 3 days", "3 days", "+3", "3d", "2w", "in 2 weeks"
    let rel = s.replacingOccurrences(of: "in ", with: "").replacingOccurrences(of: " ", with: "")
    let digits = rel.prefix { $0.isNumber || $0 == "+" }
    if let n = Int(digits.replacingOccurrences(of: "+", with: "")), !digits.isEmpty {
        let unit = rel.dropFirst(digits.count)
        if unit.isEmpty || unit == "d" || unit.hasPrefix("day") { return add(n) }
        if unit == "w" || unit.hasPrefix("week") { return add(7 * n) }
        if unit.hasPrefix("month") { return cal.date(byAdding: .month, value: n, to: today) }
    }
    // numeric M/D or M/D/Y
    let nums = s.split(whereSeparator: { $0 == "/" || $0 == "-" }).compactMap { Int($0) }
    if nums.count >= 2, s.contains("/") {
        var c = DateComponents(year: cal.component(.year, from: today), month: nums[0], day: nums[1])
        if nums.count >= 3 { c.year = nums[2] < 100 ? 2000 + nums[2] : nums[2] }
        if let d = cal.date(from: c) {
            if nums.count < 3 && d < today { return cal.date(byAdding: .year, value: 1, to: d) }
            return d
        }
    }
    // fall back to macOS's own natural-language date reader ("Oct 3", "3 October", "next Friday")
    if let det = dateDetector,
       let m = det.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)), let d = m.date {
        return cal.startOfDay(for: d)
    }
    return nil
}

/// macOS's natural-language date reader, made once (creating it is slow).
let dateDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)

/// Combines the time and date fields. Returns nil date when both are empty; ok=false when something can't be read.
func parseDue(time: String, day: String, baseDay: Date?, defaultHour: Int) -> (date: Date?, ok: Bool) {
    let t = time.trimmingCharacters(in: .whitespaces), d = day.trimmingCharacters(in: .whitespaces)
    let hm = t.isEmpty ? nil : parseTime(t)
    let dd = d.isEmpty ? nil : parseDay(d)
    if (!t.isEmpty && hm == nil) || (!d.isEmpty && dd == nil) { return (nil, false) }
    if hm == nil && dd == nil && baseDay == nil { return (nil, true) }
    let dayDate = dd ?? baseDay ?? Calendar.current.startOfDay(for: Date())
    let (h, m) = hm ?? (defaultHour, 0)
    return (Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: dayDate), true)
}

func fmtDue(_ d: Date) -> String {
    let cal = Calendar.current
    let time = d.formatted(date: .omitted, time: .shortened)
    if cal.isDateInToday(d) { return "Today \(time)" }
    if cal.isDateInTomorrow(d) { return "Tomorrow \(time)" }
    if cal.isDateInYesterday(d) { return "Yesterday \(time)" }
    let days = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: d)).day ?? 99
    if (0..<7).contains(days) { return d.formatted(.dateTime.weekday(.abbreviated)) + " \(time)" }
    return d.formatted(.dateTime.month(.abbreviated).day()) + " \(time)"
}

func parseShortcut(_ s: String) -> KeyboardShortcut? {
    let parts = s.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
    guard let key = parts.last, !key.isEmpty else { return nil }
    var mods: EventModifiers = []
    for p in parts.dropLast() {
        switch p {
        case "cmd", "command": mods.insert(.command)
        case "shift": mods.insert(.shift)
        case "opt", "option", "alt": mods.insert(.option)
        case "ctrl", "control": mods.insert(.control)
        default: break
        }
    }
    let k: KeyEquivalent
    switch key {
    case "return", "enter": k = .return
    case "space": k = .space
    case "left": k = .leftArrow
    case "right": k = .rightArrow
    case "up": k = .upArrow
    case "down": k = .downArrow
    case "esc", "escape": k = .escape
    case "delete": k = .delete
    case "tab": k = .tab
    default:
        guard key.count == 1, let c = key.first else { return nil }
        k = KeyEquivalent(c)
    }
    return KeyboardShortcut(k, modifiers: mods)
}

func confirm(_ message: String, info: String = "") -> Bool {
    let a = NSAlert()
    a.messageText = message
    a.informativeText = info
    a.addButton(withTitle: "OK")
    a.addButton(withTitle: "Cancel")
    return a.runModal() == .alertFirstButtonReturn
}

func showAlert(_ message: String, info: String = "") {
    let a = NSAlert()
    a.messageText = message
    a.informativeText = info
    a.runModal()
}

func chooseFile(_ types: [UTType]) -> String? {
    let p = NSOpenPanel()
    p.allowedContentTypes = types
    return p.runModal() == .OK ? p.url?.path : nil
}

let systemSounds: [String] = ((try? FileManager.default.contentsOfDirectory(atPath: "/System/Library/Sounds")) ?? [])
    .map { ($0 as NSString).deletingPathExtension }.sorted()

// MARK: - Ambient sound (generated noise, no files needed)

final class Ambient {
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayer?
    private var current = ""

    func play(_ kind: String, file: String, volume: Float) {
        if kind + file == current { setVolume(volume); return }
        stop()
        current = kind + file
        if kind == "Custom file" {
            guard !file.isEmpty,
                  let p = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: (file as NSString).expandingTildeInPath)) else { return }
            p.numberOfLoops = -1
            p.volume = volume
            p.play()
            player = p
            return
        }
        let engine = AVAudioEngine()
        let sr = engine.outputNode.outputFormat(forBus: 0).sampleRate
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sr > 0 ? sr : 44100, channels: 1) else { return }
        var b0: Float = 0, b1: Float = 0, b2: Float = 0, brown: Float = 0
        let pink = kind == "Pink noise", isBrown = kind == "Brown noise"
        let node = AVAudioSourceNode(format: fmt) { _, _, frames, abl -> OSStatus in
            let bufs = UnsafeMutableAudioBufferListPointer(abl)
            for f in 0..<Int(frames) {
                let w = Float.random(in: -1...1)
                var v: Float
                if pink {
                    b0 = 0.99765 * b0 + w * 0.0990460
                    b1 = 0.96300 * b1 + w * 0.2965164
                    b2 = 0.57000 * b2 + w * 1.0526913
                    v = (b0 + b1 + b2 + w * 0.1848) * 0.06
                } else if isBrown {
                    brown = (brown + 0.02 * w) / 1.02
                    v = brown * 3.5
                } else {
                    v = w * 0.25
                }
                for b in bufs { b.mData?.assumingMemoryBound(to: Float.self)[f] = v }
            }
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: fmt)
        engine.mainMixerNode.outputVolume = volume
        do { try engine.start(); self.engine = engine } catch { current = "" }
    }

    func setVolume(_ v: Float) { engine?.mainMixerNode.outputVolume = v; player?.volume = v }
    func stop() { engine?.stop(); engine = nil; player?.stop(); player = nil; current = "" }
}

// MARK: - App state

/// Only the per-second countdown lives here, so a ticking timer redraws the timer views and nothing else.
final class Clock: ObservableObject {
    @Published var remaining: TimeInterval = 25 * 60
    @Published var total: TimeInterval = 25 * 60
}

/// The few values the menu bar menus depend on, so menus aren't rebuilt on every change.
final class MenuModel: ObservableObject {
    @Published var running = false
    @Published var shortcuts: [String: String] = [:]
    @Published var quickStart: [Double] = []
    @Published var presets: [Preset] = []
}

final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var settings: Settings {
        didSet { if settings != oldValue { scheduleSettingsSave(); settingsChanged(from: oldValue) } }
    }
    @Published var data: AppData { didSet { summaryCache = nil; scheduleSave() } }

    @Published var kind: SessionKind = .work
    let clock = Clock()
    let menu = MenuModel()
    var remaining: TimeInterval {
        get { clock.remaining }
        set { if clock.remaining != newValue { clock.remaining = newValue } }
    }
    var total: TimeInterval {
        get { clock.total }
        set { if clock.total != newValue { clock.total = newValue } }
    }
    @Published var running = false { didSet { if menu.running != running { menu.running = running } } }
    @Published private(set) var sessionStart: Date?
    /// The session in progress is an uninterrupted one: no countdown, it counts up until you finish it.
    @Published var openEnded = false
    /// The current journal day (rolls over at settings.dayStartHour, not midnight). Kept fresh by a timer.
    @Published var today = Date()
    @Published var currentFlower = ""   // flower growing in this focus session
    @Published var lastBloom: String?  // flower from the last finished focus session, shown in bloom during the break
    @Published var liveNotes = ""      // notes for the session in progress; saved onto its record when it ends
    @Published var showDistractionSheet = false
    /// Set from Settings: the Coin Flip page flips straight onto the edge as soon as it's showing.
    @Published var pendingEdgeFlip = false
    /// A day the Garden should scroll to (set from the Statistics garden).
    @Published var gardenFocusDay: Date?

    func openGarden(on day: Date) {
        gardenFocusDay = Calendar.current.startOfDay(for: day)
        page = .journal
    }
    @Published var cycleCount = 0
    @Published var activeTaskID: UUID?
    @Published var focusMode = false
    @Published var page: Page? = .journal {
        didSet {
            // Opening a view that's already a side view swaps the two, so nothing is shown twice.
            guard let new = page, new != oldValue, let i = sidePanes.firstIndex(of: new) else { return }
            if let old = oldValue { sidePanes[i] = old } else { sidePanes.remove(at: i) }
        }
    }
    /// Views shown side by side to the right of the main one.
    @Published var sidePanes: [Page] = [] {
        didSet { if sidePanes != oldValue { UserDefaults.standard.set(sidePanes.map(\.key), forKey: "sidePanes") } }
    }
    /// True while a view is being dragged out of the sidebar: shows the "open side by side" drop zone.
    @Published var showPaneDropZone = false
    /// Set when a drag starts. Not published: nothing needs to redraw for it.
    var dragKind: DragKind?
    /// Tasks picked with shift-click, in the order picked. Dragging one of them moves them all.
    @Published var selectedTasks: [UUID] = []
    /// The one bubble shown open on All Tasks ("ungrouped" for No group, "" for none).
    @Published var expandedBubble = UserDefaults.standard.string(forKey: "expandedBubble") ?? "" {
        didSet { UserDefaults.standard.set(expandedBubble, forKey: "expandedBubble") }
    }
    private var springWork: DispatchWorkItem?
    private var undoDepth = 0
    @Published var newTaskFocus = 0
    @Published var newNoteTrigger = 0
    @Published var backgroundImage: NSImage?

    private var endDate: Date?
    private var settingsSaveWork: DispatchWorkItem?
    private var pauses = 0
    private var ticker: Timer?
    private var reminderTimer: Timer?
    private var saveWork: DispatchWorkItem?
    private var sitesBlocked = false
    private let ambient = Ambient()
    private var flashWindows: [NSWindow] = []
    private var sounds: [NSSound] = []
    private var lastDataSync = Date()
    private var lastSettingsSync = Date()

    static let supportDir: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Pomodoro")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static var settingsURL: URL { supportDir.appendingPathComponent("settings.json") }
    var dataDir: URL {
        settings.dataFolder.isEmpty ? Self.supportDir
            : URL(fileURLWithPath: (settings.dataFolder as NSString).expandingTildeInPath)
    }
    var dataURL: URL { dataDir.appendingPathComponent("pomodoro-data.json") }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    init() {
        settings = Self.loadSettings()
        data = AppData()
        data = loadData(from: dataURL) ?? AppData()
        today = journalDay()
        migrateNotebook()
        migrateGroups()
        sidePanes = (UserDefaults.standard.stringArray(forKey: "sidePanes") ?? []).compactMap(Page.init(key:)).filter(paneExists)
        DragGate.shared.configure(settings.dragModifier)
        remaining = duration(.work)
        total = remaining
        saveSettings()   // keeps settings.json complete: new options appear, retired ones drop out
        syncMenu()
        loadBackgroundImage()
        reminderTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            self?.checkReminders()
            self?.refreshToday()
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            self?.appActivated(n)
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reloadIfChangedOnDisk()
            self?.refreshToday()
        }
        backupIfNeeded()
    }

    // MARK: Persistence

    static func loadSettings() -> Settings {
        let def = Settings()
        guard let raw = try? Data(contentsOf: settingsURL),
              let user = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              var base = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(def)) as? [String: Any] else { return def }
        for (k, v) in user { base[k] = v }
        guard let merged = try? JSONSerialization.data(withJSONObject: base) else { return def }
        return (try? JSONDecoder().decode(Settings.self, from: merged)) ?? def
    }

    private func scheduleSettingsSave() {
        settingsSaveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.saveSettings() }
        settingsSaveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    func syncMenu() {
        UserDefaults.standard.set(settings.showMenuBar, forKey: "showMenuBar")
        if menu.shortcuts != settings.shortcuts { menu.shortcuts = settings.shortcuts }
        if menu.quickStart != settings.quickStartMinutes { menu.quickStart = settings.quickStartMinutes }
        if menu.presets != settings.presets { menu.presets = settings.presets }
    }

    func saveSettings() {
        settingsSaveWork?.cancel()
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? e.encode(settings).write(to: Self.settingsURL, options: .atomic)
        lastSettingsSync = Date()
    }

    func loadData(from url: URL) -> AppData? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        do {
            return try Self.decoder.decode(AppData.self, from: d)
        } catch {
            // Never silently overwrite a file we couldn't read: set it aside first.
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd-HHmmss"
            let keep = url.deletingLastPathComponent().appendingPathComponent("unreadable-\(f.string(from: Date()))-\(url.lastPathComponent)")
            try? FileManager.default.copyItem(at: url, to: keep)
            DispatchQueue.main.async {
                showAlert("Couldn't read your saved data", info: "A copy was kept at \(keep.path). Daily backups are in the backups folder.")
            }
            return nil
        }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.saveData() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    private let saveQueue = DispatchQueue(label: "pomodoro.save", qos: .utility)

    /// Encodes now and writes the file in the background, so saving never stalls a click or a keystroke.
    /// `wait` blocks until it's on disk (used when quitting).
    func saveData(wait: Bool = false) {
        let dir = dataDir, url = dataURL
        let bytes: Data
        do { bytes = try Self.encoder.encode(data) } catch {
            showAlert("Could not save your data", info: error.localizedDescription)
            return
        }
        lastDataSync = Date()
        let write = {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try bytes.write(to: url, options: .atomic)
            } catch {
                DispatchQueue.main.async { showAlert("Could not save your data", info: error.localizedDescription) }
            }
        }
        if wait { saveQueue.sync(execute: write) } else { saveQueue.async(execute: write) }
    }

    /// Picks up edits made elsewhere: another Mac syncing the data folder, or a hand-edited settings.json.
    private func reloadIfChangedOnDisk() {
        func mod(_ u: URL) -> Date? { (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date }
        if let m = mod(dataURL), m > lastDataSync.addingTimeInterval(1), let d = loadData(from: dataURL) {
            data = d
            lastDataSync = Date()
        }
        if let m = mod(Self.settingsURL), m > lastSettingsSync.addingTimeInterval(1) {
            settings = Self.loadSettings()
            lastSettingsSync = Date()
        }
    }

    private func backupIfNeeded() {
        guard settings.backupsToKeep > 0 else { return }
        let dir = dataDir.appendingPathComponent("backups")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let file = dir.appendingPathComponent("backup-\(f.string(from: Date())).json")
        if !FileManager.default.fileExists(atPath: file.path) {
            try? Self.encoder.encode(data).write(to: file)
        }
        let all = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("backup-") }.sorted()
        for old in all.dropLast(settings.backupsToKeep) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(old)) }
    }

    private func settingsChanged(from old: Settings) {
        syncMenu()
        if old.dragModifier != settings.dragModifier { DragGate.shared.configure(settings.dragModifier) }
        if !running && sessionStart == nil && duration(kind) != total { setKind(kind) }
        if old.theme != settings.theme || old.hideDockIcon != settings.hideDockIcon { applyAppearance() }
        if sitesBlocked && (!settings.blockWebsites || settings.siteBlockMethod != "hosts") && setSites(blocked: false) { sitesBlocked = false }
        if old.backgroundImagePath != settings.backgroundImagePath { loadBackgroundImage() }
        if old.dayStartHour != settings.dayStartHour { summaryCache = nil; refreshToday() }
        if old.dataFolder != settings.dataFolder {
            if let existing = loadData(from: dataURL) { data = existing } else { saveData() }
        }
        updateAmbient()
    }

    func applyAppearance() {
        switch settings.theme {
        case "light": NSApp?.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp?.appearance = NSAppearance(named: .darkAqua)
        default: NSApp?.appearance = nil
        }
        let policy: NSApplication.ActivationPolicy = settings.hideDockIcon ? .accessory : .regular
        if NSApp?.activationPolicy() != policy { NSApp?.setActivationPolicy(policy) }
    }

    private func loadBackgroundImage() {
        let p = (settings.backgroundImagePath as NSString).expandingTildeInPath
        backgroundImage = p.isEmpty ? nil : NSImage(contentsOfFile: p)
    }

    var focusActive: Bool { kind == .work && sessionStart != nil }

    /// Animation for UI changes, or none when Reduce Motion is on.
    var motion: Animation? { settings.reduceMotion ? nil : .ui }

    // MARK: Timer

    func duration(_ k: SessionKind) -> TimeInterval {
        switch k {
        case .work: settings.workMinutes * 60
        case .shortBreak: settings.shortBreakMinutes * 60
        case .longBreak: settings.longBreakMinutes * 60
        }
    }

    func color(for k: SessionKind) -> Color {
        switch k {
        case .work: Color(hex: settings.workColor)
        case .shortBreak: Color(hex: settings.shortBreakColor)
        case .longBreak: Color(hex: settings.longBreakColor)
        }
    }
    var sessionColor: Color { color(for: kind) }
    /// Countdown sessions fill the ring once; an uninterrupted session laps it every hour.
    var progress: Double {
        if openEnded { return (-remaining).truncatingRemainder(dividingBy: 3600) / 3600 }
        return total > 0 ? min(1, max(0, 1 - remaining / total)) : 0
    }
    var timeString: String { displayTime(seconds: settings.showSeconds) }
    /// Counts down — or, in an uninterrupted session, counts up.
    func displayTime(seconds: Bool) -> String {
        if openEnded {
            let e = Int(max(0, -remaining))
            if !seconds { return "\(e / 60) min" }
            return e >= 3600 ? String(format: "%d:%02d:%02d", e / 3600, (e % 3600) / 60, e % 60) : String(format: "%02d:%02d", e / 60, e % 60)
        }
        return fmtClock(max(0, remaining), seconds: seconds)
    }
    var isIdle: Bool { !running && sessionStart == nil }
    var activeTask: TaskItem? { data.tasks.first { $0.id == activeTaskID } }

    var menuBarIcon: String { kind == .work ? "timer" : "coffee" }
    var menuBarTime: String? { settings.menuBarShowsTime && !isIdle ? displayTime(seconds: true) : nil }

    var accessibilityTimerLabel: String {
        let s = Int(ceil(abs(remaining)))
        if openEnded { return "Uninterrupted session, \(s / 60) minutes \(s % 60) seconds so far, \(running ? "running" : "paused")" }
        return "\(kind.title), \(s / 60) minutes \(s % 60) seconds remaining, \(running ? "running" : "paused")"
    }

    func setKind(_ k: SessionKind) {
        if kind != k { kind = k }
        if openEnded { openEnded = false }
        remaining = duration(k)
        total = remaining
    }

    func toggle() { running ? pause() : start() }

    func unblockSitesNow() {
        if setSites(blocked: false) { sitesBlocked = false }
    }

    /// Website blocking needs the admin password. Returns false if it was cancelled, so focus doesn't start.
    private func focusAllowed() -> Bool {
        guard settings.blockWebsites, settings.siteBlockMethod == "hosts", !sitesBlocked else { return true }
        sitesBlocked = setSites(blocked: true)
        return sitesBlocked
    }

    func start() {
        guard !running else { return }
        if kind == .work && !focusAllowed() { return }
        if sessionStart == nil {
            sessionStart = Date()
            pauses = 0
            if kind == .work {
                let designs = FlowerDesign.allCases.map(\.rawValue)
                let d = settings.flowerDesign == "Random" ? designs.randomElement()! : settings.flowerDesign
                currentFlower = d + "|" + FlowerPalette.hex(for: settings.flowerColor)
                lastBloom = nil
            }
        }
        endDate = Date().addingTimeInterval(remaining)
        running = true
        ticker?.invalidate()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        ticker = t
        if kind == .work { focusBegan() }
        updateAmbient()
    }

    func pause() {
        guard running, let e = endDate else { return }
        if kind == .work && settings.maxPausesPerSession > 0 && pauses >= settings.maxPausesPerSession {
            showAlert("Pause limit reached",
                      info: "You allowed yourself \(settings.maxPausesPerSession) pause(s) per focus session. Stay with it — or skip/reset the session.")
            return
        }
        remaining = openEnded ? min(0, e.timeIntervalSinceNow) : max(0, e.timeIntervalSinceNow)
        running = false
        ticker?.invalidate()
        if kind == .work { pauses += 1 }
        updateAmbient()
    }

    private func tick() {
        guard let e = endDate else { return }
        let raw = e.timeIntervalSinceNow
        let r = openEnded ? min(0, raw) : max(0, raw)
        if Int(ceil(r)) != Int(ceil(remaining)) {   // only publish when the visible second changes
            remaining = r
            if settings.tickSound && kind == .work && (r > 0 || openEnded) { playSound("Tink", volume: settings.tickVolume) }
        }
        if !openEnded && r <= 0 { complete() }
    }

    /// An uninterrupted session: no pomodoro, no countdown. It counts up until you press Finish.
    func startOpenSession() {
        guard focusAllowed() else { return }
        if !isIdle { endSession(completed: false) }
        if kind != .work { kind = .work }
        openEnded = true
        remaining = 0
        total = 0
        start()
    }

    /// Ends an uninterrupted session and logs it. Nothing starts afterwards — it isn't part of a pomodoro cycle.
    func finishOpenSession() {
        guard openEnded, sessionStart != nil else { return }
        endSession(completed: true)
        setKind(.work)
        updateAmbient()
    }

    private func complete() {
        let finished = kind
        remaining = 0
        endSession(completed: true)
        alertEnd(finished)
        advance(auto: true)
    }

    private func endSession(completed: Bool) {
        if running, let e = endDate { remaining = openEnded ? min(0, e.timeIntervalSinceNow) : max(0, e.timeIntervalSinceNow) }
        ticker?.invalidate()
        running = false
        let focused = total - remaining          // an uninterrupted session has total 0 and a negative remaining
        if let start = sessionStart, completed || focused >= 30 {
            data.sessions.append(SessionRecord(start: start, end: Date(), kind: kind, minutes: focused / 60,
                                               taskID: kind == .work ? activeTaskID : nil, completed: completed, pauses: pauses,
                                               notes: liveNotes.isEmpty ? nil : liveNotes,
                                               flower: kind == .work ? currentFlower : nil,
                                               open: openEnded ? true : nil))
        }
        liveNotes = ""
        if kind == .work { lastBloom = completed ? currentFlower : nil }
        if completed && kind == .work && !openEnded {   // only real pomodoros move the cycle and the task's 🍅 count
            cycleCount += 1
            if let id = activeTaskID, let i = data.tasks.firstIndex(where: { $0.id == id }) { data.tasks[i].completedPomodoros += 1 }
        }
        sessionStart = nil
        pauses = 0
        endDate = nil
    }

    private func advance(auto: Bool) {
        let wasWork = kind == .work
        let next: SessionKind
        if wasWork {
            next = cycleCount > 0 && cycleCount % max(1, settings.longBreakEvery) == 0 ? .longBreak : .shortBreak
        } else {
            if kind == .longBreak { cycleCount = 0 }
            next = .work
        }
        setKind(next)
        if auto && (next == .work ? settings.autoStartWork : settings.autoStartBreaks) { start() } else { updateAmbient() }
    }

    func skip() {
        if openEnded { finishOpenSession(); return }
        if kind == .work && sessionStart != nil && settings.confirmSkipOrReset
            && !confirm("Skip this focus session?", info: "It won't count as a completed pomodoro.") { return }
        endSession(completed: false)
        advance(auto: true)
    }

    func reset() {
        if kind == .work && sessionStart != nil && settings.confirmSkipOrReset
            && !confirm("Reset this focus session?", info: "Progress so far is logged as an unfinished session.") { return }
        endSession(completed: false)
        setKind(kind)
        updateAmbient()
    }

    func quickStart(_ minutes: Double) {
        guard focusAllowed() else { return }
        if !isIdle { endSession(completed: false) }
        if kind != .work { kind = .work }
        if openEnded { openEnded = false }
        remaining = minutes * 60
        total = remaining
        start()
    }

    func startTask(_ id: UUID) {
        activeTaskID = id
        if isIdle && kind != .work { setKind(.work) }
        if !running { start() }
    }

    func apply(_ p: Preset) {
        settings.workMinutes = p.work
        settings.shortBreakMinutes = p.shortBreak
        settings.longBreakMinutes = p.longBreak
        settings.longBreakEvery = p.longEvery
    }

    func toggleFullScreenTimer() {
        focusMode = true
        DispatchQueue.main.async { (NSApp.keyWindow ?? NSApp.mainWindow)?.toggleFullScreen(nil) }
    }

    func exitFocusMode() {
        if let w = NSApp.keyWindow ?? NSApp.mainWindow, w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
        focusMode = false
    }

    // MARK: Alerts

    func playSound(_ name: String, volume: Double? = nil) {
        let s: NSSound? = name.contains("/")
            ? NSSound(contentsOfFile: (name as NSString).expandingTildeInPath, byReference: true)
            : NSSound(named: NSSound.Name(name))
        guard let s else { return }
        s.volume = Float(volume ?? settings.soundVolume)
        s.play()
        sounds.append(s)
        if sounds.count > 8 { sounds.removeFirst() }
    }

    func notify(_ title: String, _ body: String) {
        guard settings.notificationsEnabled else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    private func alertEnd(_ finished: SessionKind) {
        if settings.soundEnabled {
            let name = finished == .work ? settings.workEndSound : settings.breakEndSound
            for i in 0..<max(1, settings.soundRepeats) {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 1.2) { self.playSound(name) }
            }
        }
        if finished == .work {
            notify("Focus session complete", activeTask.map { "\($0.title) — time for a break." } ?? "Time for a break.")
        } else {
            notify("Break's over", "Ready to focus?")
        }
        if settings.visualFlash { flash(NSColor(color(for: finished))) }
        if settings.bounceDock { NSApp.requestUserAttention(.informationalRequest) }
    }

    /// Sound-free visual alert: a colored wash over every screen that fades out.
    func flash(_ color: NSColor) {
        for screen in NSScreen.screens {
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = color.withAlphaComponent(settings.flashIntensity)
            w.level = .screenSaver
            w.ignoresMouseEvents = true
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.orderFrontRegardless()
            flashWindows.append(w)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 1.6
                w.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                w.orderOut(nil)
                self?.flashWindows.removeAll { $0 === w }
            })
        }
    }

    private func checkReminders() {
        let now = Date()
        for i in data.tasks.indices {
            guard !data.tasks[i].done, !data.tasks[i].reminderFired, let r = data.tasks[i].reminder, r <= now else { continue }
            data.tasks[i].reminderFired = true
            notify("Reminder", data.tasks[i].title)
            if settings.soundEnabled { playSound(settings.reminderSound) }
            if settings.visualFlash { flash(NSColor(Color(hex: settings.accentColor))) }
        }
    }

    // MARK: Focus features

    private func focusBegan() {
        if settings.blockWebsites && settings.siteBlockMethod == "browser" { startBrowserWatch() }
        if settings.blockApps {
            for app in NSWorkspace.shared.runningApplications where isBlocked(app) { block(app) }
        }
        if settings.focusModeOnStart { focusMode = true }
    }

    func shutdown() {
        NotificationCenter.default.post(name: .flushEdits, object: nil)   // keystrokes still waiting in an editor
        saveWork?.cancel()
        saveData(wait: true)
        saveSettings()
        if sitesBlocked { setSites(blocked: false) }
    }

    private func isBlocked(_ app: NSRunningApplication) -> Bool {
        guard let name = app.localizedName else { return false }
        return settings.blockedApps.contains { $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(name) == .orderedSame }
    }

    private func block(_ app: NSRunningApplication) {
        if settings.appBlockAction == "quit" { app.terminate() } else { app.hide() }
    }

    private func appActivated(_ n: Notification) {
        guard settings.blockApps, running, kind == .work,
              let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, isBlocked(app) else { return }
        block(app)
        notify("Stay focused", "\(app.localizedName ?? "That app") is blocked during focus sessions.")
    }

    /// Adds/removes marked lines in /etc/hosts. macOS asks for your admin password each time.
    /// Hosts-file blocks stay on through breaks (so there's no password prompt at every transition);
    /// they're lifted when you quit, turn blocking off, or press “Unblock all sites now”.
    @discardableResult func setSites(blocked: Bool) -> Bool {
        let marker = "# pomodoro-app-block"
        var script = "sed -i '' '/\(marker)/d' /etc/hosts\n"
        if blocked {
            for h in blockedDomains {
                for host in [h, "www." + h] {
                    script += "echo '0.0.0.0 \(host) \(marker)' >> /etc/hosts\necho ':: \(host) \(marker)' >> /etc/hosts\n"
                }
            }
        }
        script += "dscacheutil -flushcache; killall -HUP mDNSResponder 2>/dev/null; true\n"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pomodoro-hosts.sh")
        guard (try? script.write(to: url, atomically: true, encoding: .utf8)) != nil else { return false }
        var err: NSDictionary?
        NSAppleScript(source: "do shell script \"/bin/sh '\(url.path)'\" with administrator privileges")?.executeAndReturnError(&err)
        return err == nil
    }

    // MARK: Browser tab blocking (no password)

    /// Browsers that can report and change their active tab via AppleScript.
    static let browserScripts: [String: (get: String, set: String)] = {
        let chromium = (get: "if (count of windows) is 0 then return \"\"\nreturn URL of active tab of front window",
                        set: "set URL of active tab of front window to \"about:blank\"")
        let safari = (get: "if (count of windows) is 0 then return \"\"\nreturn URL of current tab of front window",
                      set: "set URL of current tab of front window to \"about:blank\"")
        var m: [String: (get: String, set: String)] = ["com.apple.Safari": safari, "com.apple.SafariTechnologyPreview": safari]
        for id in ["com.google.Chrome", "com.google.Chrome.canary", "com.brave.Browser", "com.microsoft.edgemac",
                   "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "org.chromium.Chromium"] { m[id] = chromium }
        return m
    }()
    private var browserTimer: Timer?
    private let browserQueue = DispatchQueue(label: "pomodoro.browser-watch")

    private func startBrowserWatch() {
        guard browserTimer == nil else { return }
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.checkBrowser() }
        RunLoop.main.add(t, forMode: .common)
        browserTimer = t
    }

    private func checkBrowser() {
        guard settings.blockWebsites, settings.siteBlockMethod == "browser", focusActive else {
            browserTimer?.invalidate(); browserTimer = nil; return
        }
        guard running, let front = NSWorkspace.shared.frontmostApplication, let id = front.bundleIdentifier,
              let script = Self.browserScripts[id] else { return }
        let sites = blockedDomains
        browserQueue.async { [weak self] in
            var err: NSDictionary?
            let url = NSAppleScript(source: "tell application id \"\(id)\"\n\(script.get)\nend tell")?
                .executeAndReturnError(&err).stringValue ?? ""
            guard let host = URL(string: url)?.host?.lowercased(),
                  let hit = sites.first(where: { host == $0 || host.hasSuffix("." + $0) }) else { return }
            NSAppleScript(source: "tell application id \"\(id)\"\n\(script.set)\nend tell")?.executeAndReturnError(&err)
            DispatchQueue.main.async { self?.notify("Stay focused", "\(hit) is blocked during focus sessions.") }
        }
    }

    /// Cleaned-up domains from the blocked-sites list ("https://www.youtube.com/x" → "youtube.com").
    var blockedDomains: [String] {
        settings.blockedSites.compactMap { raw in
            var h = raw.lowercased().trimmingCharacters(in: .whitespaces)
            for p in ["https://", "http://", "www."] where h.hasPrefix(p) { h.removeFirst(p.count) }
            h = String(h.prefix { $0 != "/" }).filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
            return h.isEmpty ? nil : h
        }
    }

    func updateAmbient() {
        let want = settings.ambientSound != "Off" && running && (!settings.ambientOnlyDuringFocus || kind == .work)
        if want {
            ambient.play(settings.ambientSound, file: settings.ambientFile, volume: Float(settings.ambientVolume))
        } else {
            ambient.stop()
        }
    }

    // MARK: Tasks

    func binding(for id: UUID) -> Binding<TaskItem> {
        Binding(
            get: { self.data.tasks.first { $0.id == id } ?? TaskItem(title: "") },
            set: { new in if let i = self.data.tasks.firstIndex(where: { $0.id == id }) { self.data.tasks[i] = new } })
    }

    var allTags: [String] { Array(Set(data.tasks.flatMap(\.tags))).sorted() }

    func defaultDue(_ day: Date = Date()) -> Date {
        Calendar.current.date(bySettingHour: min(23, max(0, settings.defaultDueHour)), minute: 0, second: 0, of: day) ?? day
    }

    /// Quick-add syntax: "Write report #tag @Project !2 ~3" (!1–3 priority, ~N planned pomodoros).
    func addTask(_ raw: String, due: Date? = nil, context: TaskFilter, kind: ItemKind = .task) {
        var t = TaskItem(title: "")
        t.kind = kind
        var words: [String] = []
        for w in raw.split(separator: " ").map(String.init) {
            if w.hasPrefix("#"), w.count > 1 { t.tags.append(String(w.dropFirst())) }
            else if w.hasPrefix("@"), w.count > 1 {
                let name = String(w.dropFirst()).replacingOccurrences(of: "_", with: " ")
                t.group = data.groups.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }?.id ?? addGroup(name)
            }
            else if w.hasPrefix("!"), let n = Int(w.dropFirst()), (0...3).contains(n) { t.priority = Priority(rawValue: n) ?? .none }
            else if w.hasPrefix("~"), let n = Int(w.dropFirst()) { t.plannedPomodoros = max(0, n) }
            else if w.hasPrefix("="), let m = parseDuration(String(w.dropFirst())) { t.durationMinutes = m }
            else { words.append(w) }
        }
        t.title = words.joined(separator: " ")
        guard !t.title.isEmpty else { return }
        switch context {
        case .group(let g): if t.group == nil { t.group = g }
        case .tag(let tag): if !t.tags.contains(tag) { t.tags.append(tag) }
        case .today: t.dueDate = defaultDue()
        default: break
        }
        if let due { t.dueDate = due }
        t.order = (data.tasks.map(\.order).min() ?? 1) - 1     // new tasks start at the top of your order
        undoable("Add Task") { data.tasks.append(t) }
    }

    /// Adds a line to the running focus session's notes.
    func logDistraction(minutes: Double, note: String) {
        data.distractions.append(Distraction(date: Date().addingTimeInterval(-minutes * 60), minutes: minutes,
                                             note: note, duringFocus: focusActive))
    }

    private func logToSession(_ line: String) {
        guard focusActive else { return }
        liveNotes += (liveNotes.isEmpty || liveNotes.hasSuffix("\n") ? "" : "\n") + line
    }

    func toggleDone(_ id: UUID) {
        guard let i = data.tasks.firstIndex(where: { $0.id == id }) else { return }
        undoable(data.tasks[i].done ? "Mark Not Done" : "Complete Task") { toggleDoneNow(i, id) }
    }

    private func toggleDoneNow(_ i: Int, _ id: UUID) {
        data.tasks[i].done.toggle()
        if data.tasks[i].done { logToSession("✓ Completed: \(data.tasks[i].title)") }
        let t = data.tasks[i]
        data.tasks[i].completedAt = t.done ? Date() : nil
        if t.done && activeTaskID == id { activeTaskID = nil }
        if t.done && t.recurrence != .none {
            var n = t
            n.id = UUID()
            n.done = false
            n.completedAt = nil
            n.completedPomodoros = 0
            n.subtasks = t.subtasks.map { Subtask(title: $0.title) }
            let base = t.dueDate ?? defaultDue()
            n.dueDate = t.recurrence.next(after: base)
            if let r = t.reminder { n.reminder = r.addingTimeInterval(n.dueDate!.timeIntervalSince(base)) }
            n.reminderFired = false
            n.created = Date()
            data.tasks[i].recurrence = .none     // the next copy carries the recurrence forward
            data.tasks.append(n)
        }
    }

    // MARK: Duplicating (extra study sessions)

    /// The copy that was just made. It glows softly for a moment so you can see where it went (no popup).
    @Published var highlighted: UUID?

    /// "Essay" → "Essay (2)", then "(3)"…: the next free number among copies of the same task.
    func copyTitle(_ title: String) -> String {
        let base = title.replacingOccurrences(of: #"\s\(\d+\)$"#, with: "", options: .regularExpression)
        let taken = data.tasks.compactMap { t -> Int? in
            if t.title == base { return 1 }
            guard t.title.hasPrefix(base + " ("), t.title.hasSuffix(")") else { return nil }
            return Int(t.title.dropFirst(base.count + 2).dropLast())
        }
        return "\(base) (\((taken.max() ?? 1) + 1))"
    }

    /// Makes a fresh, unfinished copy of a task: same length, planned pomodoros, group, tags, notes and subtasks.
    /// `due`: leave it out to put a scheduled copy right after the original; pass a date (or .some(nil)) to choose.
    /// The copy lands just below the original in your order. Undo-able together with whatever called it.
    @discardableResult
    func duplicateTask(_ id: UUID, due: Date?? = nil) -> UUID? {
        guard let t = data.tasks.first(where: { $0.id == id }) else { return nil }
        var c = t
        c.id = UUID()
        c.title = copyTitle(t.title)
        c.done = false
        c.completedAt = nil
        c.completedPomodoros = 0
        c.recurrence = .none
        c.created = Date()
        c.subtasks = t.subtasks.map { Subtask(title: $0.title, due: $0.due) }
        let newDue: Date? = due ?? t.dueDate.map { $0.addingTimeInterval(Double(minutes(t)) * 60) }
        c.dueDate = newDue
        if let r = t.reminder, let old = t.dueDate, let newDue { c.reminder = r.addingTimeInterval(newDue.timeIntervalSince(old)) } else { c.reminder = nil }
        c.reminderFired = false
        let next = data.tasks.map(\.order).filter { $0 > t.order }.min() ?? t.order + 1
        c.order = (t.order + next) / 2
        undoable("Duplicate Task") { data.tasks.append(c) }
        flash(c.id)
        return c.id
    }

    /// Plans a study session for a task (a test, an essay due…): a green copy named "Study: <task>",
    /// the day before it at the same time (or an hour from now if that's already past).
    @discardableResult
    func addStudySession(for id: UUID) -> UUID? {
        guard let t = data.tasks.first(where: { $0.id == id }) else { return nil }
        let base = t.title.replacingOccurrences(of: #"\s\(\d+\)$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "Study: ", with: "")
        var due: Date? = nil
        if let d = t.dueDate {
            let soon = Calendar.current.date(bySettingHour: Calendar.current.component(.hour, from: Date()) + 1, minute: 0, second: 0, of: Date()) ?? Date()
            due = max(Calendar.current.date(byAdding: .day, value: -1, to: d) ?? d, min(soon, d))
        }
        var made: UUID?
        undoable("Add Study Session") {
            guard let c = duplicateTask(id, due: .some(due)), let i = data.tasks.firstIndex(where: { $0.id == c }) else { return }
            let name = "Study: \(base)"
            data.tasks[i].title = data.tasks.contains { $0.title == name && $0.id != c } ? copyTitle(name) : name
            data.tasks[i].isStudy = true
            data.tasks[i].isEvent = false
            made = c
        }
        return made
    }

    func flash(_ id: UUID) {
        highlighted = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            if self?.highlighted == id { withAnimation(.easeOut(duration: 0.6)) { self?.highlighted = nil } }
        }
    }

    /// Holding ⌥ while dropping on the calendar places a copy instead of moving (the Mac's usual drag-to-copy).
    var copyKeyHeld: Bool { NSEvent.modifierFlags.contains(.option) }

    /// Tasks dropped on a calendar day: moved there, or with ⌥ held, copied there (same time of day).
    func dropOnDay(_ ids: [UUID], _ day: Date) {
        let copy = copyKeyHeld
        undoable(copy ? "Duplicate Task" : "Move Task") {
            for id in ids {
                if copy { duplicateTask(id, due: .some(sameTime(id, on: day))) } else { move(id, toDay: day) }
            }
        }
    }

    /// A task dropped at a time on the day timeline: moved, or with ⌥ held, copied there.
    func moveOrCopy(_ id: UUID, to date: Date?) {
        if copyKeyHeld { duplicateTask(id, due: .some(date)) } else { undoable("Move Task") { move(id, to: date) } }
    }

    /// The task's time of day on another day (or the default hour if it has no time yet).
    func sameTime(_ id: UUID, on day: Date) -> Date {
        let cal = Calendar.current
        let old = data.tasks.first { $0.id == id }?.dueDate
        let hm = old.map { cal.dateComponents([.hour, .minute], from: $0) } ?? DateComponents(hour: settings.defaultDueHour, minute: 0)
        return cal.date(bySettingHour: hm.hour ?? 9, minute: hm.minute ?? 0, second: 0, of: day) ?? day
    }

    /// Moves a task to another day, keeping its time of day (and its reminder's offset).
    func move(_ id: UUID, toDay day: Date) {
        guard let i = data.tasks.firstIndex(where: { $0.id == id }) else { return }
        let cal = Calendar.current
        let old = data.tasks[i].dueDate
        let hm = old.map { cal.dateComponents([.hour, .minute], from: $0) } ?? DateComponents(hour: settings.defaultDueHour, minute: 0)
        let new = cal.date(bySettingHour: hm.hour ?? 9, minute: hm.minute ?? 0, second: 0, of: day) ?? day
        setDue(i, new)
    }

    func move(_ id: UUID, to date: Date?) {
        guard let i = data.tasks.firstIndex(where: { $0.id == id }) else { return }
        setDue(i, date)
    }

    private func setDue(_ i: Int, _ new: Date?) {
        let old = data.tasks[i].dueDate
        if let r = data.tasks[i].reminder, let old, let new {
            data.tasks[i].reminder = r.addingTimeInterval(new.timeIntervalSince(old))
            data.tasks[i].reminderFired = false
        }
        data.tasks[i].dueDate = new
    }

    /// How long an item occupies on the calendar.
    func minutes(_ t: TaskItem) -> Int {
        t.durationMinutes ?? (t.isEvent ? settings.defaultEventMinutes : max(1, t.plannedPomodoros) * Int(settings.workMinutes))
    }

    /// The item's display color: custom color, else event green, else priority / accent.
    func itemColor(_ t: TaskItem) -> Color {
        if let c = t.color, !c.isEmpty { return Color(hex: c) }
        if t.isEvent { return Color(hex: settings.eventColor) }
        if t.isStudy { return Color(hex: settings.studyColor) }
        return t.priority == .none ? Color(hex: settings.accentColor) : t.priority.color
    }

    func addSubtask(_ title: String, due: Date?, to id: UUID) {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, let i = data.tasks.firstIndex(where: { $0.id == id }) else { return }
        data.tasks[i].subtasks.append(Subtask(title: t, due: due))
    }

    func toggleSubtask(_ sid: UUID, in id: UUID) {
        guard let i = data.tasks.firstIndex(where: { $0.id == id }),
              let j = data.tasks[i].subtasks.firstIndex(where: { $0.id == sid }) else { return }
        data.tasks[i].subtasks[j].done.toggle()
        if data.tasks[i].subtasks[j].done { logToSession("✓ Completed: \(data.tasks[i].subtasks[j].title) (in \(data.tasks[i].title))") }
    }

    func deleteSubtask(_ sid: UUID, in id: UUID) {
        guard let i = data.tasks.firstIndex(where: { $0.id == id }) else { return }
        data.tasks[i].subtasks.removeAll { $0.id == sid }
    }

    /// Unfinished focus tasks due on an earlier day.
    var overdueCount: Int {
        let today = Calendar.current.startOfDay(for: Date())
        return data.tasks.filter { !$0.done && !$0.isEvent && ($0.dueDate.map { $0 < today } ?? false) }.count
    }

    func tasks(on day: Date) -> [TaskItem] {
        let cal = Calendar.current
        return data.tasks.filter { $0.dueDate.map { cal.isDate($0, inSameDayAs: day) } ?? false }
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
    }

    func deleteTask(_ id: UUID) {
        undoable("Delete Task") { data.tasks.removeAll { $0.id == id } }
        if activeTaskID == id { activeTaskID = nil }
    }

    func matches(_ t: TaskItem, _ f: TaskFilter) -> Bool {
        if t.isEvent && !(f == .today && settings.eventsInToday) { return false }   // events live in the calendar
        switch f {
        case .today:   // only today's items; anything late from earlier days stays in All Tasks
            guard let d = t.dueDate else { return false }
            return Calendar.current.isDateInToday(d)
        case .all: return true
        case .completed: return t.done
        case .group(let g): return t.group == g
        case .tag(let tag): return t.tags.contains(tag)
        }
    }

    func tasks(_ f: TaskFilter, search: String, showDone: Bool, sort: TaskSort) -> [TaskItem] {
        let q = search.lowercased()
        return data.tasks.filter { t in
            guard matches(t, f), f == .completed || showDone || !t.done else { return false }
            guard !q.isEmpty else { return true }
            let hay = ([t.title, t.notes, group(t.group)?.name ?? ""] + t.tags + t.subtasks.map(\.title)).joined(separator: " ").lowercased()
            return hay.contains(q)
        }.sorted { a, b in
            if a.done != b.done { return !a.done }
            return sort.inOrder(a, b)
        }
    }

    // MARK: Groups (the bubbles on All Tasks)

    func group(_ id: UUID?) -> TaskGroup? { id.flatMap { g in data.groups.first { $0.id == g } } }

    @discardableResult
    func addGroup(_ name: String) -> UUID? {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return nil }
        if let existing = data.groups.first(where: { $0.name.localizedCaseInsensitiveCompare(n) == .orderedSame }) { return existing.id }
        let used = Set(data.groups.map(\.color))
        let color = TaskGroup.palette.first { !used.contains($0.hex) }?.hex ?? TaskGroup.palette[data.groups.count % TaskGroup.palette.count].hex
        let g = TaskGroup(name: n, color: color)
        undoable("New Group") { data.groups.append(g) }
        return g.id
    }

    func updateGroup(_ id: UUID, _ change: (inout TaskGroup) -> Void) {
        guard let i = data.groups.firstIndex(where: { $0.id == id }) else { return }
        var g = data.groups[i]
        change(&g)
        g.name = g.name.trimmingCharacters(in: .whitespaces)
        if g.name.isEmpty { g.name = data.groups[i].name }
        if g != data.groups[i] { data.groups[i] = g }
    }

    /// Removes the bubble; its tasks stay, ungrouped. ⌘Z brings it back.
    func deleteGroup(_ id: UUID) {
        undoable("Delete Group") {
            data.groups.removeAll { $0.id == id }
            for j in data.tasks.indices where data.tasks[j].group == id { data.tasks[j].group = nil }
        }
        sidePanes.removeAll { $0 == .tasks(.group(id)) }
        if page == .tasks(.group(id)) { page = .tasks(.all) }
    }

    /// Moves a bubble to just before another one (nil = to the end).
    func moveGroup(_ id: UUID, before: UUID?) {
        guard id != before, let g = group(id) else { return }
        undoable("Move Group") {
            var gs = data.groups
            gs.removeAll { $0.id == id }
            gs.insert(g, at: before.flatMap { b in gs.firstIndex { $0.id == b } } ?? gs.count)
            data.groups = gs
        }
    }

    /// Projects became groups: each project turns into a bubble holding its tasks. Runs once.
    private func migrateGroups() {
        guard !data.groupsMigrated else { return }
        var d = data
        for p in d.projects where !d.groups.contains(where: { $0.name == p }) {
            let used = Set(d.groups.map(\.color))
            d.groups.append(TaskGroup(name: p, color: TaskGroup.palette.first { !used.contains($0.hex) }?.hex ?? "#7C8CF8"))
        }
        for i in d.tasks.indices {
            if let p = d.tasks[i].project, let g = d.groups.first(where: { $0.name == p }) { d.tasks[i].group = g.id }
        }
        // "Your order" starts out as the order the list used to show: priority, then due date.
        let ranked = d.tasks.sorted { TaskSort.priority.inOrder($0, $1) }
        let rank = Dictionary(ranked.enumerated().map { ($1.id, Double($0)) }, uniquingKeysWith: { a, _ in a })
        for i in d.tasks.indices { d.tasks[i].order = rank[d.tasks[i].id] ?? 0 }
        d.groupsMigrated = true
        data = d
    }

    // MARK: Dragging tasks

    /// Drops tasks into a list. The list's section is applied (Today gives them today's date, Completed marks them done,
    /// a group or tag adopts them, an active list reopens done tasks), then they're placed just before `before`
    /// in `shown`, the list as it's displayed (nil = at the end). `toGroup` also sets the bubble (.some(nil) = ungrouped).
    func place(_ ids: [UUID], in filter: TaskFilter, toGroup: UUID?? = nil, before: UUID?, shown: [TaskItem], reorder: Bool = true) {
        let moving = ids.filter { id in data.tasks.contains { $0.id == id } }
        guard !moving.isEmpty else { return }
        undoable(moving.count == 1 ? "Move Task" : "Move Tasks") {
            for id in moving {
                guard let i = data.tasks.firstIndex(where: { $0.id == id }) else { continue }
                switch filter {
                case .today:
                    if !(data.tasks[i].dueDate.map { Calendar.current.isDateInToday($0) } ?? false) { move(id, toDay: Date()) }
                case .completed:
                    if !data.tasks[i].done { toggleDoneNow(i, id) }
                case .group(let g): data.tasks[i].group = g
                case .tag(let t): if !data.tasks[i].tags.contains(t) { data.tasks[i].tags.append(t) }
                case .all: break
                }
                if let i = data.tasks.firstIndex(where: { $0.id == id }) {
                    if filter != .completed && data.tasks[i].done { toggleDoneNow(i, id) }
                    if let toGroup { data.tasks[i].group = toGroup }
                }
            }
            if reorder { setOrder(of: moving, before: before, shown: shown) }
        }
        if !selectedTasks.isEmpty { selectedTasks = [] }
    }

    /// Gives the moved tasks order values between their new neighbours in `shown`.
    private func setOrder(of moving: [UUID], before: UUID?, shown: [TaskItem]) {
        var rest = shown.filter { !moving.contains($0.id) }
        // A list sorted some other way (priority, date…) first takes on its displayed order as "your order".
        if zip(rest, rest.dropFirst()).contains(where: { $0.order >= $1.order }) {
            for (n, t) in rest.enumerated() {
                if let i = data.tasks.firstIndex(where: { $0.id == t.id }) { data.tasks[i].order = Double(n) }
                rest[n].order = Double(n)
            }
        }
        let at = before.flatMap { b in rest.firstIndex { $0.id == b } } ?? rest.count
        let k = Double(moving.count)
        let lo = at > 0 ? rest[at - 1].order : (rest.first?.order ?? 0) - k - 1
        let hi = at < rest.count ? rest[at].order : lo + k + 1
        for (n, id) in moving.enumerated() {
            if let i = data.tasks.firstIndex(where: { $0.id == id }) { data.tasks[i].order = lo + (hi - lo) * Double(n + 1) / (k + 1) }
        }
    }

    /// A task dropped on a sidebar item: into that list (at its end), or onto the calendar / another view, nothing.
    @discardableResult
    func dropOnSidebar(_ ids: [UUID], _ p: Page) -> Bool {
        guard case .tasks(let f) = p, !ids.isEmpty else { return false }
        place(ids, in: f, before: nil, shown: tasks(f, search: "", showDone: true, sort: .manual), reorder: f != .all)
        return true
    }

    /// The text a drag carries. Called when the drag starts, so drop targets know what's coming.
    /// Dragging a selected task carries every selected task (shift-click to select several).
    func dragPayload(task id: UUID) -> String {
        dragKind = .task
        let ids = selectedTasks.contains(id) && selectedTasks.count > 1 ? selectedTasks : [id]
        return ids.map(\.uuidString).joined(separator: "\n")
    }

    /// Shift- or ⌘-click adds or removes a task from the selection.
    func toggleSelect(_ id: UUID) {
        if let i = selectedTasks.firstIndex(of: id) { selectedTasks.remove(at: i) } else { selectedTasks.append(id) }
    }
    func dragPayload(group id: UUID) -> String { dragKind = .group; return "group:" + id.uuidString }
    /// Hovering a dragged task over a sidebar item for a moment opens that view, so you can drop it anywhere in it.
    func springLoad(_ p: Page?) {
        springWork?.cancel()
        springWork = nil
        guard let p, p != page, dragKind == .task else { return }
        let w = DispatchWorkItem { [weak self] in self?.page = p }
        springWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    // MARK: Side by side

    private func paneExists(_ p: Page) -> Bool {
        if case .tasks(.group(let id)) = p { return group(id) != nil }
        return true
    }

    func openSide(_ p: Page) {
        guard p != page, !sidePanes.contains(p), paneExists(p) else { return }
        withAnimation(motion) {
            sidePanes.append(p)
            if sidePanes.count > 3 { sidePanes.removeFirst() }
        }
    }

    func closeSide(_ p: Page) { withAnimation(motion) { sidePanes.removeAll { $0 == p } } }

    /// Swaps a side view with the main one.
    func makeMain(_ p: Page) { page = p }

    // MARK: Undo

    /// Tasks and groups as they were at one moment, so a batch of changes (like the assistant's) can be taken back.
    struct Snapshot { let tasks: [TaskItem]; let groups: [TaskGroup] }
    func snapshot() -> Snapshot { Snapshot(tasks: data.tasks, groups: data.groups) }

    /// Takes back what changed between `before` and `after`: only those tasks are restored (copies made are removed,
    /// deleted ones come back), so anything else that happened since stays.
    func revert(from after: Snapshot, to before: Snapshot) {
        let then = Dictionary(after.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let old = Set(before.tasks.map(\.id))
        let changed = before.tasks.filter { then[$0.id] != $0 }
        let added = Set(after.tasks.map(\.id).filter { !old.contains($0) })
        var t = data.tasks
        t.removeAll { added.contains($0.id) }
        for o in changed {
            if let i = t.firstIndex(where: { $0.id == o.id }) { t[i] = o } else { t.append(o) }
        }
        data.tasks = t
        if after.groups != before.groups { data.groups = before.groups }
    }

    /// Makes a change to tasks and groups that ⌘Z can take back (and ⇧⌘Z redo). Nested calls count as one.
    func undoable(_ name: String, _ change: () -> Void) {
        let before = data.tasks, groupsBefore = data.groups
        undoDepth += 1
        change()
        undoDepth -= 1
        guard undoDepth == 0, let um = NSApp?.keyWindow?.undoManager ?? NSApp?.mainWindow?.undoManager
                ?? NSApp?.windows.first(where: { $0.isVisible && $0.canBecomeMain })?.undoManager else { return }
        registerUndo(name, tasks: before, groups: groupsBefore, on: um)
    }

    /// Only the tasks that changed are put back, so anything else that happened meanwhile (a pomodoro counted) stays.
    private func registerUndo(_ name: String, tasks before: [TaskItem], groups groupsBefore: [TaskGroup], on um: UndoManager) {
        let now = Dictionary(data.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let old = Set(before.map(\.id))
        let changed = before.filter { now[$0.id] != $0 }
        let added = data.tasks.map(\.id).filter { !old.contains($0) }
        guard !changed.isEmpty || !added.isEmpty || groupsBefore != data.groups else { return }
        um.registerUndo(withTarget: self) { app in
            let tasksNow = app.data.tasks, groupsNow = app.data.groups
            var t = app.data.tasks
            t.removeAll { added.contains($0.id) }
            for o in changed {
                if let i = t.firstIndex(where: { $0.id == o.id }) { t[i] = o } else { t.append(o) }
            }
            app.data.tasks = t
            if app.data.groups != groupsBefore { app.data.groups = groupsBefore }
            app.registerUndo(name, tasks: tasksNow, groups: groupsNow, on: um)
        }
        um.setActionName(name)
    }

    // MARK: Journal days

    /// The journal day a moment belongs to. Days roll over at `dayStartHour` instead of midnight,
    /// so work and journaling at 1 AM still count for the day you're finishing.
    func journalDay(_ d: Date = Date()) -> Date {
        Calendar.current.startOfDay(for: d.addingTimeInterval(-Double(min(12, max(0, settings.dayStartHour))) * 3600))
    }

    /// The real-time span of a journal day.
    func dayRange(_ day: Date) -> (Date, Date) {
        let cal = Calendar.current
        let h = min(12, max(0, settings.dayStartHour))
        let start = cal.startOfDay(for: day)
        return (cal.date(byAdding: .hour, value: h, to: start)!,
                cal.date(byAdding: .hour, value: h, to: cal.date(byAdding: .day, value: 1, to: start)!)!)
    }

    func refreshToday() {
        let d = journalDay()
        if d != today { today = d }
    }

    /// The old Garden notebook becomes a pinned note, once.
    private func migrateNotebook() {
        guard !data.notebookMigrated else { return }
        data.notebookMigrated = true
        let text = data.notebook.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { data.notes.append(Note(body: "Notebook\n\n" + text, pinned: true)) }
    }

    /// Everything known about one journal day — the single source for the Garden, the plots and Statistics.
    struct DaySummary {
        var timedMin = 0.0        // focus + uninterrupted minutes from the timer
        var sessions = 0          // every work session started
        var pomodoros = 0         // completed countdown focus sessions
        var pomodoroMin = 0.0
        var openSessions = 0      // uninterrupted sessions
        var openMin = 0.0
        var manualHours = 0.0     // hours you logged by hand
        var hasNote = false
        var mark: String?         // "productive" | "unproductive"
        var tasksDone = 0
        var distractions = 0
        var flips = 0

        var hours: Double { timedMin / 60 + manualHours }
        var journaled: Bool { hasNote || mark != nil }
        var isEmpty: Bool { !journaled && hours < 1.0 / 60 && sessions == 0 && tasksDone == 0 }
        var ripeness: Ripeness { mark == "productive" ? .ripe : mark == "unproductive" ? .moldy : .unripe }
    }

    private var summaryCache: [Date: DaySummary]?

    func daySummaries() -> [Date: DaySummary] {
        if let c = summaryCache { return c }
        var m: [Date: DaySummary] = [:]
        for s in data.sessions where s.kind == .work {
            let d = journalDay(s.start)
            m[d, default: DaySummary()].timedMin += s.minutes
            m[d, default: DaySummary()].sessions += 1
            if s.isOpen {
                m[d, default: DaySummary()].openSessions += 1
                m[d, default: DaySummary()].openMin += s.minutes
            } else {
                m[d, default: DaySummary()].pomodoroMin += s.minutes
                if s.completed { m[d, default: DaySummary()].pomodoros += 1 }
            }
        }
        for (k, v) in data.dayNotes where !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let d = dayFromKey(k) { m[d, default: DaySummary()].hasNote = true }
        }
        for (k, v) in data.dayMarks { if let d = dayFromKey(k) { m[d, default: DaySummary()].mark = v } }
        for (k, v) in data.dayHours where v > 0 { if let d = dayFromKey(k) { m[d, default: DaySummary()].manualHours = v } }
        for t in data.tasks where !t.isEvent { if let c = t.completedAt { m[journalDay(c), default: DaySummary()].tasksDone += 1 } }
        for x in data.distractions { m[journalDay(x.date), default: DaySummary()].distractions += 1 }
        for f in data.coinFlips { m[journalDay(f.date), default: DaySummary()].flips += 1 }
        summaryCache = m
        return m
    }

    func summary(_ day: Date) -> DaySummary { daySummaries()[day] ?? DaySummary() }

    /// 0 = no fruit (under five minutes) … 1 = full size at `fullFruitHours`. Square-rooted so short days still show.
    func fruitSize(hours: Double) -> Double {
        hours < 1.0 / 12 ? 0 : min(1, max(0.12, (hours / max(0.5, settings.fullFruitHours)).squareRoot()))
    }

    /// The flower for a plot: your chosen design and color, or a steady per-day pick when set to Random.
    func plotFlower(for day: Date) -> (FlowerDesign, Color) {
        let n = abs(Int(day.timeIntervalSinceReferenceDate / 86400))
        let designs = FlowerDesign.allCases
        let design = FlowerDesign(rawValue: settings.flowerDesign) ?? designs[n % designs.count]
        let hex = settings.flowerColor == "Random" ? FlowerPalette.presets[(n * 7 + 3) % FlowerPalette.presets.count].hex
                                                    : FlowerPalette.hex(for: settings.flowerColor)
        return (design, Color(hex: hex))
    }

    func setMark(_ mark: String?, for day: Date) { data.dayMarks[dayKey(day)] = mark }

    /// (current, best) runs of consecutive days. The current run may end yesterday — today isn't over yet.
    func streaks(_ days: Set<Date>) -> (current: Int, best: Int) {
        let cal = Calendar.current
        var d = today
        if !days.contains(d) { d = cal.date(byAdding: .day, value: -1, to: d)! }
        var cur = 0
        while days.contains(d) { cur += 1; d = cal.date(byAdding: .day, value: -1, to: d)! }
        var best = 0, run = 0
        var prev: Date?
        for x in days.sorted() {
            run = (prev.map { cal.date(byAdding: .day, value: 1, to: $0) == x } ?? false) ? run + 1 : 1
            best = max(best, run)
            prev = x
        }
        return (cur, best)
    }
    /// Days in a row you journaled (wrote a note or marked the day).
    var journalStreak: (current: Int, best: Int) { streaks(Set(daySummaries().filter { $0.value.journaled }.keys)) }
    /// Days in a row marked productive.
    var productiveStreak: (current: Int, best: Int) { streaks(Set(daySummaries().filter { $0.value.mark == "productive" }.keys)) }

    // MARK: Stats

    func pomodoros(_ from: Date, _ to: Date) -> Int {
        data.sessions.filter { $0.kind == .work && $0.completed && !$0.isOpen && $0.start >= from && $0.start < to }.count
    }
    var todayRange: (Date, Date) { dayRange(today) }
    var pomodorosToday: Int { pomodoros(todayRange.0, todayRange.1) }

    // MARK: Export / import

    struct Backup: Codable { var data: AppData; var settings: Settings? }

    func exportJSON() {
        let p = NSSavePanel()
        p.allowedContentTypes = [.json]
        p.nameFieldStringValue = "pomodoro-export.json"
        guard p.runModal() == .OK, let url = p.url else { return }
        try? Self.encoder.encode(Backup(data: data, settings: settings)).write(to: url)
    }

    func importJSON() {
        guard let path = chooseFile([.json]), let raw = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return }
        let backup = (try? Self.decoder.decode(Backup.self, from: raw)) ?? (try? Self.decoder.decode(AppData.self, from: raw)).map { Backup(data: $0) }
        guard let backup else { showAlert("That file isn't a Pomodoro export."); return }
        guard confirm("Replace all current data with this file?", info: "\(backup.data.tasks.count) tasks, \(backup.data.sessions.count) sessions.") else { return }
        data = backup.data
        if let s = backup.settings, confirm("Also import the settings from this file?") { settings = s }
    }

    func exportCSV() {
        let p = NSSavePanel()
        p.allowedContentTypes = [.commaSeparatedText]
        p.nameFieldStringValue = "pomodoro-sessions.csv"
        guard p.runModal() == .OK, let url = p.url else { return }
        let f = ISO8601DateFormatter()
        var s = "start,end,type,minutes,completed,pauses,task\n"
        for r in data.sessions {
            let task = data.tasks.first { $0.id == r.taskID }?.title.replacingOccurrences(of: "\"", with: "\"\"") ?? ""
            s += "\(f.string(from: r.start)),\(f.string(from: r.end)),\(r.isOpen ? "uninterrupted" : r.kind.rawValue),\(String(format: "%.1f", r.minutes)),\(r.completed),\(r.pauses),\"\(task)\"\n"
        }
        try? s.write(to: url, atomically: true, encoding: .utf8)
    }

    func ics(_ tasks: [TaskItem]) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        f.timeZone = TimeZone(identifier: "UTC")
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ",", with: "\\,")
                .replacingOccurrences(of: ";", with: "\\;").replacingOccurrences(of: "\n", with: "\\n")
        }
        var s = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Pomodoro//EN\r\n"
        for t in tasks {
            guard let d = t.dueDate else { continue }
            let end = d.addingTimeInterval(Double(minutes(t)) * 60)
            s += "BEGIN:VEVENT\r\nUID:\(t.id.uuidString)@pomodoro\r\nDTSTAMP:\(f.string(from: Date()))\r\n"
            s += "DTSTART:\(f.string(from: d))\r\nDTEND:\(f.string(from: end))\r\nSUMMARY:\(esc((t.isEvent ? "" : "🍅 ") + t.title))\r\n"
            s += "DESCRIPTION:\(esc(t.isEvent ? t.notes : t.notes + (t.notes.isEmpty ? "" : "\n") + "Planned pomodoros: \(t.plannedPomodoros)"))\r\n"
            switch t.recurrence {
            case .daily: s += "RRULE:FREQ=DAILY\r\n"
            case .weekdays: s += "RRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR\r\n"
            case .weekly: s += "RRULE:FREQ=WEEKLY\r\n"
            case .monthly: s += "RRULE:FREQ=MONTHLY\r\n"
            case .none: break
            }
            if let r = t.reminder {
                s += "BEGIN:VALARM\r\nACTION:DISPLAY\r\nDESCRIPTION:\(esc(t.title))\r\nTRIGGER;VALUE=DATE-TIME:\(f.string(from: r))\r\nEND:VALARM\r\n"
            }
            s += "END:VEVENT\r\n"
        }
        return s + "END:VCALENDAR\r\n"
    }

    /// Opens the tasks in Calendar.app (it shows its own import dialog).
    func addToCalendar(_ tasks: [TaskItem]) {
        let dated = tasks.filter { $0.dueDate != nil }
        guard !dated.isEmpty else { showAlert("No tasks with a due date to add."); return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pomodoro-\(UUID().uuidString.prefix(6)).ics")
        try? ics(dated).write(to: url, atomically: true, encoding: .utf8)
        NSWorkspace.shared.open(url)
    }
}

// MARK: - App

@main
struct PomodoroApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    // Not observed here on purpose: observing the whole state would rebuild every scene and menu on each change.
    private let app = AppState.shared
    @AppStorage("showMenuBar") private var showMenuBar = true

    var body: some Scene {
        Window("Pomodoro", id: "main") {
            RootView().environmentObject(app).environmentObject(app.clock)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1000, height: 700)
        .commands { AppCommands(app: app, menu: app.menu) }

        SwiftUI.Settings {
            SettingsView().environmentObject(app).environmentObject(app.clock)
        }

        // A group opened on its own (double-click the top of its bubble).
        WindowGroup("Group", id: "group", for: UUID.self) { $id in
            GroupWindow(id: id).environmentObject(app).environmentObject(app.clock)
        }
        .defaultSize(width: 520, height: 640)

        MenuBarExtra(isInserted: $showMenuBar) {
            MenuBarMenu().environmentObject(app).environmentObject(app.clock)
        } label: {
            MenuBarLabel(app: app, clock: app.clock)
        }
    }
}

struct MenuBarLabel: View {
    let app: AppState
    @ObservedObject var clock: Clock
    var body: some View {
        if let t = app.menuBarTime {
            Image(nsImage: Self.render(icon: app.menuBarIcon, time: t))
        } else {
            Image.lucide(app.menuBarIcon, size: 16)
        }
    }

    /// A menu bar item keeps only the image when its label has an image and text, so the icon and the time
    /// are drawn together into one template image (redrawn once a second while a session runs).
    @MainActor static func render(icon: String, time: String) -> NSImage {
        let r = ImageRenderer(content: HStack(spacing: 4) {
            Image.lucide(icon, size: 16)
            Text(time).font(.system(size: 13).monospacedDigit())
        }.foregroundStyle(.black))
        r.scale = NSScreen.main?.backingScaleFactor ?? 2
        let img = r.nsImage ?? NSImage()
        img.isTemplate = true
        return img
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) { AppFont.register() }
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        AppState.shared.applyAppearance()
        // ⌘Z after a text field is gone (or was cleared by the app) used to replay typing into text that no longer
        // exists and crash. Its typing history is dropped once it's done editing; notes keep their own history.
        NotificationCenter.default.addObserver(forName: NSText.didEndEditingNotification, object: nil, queue: .main) { n in
            guard let tv = n.object as? NSTextView, !(tv.delegate is NoteEditor.Coordinator) else { return }
            (tv.undoManager ?? tv.window?.undoManager)?.removeAllActions()
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !AppState.shared.settings.showMenuBar    // keep the timer alive in the menu bar
    }
    func applicationWillTerminate(_ notification: Notification) { AppState.shared.shutdown() }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
}

struct AppCommands: Commands {
    let app: AppState
    @ObservedObject var menu: MenuModel

    func key(_ a: ShortcutAction) -> KeyboardShortcut? { parseShortcut(menu.shortcuts[a.rawValue] ?? a.defaultKeys) }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Task / Note") {
                app.focusMode = false
                if app.page == .notes { app.newNoteTrigger += 1; return }   // on the Notes page, ⌘N makes a note
                if case .tasks = app.page {} else { app.page = .tasks(.all) }
                app.newTaskFocus += 1
            }.keyboardShortcut(key(.newTask))
        }
        CommandMenu("Timer") {
            Button(menu.running ? "Pause" : "Start") { app.toggle() }.keyboardShortcut(key(.startPause))
            Button("Skip") { app.skip() }.keyboardShortcut(key(.skip))
            Button("Reset") { app.reset() }.keyboardShortcut(key(.reset))
            Divider()
            Button("Toggle Focus Mode") {
                app.focusMode ? app.exitFocusMode() : (app.focusMode = true)
            }.keyboardShortcut(key(.focusMode))
            Button("Full-Screen Timer") { app.toggleFullScreenTimer() }.keyboardShortcut(key(.fullScreen))
            Button("Log Distraction…") {
                app.focusMode = false
                app.page = .timer
                DispatchQueue.main.async { app.showDistractionSheet = true }
            }.keyboardShortcut(key(.distraction))
            Divider()
            Menu("Quick Start") {
                ForEach(menu.quickStart, id: \.self) { m in Button("\(Int(m)) minutes") { app.quickStart(m) } }
                Divider()
                Button("Uninterrupted Session") { app.startOpenSession() }
            }
            Menu("Presets") {
                ForEach(menu.presets) { p in Button(p.name) { app.apply(p) } }
            }
        }
        CommandGroup(after: .sidebar) {
            Button("Timer") { app.focusMode = false; app.page = .timer }.keyboardShortcut(key(.timer))
            Button("Tasks") { app.focusMode = false; app.page = .tasks(.all) }.keyboardShortcut(key(.tasks))
            Button("Calendar") { app.focusMode = false; app.page = .calendar }.keyboardShortcut(key(.calendar))
            Button("Statistics") { app.focusMode = false; app.page = .stats }.keyboardShortcut(key(.stats))
            Button("Garden") { app.focusMode = false; app.page = .journal }.keyboardShortcut(key(.garden))
            Button("Notes") { app.focusMode = false; app.page = .notes }.keyboardShortcut(key(.notes))
            Button("Assistant") { app.focusMode = false; app.page = .assistant }
            Divider()
        }
    }
}

struct MenuBarMenu: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var clock: Clock
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text("\(app.openEnded ? "Uninterrupted" : app.kind.title) — \(app.displayTime(seconds: true))")
        if let t = app.activeTask { Text("Task: \(t.title)") }
        Text("Today: \(app.pomodorosToday) of \(app.settings.dailyGoal) pomodoros")
        Divider()
        if app.openEnded { Button("Finish Session") { app.finishOpenSession() } }
        Button(app.running ? "Pause" : "Start") { app.toggle() }
        if !app.openEnded { Button("Skip") { app.skip() } }
        Button("Reset") { app.reset() }
        Menu("Quick Start") {
            ForEach(app.settings.quickStartMinutes, id: \.self) { m in Button("\(Int(m)) minutes") { app.quickStart(m) } }
            Divider()
            Button("Uninterrupted Session") { app.startOpenSession() }
        }
        Divider()
        Button("Show Window") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        SettingsLink { Text("Settings…") }
        Button("Quit Pomodoro") { NSApp.terminate(nil) }
    }
}

// MARK: - Root & sidebar

struct RootView: View {
    @EnvironmentObject var app: AppState
    @AppStorage("sidebarMode") private var sidebarMode = "full"   // full → compact (icons) → hidden

    @State private var mainHasControls = false
    /// The launch screen shows once per launch (not again when the window is reopened from the menu bar).
    static var splashDone = false
    @State private var splash = !RootView.splashDone

    func cycleSidebar() {
        withAnimation(app.motion) {
            sidebarMode = sidebarMode == "full" ? "compact" : sidebarMode == "compact" ? "hidden" : "full"
        }
    }

    /// Cycles the sidebar (full → icons → hidden). Always in the top-right corner: of the sidebar, or of the window when it's hidden.
    func sidebarButton() -> some View {
        Button(action: cycleSidebar) {
            Image.lucide(sidebarMode == "full" ? "panel-left" : sidebarMode == "compact" ? "panel-left-dashed" : "panel-left-open", size: 16)
        }
        .keyboardShortcut("s", modifiers: [.command, .control])
        .help("Sidebar: \(sidebarMode == "full" ? "full" : sidebarMode == "compact" ? "icons only" : "hidden") — click for \(sidebarMode == "full" ? "icons only" : sidebarMode == "compact" ? "hidden" : "full") (⌃⌘S)")
        .accessibilityLabel("Sidebar")
        .modifier(SoftButton())
    }

    /// Settings. Always in the bottom-right corner: of the sidebar, or of the window when it's hidden.
    func settingsButton() -> some View {
        SettingsLink { Image.lucide("settings", size: 16) }
            .help("Settings (⌘,)")
            .accessibilityLabel("Settings")
            .modifier(SoftButton())
    }

    var body: some View {
        Group {
            if app.focusMode {
                FocusView()
            } else {
                HStack(spacing: 0) {
                    if sidebarMode != "hidden" {
                        Sidebar(compact: sidebarMode == "compact", toggle: AnyView(sidebarButton()), settings: AnyView(settingsButton()))
                            .environmentObject(app)
                            .frame(width: sidebarMode == "compact" ? 78 : 220 * app.settings.uiScale)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                        Divider()
                    }
                    HStack(spacing: 0) {
                        NavigationStack {
                            PageContent(page: app.page ?? .journal)
                                .id(app.page)
                                .transition(.asymmetric(insertion: .opacity, removal: .identity))
                                .safeAreaInset(edge: .top, spacing: 0) {
                                    // Room for the page's controls (and, with the sidebar hidden, the window buttons).
                                    Color.clear.frame(height: 58 * app.settings.uiScale)
                                }
                        }
                        .environment(\.inlineControls, true)
                        .overlayPreferenceValue(PaneItemsKey.self, alignment: .top) { items in
                            // The page header: its title on the left, its few controls on the right, one calm row.
                            HStack(spacing: 12) {
                                Text((app.page ?? .journal).title(app))
                                    .font(.app(size: 24 * app.settings.uiScale, weight: .semibold))
                                    .lineLimit(1)
                                    .padding(.leading, sidebarMode == "hidden" ? 70 : 0)   // clear of the window's buttons
                                    .id(app.page)
                                    .transition(.opacity)
                                Spacer(minLength: 12)
                                HStack(spacing: 12) {
                                    ForEach(items.indices, id: \.self) { items[$0] }
                                }
                                .controlSize(.small)
                                .buttonStyle(.borderless)
                                .labelStyle(.iconOnly)
                                .foregroundStyle(Color.primary.opacity(0.7))   // soft, not the accent red
                                .tint(Color.primary.opacity(0.7))
                                if sidebarMode == "hidden" { sidebarButton() }
                            }
                            .padding(.horizontal, 28)
                            .padding(.top, 6)
                            .frame(height: 58 * app.settings.uiScale)
                            .frame(maxWidth: .infinity)
                            .background(app.page == .timer ? Color.clear : Color(nsColor: .windowBackgroundColor))
                        }
                        .onPreferenceChange(PaneItemCountKey.self) { n in mainHasControls = n > 0 }
                        .animation(app.settings.reduceMotion ? nil : .easeOut(duration: 0.14), value: app.page)
                        .frame(minWidth: 300 * app.settings.uiScale, maxWidth: .infinity)
                        .overlay(alignment: .bottomTrailing) {
                            if sidebarMode == "hidden" { settingsButton().padding(12) }
                        }
                        .overlay(alignment: .bottomLeading) {
                            if sidebarMode == "hidden" {
                                GrowingFlower(size: CGSize(width: 80, height: 104))
                                    .padding(10)
                            }
                        }
                        ForEach(app.sidePanes, id: \.self) { p in
                            Divider()
                            SidePane(page: p)
                                .frame(minWidth: 260 * app.settings.uiScale, maxWidth: .infinity)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .overlay(alignment: .trailing) {
                        if app.showPaneDropZone { PaneDropZone().transition(.opacity) }
                    }
                    .animation(app.motion, value: app.showPaneDropZone)
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .coordinateSpace(name: "root")
        .background(WindowChrome().frame(width: 0, height: 0))
        .overlay { PageDragChip() }
        .overlay {
            if splash && !app.settings.reduceMotion {
                SplashView(shown: $splash).transition(.opacity)
            }
        }
        .onAppear { RootView.splashDone = true }
        .font(.app(size: 14 * app.settings.uiScale))
        .tint(Color(hex: app.settings.accentColor))
        .buttonBorderShape(.capsule)
        .frame(minWidth: 560, minHeight: 460)
    }
}

/// One page of the app, in the main area, a side view or its own window.
/// Quiet icon buttons: soft white, not the accent color.
struct SoftButton: ViewModifier {
    func body(content: Content) -> some View {
        content
            .buttonStyle(.borderless)
            .foregroundStyle(Color.primary.opacity(0.65))
            .tint(Color.primary.opacity(0.65))
    }
}

/// One page of the app, in the main area, a side view or its own window.
/// Keeps the window's own close / minimize / full-screen buttons while its title bar stays invisible.
struct WindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = ChromeView()
        return v
    }
    func updateNSView(_ v: NSView, context: Context) { (v as? ChromeView)?.apply() }

    final class ChromeView: NSView {
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); apply() }
        func apply() {
            guard let w = window else { return }
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.styleMask.insert(.fullSizeContentView)
            for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                w.standardWindowButton(b)?.isHidden = false
            }
        }
    }
}

struct PageContent: View {
    let page: Page
    var body: some View {
        switch page {
        case .timer: TimerScreen()
        case .notes: NotesView()
        case .stats: StatsView()
        case .calendar: CalendarView()
        case .journal: JournalView()
        case .coin: CoinFlipView()
        case .assistant: AssistantView()
        case .tasks(let f): TaskListView(filter: f)
        }
    }
}

/// A view shown next to the main one. Its header holds the view's own controls, "make main" and close.
struct SidePane: View {
    @EnvironmentObject var app: AppState
    let page: Page

    var body: some View {
        let scale = app.settings.uiScale
        VStack(spacing: 0) {
            Color.clear.frame(height: 34 * scale)
            Divider()
            PageContent(page: page)
                .environment(\.inSidePane, true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .transformPreference(PaneItemCountKey.self) { $0 = 0 }
        .overlayPreferenceValue(PaneItemsKey.self, alignment: .top) { items in
            HStack(spacing: 8) {
                Image.lucide(page.icon, size: 13).foregroundStyle(.secondary)
                Text(page.title(app)).font(.app(size: 12 * scale, weight: .semibold)).lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
                Spacer(minLength: 4)
                HStack(spacing: 6) {
                    ForEach(items.indices, id: \.self) { items[$0] }
                }
                .labelStyle(.iconOnly)
                .controlSize(.small)
                .fixedSize()
                Button { app.makeMain(page) } label: { Image.lucide("panel-left", size: 13) }
                    .help("Make this the main view")
                    .accessibilityLabel("Make \(page.title(app)) the main view")
                Button { app.closeSide(page) } label: { Image.lucide("x", size: 13) }
                    .help("Close this side view")
                    .accessibilityLabel("Close \(page.title(app))")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Color.primary.opacity(0.7))
            .tint(Color.primary.opacity(0.7))
            .padding(.horizontal, 10)
            .frame(height: 34 * scale)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { app.makeMain(page) }
        }
    }
}

/// Appears at the right edge while a view is dragged out of the sidebar. Drop on it to open that view side by side.
/// A view being dragged out of the sidebar. The sidebar moves it itself (not a system drag), so a click
/// that wobbles a few points is still a click: the drag only starts past `threshold`, like dnd-kit's
/// activation distance or a Mac sidebar.
final class PageDrag: ObservableObject {
    static let shared = PageDrag()
    static let threshold: CGFloat = 6
    @Published var page: Page?
    @Published var point: CGPoint = .zero
    /// Where the "open side by side" zone is, in the window's "root" coordinate space.
    var zone: CGRect = .zero
    var overZone: Bool { page != nil && zone.insetBy(dx: -20, dy: 0).contains(point) }

    /// Returns true while this gesture is a drag (past the threshold).
    func changed(_ p: Page, _ v: DragGesture.Value, allowed: Bool) -> Bool {
        if page == nil {
            guard allowed, hypot(v.translation.width, v.translation.height) >= Self.threshold else { return false }
            page = p
            AppState.shared.springLoad(nil)
            withAnimation(AppState.shared.motion) { AppState.shared.showPaneDropZone = true }
        }
        point = v.location
        return true
    }

    /// Ends the gesture. Returns true if it was a click.
    func ended(_ p: Page) -> Bool {
        guard let dragged = page else { return true }
        if overZone { AppState.shared.openSide(dragged) }
        page = nil
        withAnimation(AppState.shared.motion) { AppState.shared.showPaneDropZone = false }
        return false
    }
}

struct PaneDropZone: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var drag = PageDrag.shared

    var body: some View {
        let targeted = drag.overZone
        VStack(spacing: 8) {
            Image.lucide("panel-left", size: 22).scaleEffect(x: -1)
            Text("Drop to open\nside by side").multilineTextAlignment(.center)
        }
        .font(.app(size: 12 * app.settings.uiScale, weight: .medium))
        .foregroundStyle(Color.accentColor)
        .frame(width: 150 * app.settings.uiScale)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.regularMaterial))
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.accentColor.opacity(targeted ? 0.25 : 0.1)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(targeted ? 0.9 : 0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
        .scaleEffect(targeted ? 1.02 : 1)
        .animation(app.motion, value: targeted)
        .padding(10)
        .background(GeometryReader { g in
            Color.clear
                .onAppear { drag.zone = g.frame(in: .named("root")) }
                .onChange(of: g.frame(in: .named("root"))) { _, f in drag.zone = f }
        })
    }
}

/// The view being dragged out of the sidebar, under the pointer.
struct PageDragChip: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var drag = PageDrag.shared
    var body: some View {
        if let p = drag.page {
            Label(p.title(app), lucide: p.icon, size: 14)
                .font(.app(size: 13, weight: .medium))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.regularMaterial))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.15)))
                .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
                .position(x: drag.point.x + 40, y: drag.point.y)
                .allowsHitTesting(false)
        }
    }
}

/// The Mac's translucent sidebar material.
struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .sidebar
        v.blendingMode = .behindWindow
        v.state = .followsWindowActiveState
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// The launch screen: the app icon fades in, then everything fades over to the app (already loaded underneath).
struct SplashView: View {
    @Binding var shown: Bool
    @State private var logo = false

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 112, height: 112)
                .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
                .opacity(logo ? 1 : 0)
                .scaleEffect(logo ? 1 : 0.94)
        }
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.easeOut(duration: 0.45)) { logo = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.95) {
                withAnimation(.easeInOut(duration: 0.45)) { shown = false }
            }
        }
    }
}

/// Reads the text of dropped items, then calls back on the main thread.
func loadDropped(_ providers: [NSItemProvider], _ done: @escaping ([String]) -> Void) {
    let group = DispatchGroup()
    var out: [String] = []
    let lock = NSLock()
    for p in providers where p.canLoadObject(ofClass: NSString.self) {
        group.enter()
        _ = p.loadObject(ofClass: NSString.self) { obj, _ in
            if let s = obj as? String { lock.lock(); out.append(s); lock.unlock() }
            group.leave()
        }
    }
    group.notify(queue: .main) { done(out) }
}

/// A group in a window of its own.
struct GroupWindow: View {
    @EnvironmentObject var app: AppState
    let id: UUID?

    var body: some View {
        Group {
            if let id, app.group(id) != nil {
                NavigationStack { TaskListView(filter: .group(id)) }
            } else {
                Text("This group was deleted").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .font(.app(size: 14 * app.settings.uiScale))
        .tint(Color(hex: app.settings.accentColor))
        .buttonBorderShape(.capsule)
        .frame(minWidth: 380, minHeight: 320)
    }
}

/// Sidebar items take dropped tasks (and open after a moment of hovering, so you can drop exactly where you want).
struct SidebarDrop: DropDelegate {
    let app: AppState
    let page: Page
    @Binding var targeted: Page?

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.text]) }
    func dropEntered(info: DropInfo) {
        guard app.dragKind == .task else { return }
        targeted = page
        app.springLoad(page)
    }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard app.dragKind == .task else { return DropProposal(operation: .forbidden) }
        if case .tasks = page { return DropProposal(operation: .move) }
        return DropProposal(operation: .copy)
    }
    func dropExited(info: DropInfo) {
        if targeted == page { targeted = nil }
        app.springLoad(nil)
    }
    func performDrop(info: DropInfo) -> Bool {
        targeted = nil
        app.springLoad(nil)
        guard app.dragKind == .task else { return false }
        let page = self.page
        loadDropped(info.itemProviders(for: [.text])) { app.dropOnSidebar(droppedIDs($0), page) }
        return true
    }
}

struct Sidebar: View {
    @EnvironmentObject var app: AppState
    @Environment(\.openWindow) private var openWindow
    var compact = false
    var toggle: AnyView? = nil
    var settings: AnyView? = nil
    @State private var newGroup = ""
    @State private var renaming: UUID?
    @State private var renameText = ""
    @State private var dropTarget: Page?

    /// All badge counts in one pass over the tasks.
    var counts: [TaskFilter: Int] {
        var c: [TaskFilter: Int] = [:]
        let cal = Calendar.current
        for t in app.data.tasks where !t.done {
            if t.isEvent {
                if app.settings.eventsInToday, let d = t.dueDate, cal.isDateInToday(d) { c[.today, default: 0] += 1 }
                continue
            }
            c[.all, default: 0] += 1
            if let g = t.group { c[.group(g), default: 0] += 1 }
            if let d = t.dueDate, cal.isDateInToday(d) { c[.today, default: 0] += 1 }
        }
        return c
    }

    func item(_ title: String, _ icon: String, _ page: Page, badge: Int = 0, overdue: Int = 0) -> some View {
        SidebarRow(page: page, title: title, compact: compact, badge: badge, overdue: overdue, dropTarget: $dropTarget) {
            Image.lucide(icon, size: compact ? 19 : 16)
        }
        .contextMenu {
            Button("Open Side by Side") { app.openSide(page) }
                .disabled(app.page == page || app.sidePanes.contains(page))
        }
    }

    @ViewBuilder func header(_ title: String) -> some View {
        if compact {
            Divider().padding(.horizontal, 14).padding(.vertical, 4)
        } else {
            Text(title)
                .font(.app(size: 11 * app.settings.uiScale, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 10).padding(.top, 12).padding(.bottom, 3)
        }
    }

    var body: some View {
        let counts = self.counts
        func count(_ f: TaskFilter) -> Int { counts[f] ?? 0 }
        let tinted = app.settings.focusSidebarTint && app.focusActive
        return VStack(spacing: 0) {
            if let toggle {
                // The ledge: the window's buttons on the left, the sidebar button in the top-right corner.
                Group {
                    if compact {
                        VStack(spacing: 6) {
                            Color.clear.frame(height: 22)
                            HStack { Spacer(); toggle }.padding(.trailing, 10)
                        }
                        .padding(.bottom, 8)
                    } else {
                        HStack { Spacer(); toggle }.padding(.trailing, 12).frame(height: 38)
                    }
                }
                .frame(maxWidth: .infinity)
                .background(Color.primary.opacity(0.04))
                Divider().opacity(0.6)
            }
            ScrollView {
                VStack(alignment: compact ? .center : .leading, spacing: compact ? 6 : 1) {
                    header("Journal")
                    item("Garden", "sprout", .journal)
                    item("Notes", "notepad-text", .notes)
                    item("Statistics", "chart-no-axes-column", .stats)
                    header("Focus")
                    item("Timer", "timer", .timer)
                    item("Coin Flip", "coins", .coin)
                    header("Tasks")
                    item("Calendar", "calendar", .calendar)
                    item("Today", "sun", .tasks(.today), badge: count(.today))
                    item("All Tasks", "list-todo", .tasks(.all), badge: count(.all), overdue: app.overdueCount)
                    item("Completed", "circle-check", .tasks(.completed))
                    item("Assistant", "sparkles", .assistant)
                    if !compact {
                        header("Groups")
                        ForEach(app.data.groups) { g in groupRow(g, badge: count(.group(g.id))) }
                        TextField("New group…", text: $newGroup)
                            .textFieldStyle(.plain)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .onSubmit {
                                app.addGroup(newGroup)
                                newGroup = ""
                            }
                        if !app.allTags.isEmpty {
                            header("Tags")
                            ForEach(app.allTags, id: \.self) { t in
                                SidebarRow(page: .tasks(.tag(t)), title: t, compact: false, dropTarget: $dropTarget) {
                                    Image.lucide("hash", size: 16)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, compact ? 0 : 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
            }
            .scrollIndicators(.never)
            VStack(alignment: compact ? .center : .leading, spacing: 2) {
                GrowingFlower(minimal: compact, size: compact ? CGSize(width: 34, height: 50) : CGSize(width: 96, height: 124))
                    .padding(.leading, compact ? 0 : 14)
                if tinted && compact {
                    Circle()
                        .fill(Color(hex: app.settings.focusSidebarColor))
                        .frame(width: 8, height: 8)
                        .padding(12)
                        .help(app.running ? "Focus session in progress" : "Focus session paused")
                } else if tinted {
                    HStack(spacing: 8) {
                        Circle().fill(Color(hex: app.settings.focusSidebarColor)).frame(width: 8, height: 8)
                        Text(app.running ? "Focus session in progress" : "Focus session paused")
                    }
                    .font(.app(size: 11 * app.settings.uiScale, weight: .medium))
                    .foregroundStyle(Color(hex: app.settings.focusSidebarColor))
                    .padding(8)
                }
            }
            .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
            .overlay(alignment: .bottomTrailing) {
                if !compact, let settings { settings.padding(12) }   // Settings: bottom-right corner
            }
            if compact, let settings {
                HStack { Spacer(); settings }.padding(.trailing, 10).padding(.bottom, 10)
            }
        }
        .background(tinted ? Color(hex: app.settings.focusSidebarColor).opacity(app.settings.focusSidebarOpacity) : Color.clear)
        .background(SidebarMaterial().ignoresSafeArea())
        .animation(app.motion, value: tinted)
        .alert("Rename group", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") { if let r = renaming { app.updateGroup(r) { $0.name = renameText } }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    func groupRow(_ g: TaskGroup, badge: Int) -> some View {
        let sz = 16 * app.settings.uiScale
        return SidebarRow(page: .tasks(.group(g.id)), title: g.name, compact: false, badge: badge, dropTarget: $dropTarget) {
            Circle().fill(Color(hex: g.color)).frame(width: sz * 0.6, height: sz * 0.6).frame(width: sz, height: sz)
        }
        .contextMenu {
            Button("Rename…") { renameText = g.name; renaming = g.id }
            Menu("Color") {
                ForEach(TaskGroup.palette, id: \.hex) { c in
                    Button(c.name) { app.updateGroup(g.id) { $0.color = c.hex } }
                }
            }
            Divider()
            Button("Open in New Window") { openWindow(id: "group", value: g.id) }
            Button("Open Side by Side") { app.openSide(.tasks(.group(g.id))) }
                .disabled(app.page == .tasks(.group(g.id)) || app.sidePanes.contains(.tasks(.group(g.id))))
            Divider()
            Button("Delete Group", role: .destructive) { app.deleteGroup(g.id) }
        }
    }
}

/// One sidebar item. A press that moves less than a few points is a click (it never gets lost to a drag);
/// moving further drags the view out to open side by side. Tasks can be dropped on it.
struct SidebarRow<Icon: View>: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var gate = DragGate.shared
    let page: Page
    let title: String
    let compact: Bool
    var badge = 0
    var overdue = 0
    @Binding var dropTarget: Page?
    @ViewBuilder var icon: Icon
    @State private var hover = false
    @State private var pressed = false

    var selected: Bool { app.page == page }

    var body: some View {
        let scale = app.settings.uiScale
        let accent = Color.accentColor
        Group {
            if compact { tile(scale) } else { row(scale) }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named("root"))
                .onChanged { v in
                    if !pressed { pressed = true }
                    _ = PageDrag.shared.changed(page, v, allowed: app.settings.dragModifier == "none" || gate.held)
                }
                .onEnded { _ in
                    pressed = false
                    if PageDrag.shared.ended(page), app.page != page { app.page = page }
                }
        )
        .onHover { hover = $0 }
        .onDrop(of: [.text], delegate: SidebarDrop(app: app, page: page, targeted: $dropTarget))
        .help(overdue > 0 ? "\(title) — \(overdue) late item\(overdue == 1 ? "" : "s") from earlier days" : compact ? title : "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(overdue > 0 ? "\(title), \(overdue) late" : title)
        .accessibilityValue(badge > 0 ? "\(badge)" : "")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { app.page = page }
        .tint(accent)
    }

    var fill: Color {
        if dropTarget == page { return Color.accentColor.opacity(0.3) }
        if selected { return Color.accentColor.opacity(0.24) }
        if pressed { return Color.primary.opacity(0.1) }
        return Color.primary.opacity(hover ? 0.05 : 0)
    }

    func row(_ scale: Double) -> some View {
        HStack(spacing: 8) {
            icon.foregroundStyle(Color.accentColor).frame(width: 18 * scale)
            Text(title).lineLimit(1)
            if overdue > 0 { Image.lucide("triangle-alert", size: 11).foregroundStyle(.orange) }
            Spacer(minLength: 4)
            if badge > 0 { Text("\(badge)").monospacedDigit().foregroundStyle(.secondary).font(.app(size: 12 * scale)) }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(fill))
        .animation(.easeOut(duration: 0.12), value: selected)
    }

    /// Icons-only sidebar: each item is a small bevelled square, a shade darker than the sidebar.
    func tile(_ scale: Double) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return icon
            .foregroundStyle(selected ? Color.accentColor : Color.primary.opacity(0.8))
            .frame(width: 48, height: 42)
            .background(shape.fill(Color.black.opacity(0.12)))
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.10), Color.black.opacity(0.22)],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .overlay(selected ? shape.strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1) : nil)
            .overlay(alignment: .topTrailing) {
                if overdue > 0 {
                    Image.lucide("triangle-alert", size: 10).foregroundStyle(.orange).offset(x: 3, y: -3)
                } else if badge > 0 {
                    Text("\(badge)").font(.app(size: 9, weight: .semibold)).monospacedDigit()
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Capsule().fill(Color.secondary.opacity(0.35)))
                        .offset(x: 4, y: -4)
                }
            }
            .scaleEffect(pressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.1), value: pressed)
            .animation(.easeOut(duration: 0.12), value: selected)
    }
}

// MARK: - Timer views

struct BackgroundLayer: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        let s = app.settings
        ZStack {
            if !s.backgroundColor.isEmpty { Color(hex: s.backgroundColor) }
            if let img = app.backgroundImage {
                Image(nsImage: img).resizable().scaledToFill().opacity(s.backgroundOpacity)
            }
            if s.tintBackground { app.sessionColor.opacity(0.08) }
        }
        .clipped()
        .ignoresSafeArea()      // runs under the page header too, so the page is one surface
        .accessibilityHidden(true)
    }
}

struct TimerDisplay: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var clock: Clock   // redraws this view (only) every second
    var size: CGFloat

    var design: Font.Design {
        switch app.settings.timerFont { case "monospaced": .monospaced; case "serif": .serif; case "default": .default; default: .rounded }
    }
    var weight: Font.Weight {
        switch app.settings.timerWeight {
        case "Ultralight": .ultraLight; case "Thin": .thin; case "Light": .light; case "Medium": .medium
        case "Semibold": .semibold; case "Bold": .bold; case "Heavy": .heavy; default: .regular
        }
    }

    var labels: some View {
        VStack(spacing: size * 0.02) {
            Text(app.openEnded ? "Uninterrupted" : app.kind.title)
                .font(.app(size: size * 0.055 * app.settings.uiScale, weight: .semibold))
                .foregroundStyle(app.sessionColor)
            Text(app.timeString)
                .font(.system(size: size * 0.2 * app.settings.timerScale, weight: weight, design: design))
                .monospacedDigit()
                .minimumScaleFactor(0.3)
                .lineLimit(1)
            if let t = app.activeTask {
                Text(t.title)
                    .font(.app(size: size * 0.045 * app.settings.uiScale))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: size * 0.7)
            }
        }
    }

    var body: some View {
        let s = app.settings
        Group {
            switch s.timerStyle {
            case "bar":
                VStack(spacing: 16) {
                    labels
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(app.sessionColor.opacity(0.15))
                            Capsule().fill(app.sessionColor).frame(width: g.size.width * app.progress)
                        }
                    }
                    .frame(width: size, height: max(4, s.ringWidth))
                }
            case "digits":
                labels
            default:
                ZStack {
                    Circle().stroke(app.sessionColor.opacity(0.15), lineWidth: s.ringWidth)
                    Circle().trim(from: 0, to: app.progress)
                        .stroke(app.sessionColor, style: StrokeStyle(lineWidth: s.ringWidth, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    labels.padding(s.ringWidth * 2)
                }
                .frame(width: size, height: size)
            }
        }
        .animation(s.reduceMotion ? nil : .linear(duration: 0.3), value: app.progress)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(app.accessibilityTimerLabel)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

struct TimerControls: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        HStack(spacing: 18) {
            Button { app.reset() } label: { Image.lucide("rotate-ccw", size: 16).frame(width: 24) }
                .help("Reset").accessibilityLabel("Reset timer")
            if app.openEnded {
                Button { app.toggle() } label: { Image.lucide(app.running ? "pause" : "play", size: 16).frame(width: 24) }
                    .help(app.running ? "Pause" : "Resume")
                    .accessibilityLabel(app.running ? "Pause" : "Resume")
                Button { app.finishOpenSession() } label: {
                    Label("Finish", lucide: "check", size: 16).frame(width: 110)
                }
                .buttonStyle(.borderedProminent)
                .tint(app.sessionColor)
                .help("End this session and log the time")
            } else {
                Button { app.toggle() } label: {
                    Label(app.running ? "Pause" : "Start", lucide: app.running ? "pause" : "play", size: 16)
                        .frame(width: 110)
                }
                .buttonStyle(.borderedProminent)
                .tint(app.sessionColor)
                Button { app.skip() } label: { Image.lucide("skip-forward", size: 16).frame(width: 24) }
                    .help("Skip to next session").accessibilityLabel("Skip session")
            }
        }
        .controlSize(.large)
    }
}

struct SessionDots: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        let every = max(1, app.settings.longBreakEvery)
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                ForEach(0..<every, id: \.self) { i in
                    Circle()
                        .fill(i < app.cycleCount % (every + 1) ? app.color(for: .work) : Color.secondary.opacity(0.25))
                        .frame(width: 10, height: 10)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(app.cycleCount % (every + 1)) of \(every) sessions until long break. \(app.pomodorosToday) of \(app.settings.dailyGoal) pomodoros today.")
    }
}

struct TimerScreen: View {
    @EnvironmentObject var app: AppState
    @State private var showSessions = false
    @AppStorage("sidebarMode") private var sidebarMode = "full"

    var openTasks: [TaskItem] { app.tasks(.all, search: "", showDone: false, sort: .manual) }

    var currentPreset: String? {
        app.settings.presets.first { p in
            p.work == app.settings.workMinutes && p.shortBreak == app.settings.shortBreakMinutes
                && p.longBreak == app.settings.longBreakMinutes && p.longEvery == app.settings.longBreakEvery
        }?.name
    }

    var body: some View {
        ZStack {
            BackgroundLayer()
            ScrollView {
                VStack(spacing: 26) {
                    Picker("Session", selection: Binding(get: { app.kind }, set: { k in
                        if app.isIdle || confirm("Switch session type?", info: "The current session will end.") {
                            if !app.isIdle { app.reset() }
                            app.setKind(k)
                        }
                    })) {
                        ForEach(SessionKind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 360)

                    TimerDisplay(size: 300)
                    TimerControls()
                    if app.settings.showSessionDots { SessionDots() }

                    // What you're working on and how long: one quiet group under the timer.
                    VStack(spacing: 14) {
                        HStack(spacing: 14) {
                            Picker("Working on", selection: $app.activeTaskID) {
                                Text("No task").tag(UUID?.none)
                                ForEach(openTasks) { t in Text(t.title).tag(Optional(t.id)) }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 260)
                            .help("The task this session counts toward")
                            Menu {
                                ForEach(app.settings.presets) { p in Button(p.name) { app.apply(p) } }
                            } label: {
                                Text(currentPreset ?? "Custom timings")
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            .foregroundStyle(.secondary)
                            .help("Timer presets")
                        }
                        HStack(spacing: 8) {
                            ForEach(app.settings.quickStartMinutes, id: \.self) { m in
                                Button("\(Int(m)) min") { app.quickStart(m) }
                                    .accessibilityLabel("Quick start \(Int(m)) minute focus")
                            }
                            Button { app.startOpenSession() } label: { Label("Uninterrupted", lucide: "infinity", size: 12) }
                                .tint(app.openEnded ? app.sessionColor : nil)
                                .help("A study session with no pomodoro and no countdown — it counts up until you press Finish")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(30)
                .frame(maxWidth: .infinity)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            // With the sidebar hidden, Settings sits in the window's bottom-right corner: stay clear of it.
            DistractionButton().padding(14).padding(.trailing, sidebarMode == "hidden" ? 34 : 0)
        }
        .paneTitle("Timer")
        .paneToolbar {
            Button { showSessions.toggle() } label: { Label("Today's sessions", lucide: "list-ordered", size: 16) }
                .help("Today's sessions")
                .popover(isPresented: $showSessions, arrowEdge: .bottom) {
                    TodaySessionsPanel(inPopover: true).environmentObject(app)
                }
            Button { app.focusMode = true } label: { Label("Focus Mode", lucide: "eye-off", size: 16) }
                .help("Distraction-free mode")
            Button { app.toggleFullScreenTimer() } label: { Label("Full Screen", lucide: "maximize-2", size: 16) }
                .help("Full-screen timer")
        }
    }
}

// MARK: - Focus flower

enum FlowerDesign: String, CaseIterable {
    case cosmos = "Cosmos", daisy = "Daisy", tulip = "Tulip", poppy = "Poppy"
}

enum FlowerPalette {
    /// Soft preset colors. Settings store the name (or "Random", or a custom "#RRGGBB").
    static let presets: [(name: String, hex: String)] = [
        ("Lavender", "#B79CED"), ("White", "#F7F3EC"), ("Blush", "#F4B6C2"), ("Butter", "#F3D98B"),
        ("Sky", "#A7C7E7"), ("Peach", "#F8B996"), ("Mint", "#A8DDBF"),
    ]
    static func hex(for choice: String) -> String {
        if choice.hasPrefix("#") { return choice }
        if choice == "Random" { return presets.randomElement()!.hex }
        return presets.first { $0.name == choice }?.hex ?? presets[0].hex
    }
}

/// "Cosmos|#B79CED" ↔ design + color. Stored on each focus session so the garden remembers what grew.
func flowerParts(_ s: String?) -> (FlowerDesign, Color) {
    let p = (s ?? "").split(separator: "|").map(String.init)
    let d = p.first.flatMap(FlowerDesign.init(rawValue:)) ?? .cosmos
    return (d, Color(hex: p.count > 1 ? p[1] : FlowerPalette.presets[0].hex))
}

/// A simple, soft flower drawn with shapes. `progress` 0…1 grows it: sprout → stem → leaves → bud → bloom.
struct FlowerView: View {
    var progress: Double
    var design: FlowerDesign
    var color: Color
    var minimal = false
    var sway = false
    var wilted = false
    var reduceMotion = false
    @State private var swayOn = false

    private static let stemGreen = Color(hex: "#7FB77E")
    private static let leafGreen = Color(hex: "#96C98F")

    func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
    func ease(_ x: Double) -> Double { x * x * (3 - 2 * x) }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let p = clamp(progress)
            let headR = min(w * 0.5, h * 0.3) * (minimal ? 0.55 : 0.62)
            let base = CGPoint(x: w / 2, y: h - (minimal ? 1 : 4))
            let fullLen = h - headR * 2.1 - (minimal ? 1 : 4)
            let stemP = ease(clamp(p / 0.6))
            let top = CGPoint(x: w / 2 + (wilted ? w * 0.08 : 0), y: base.y - max(2, fullLen * stemP))
            let bloom = ease(clamp((p - 0.6) / 0.4))
            let bud = clamp((p - 0.45) / 0.15)
            let petal = wilted ? Color.gray.opacity(0.55) : color

            ZStack {
                if !minimal {
                    Ellipse().fill(Color.brown.opacity(0.22))
                        .frame(width: w * 0.5, height: 5)
                        .position(x: base.x, y: base.y + 1)
                }
                Path { path in
                    path.move(to: base)
                    path.addQuadCurve(to: top, control: CGPoint(x: w / 2 + w * 0.1, y: base.y - fullLen * stemP * 0.5))
                }
                .stroke(wilted ? Color.gray.opacity(0.6) : Self.stemGreen,
                        style: StrokeStyle(lineWidth: minimal ? 1.5 : max(2, w * 0.035), lineCap: .round))

                leaf(frac: 0.3, side: -1, grow: clamp((p - 0.18) / 0.15), w: w, base: base, len: fullLen)
                if !minimal {
                    leaf(frac: 0.55, side: 1, grow: clamp((p - 0.38) / 0.15), w: w, base: base, len: fullLen)
                }

                if bud > 0 {
                    head(r: headR, bloom: wilted ? 0.35 : bloom, color: petal)
                        .scaleEffect(0.3 + 0.7 * bud * (0.55 + 0.45 * bloom))
                        .rotationEffect(.degrees(wilted ? 115 : 0))
                        .position(top)
                }
            }
            .rotationEffect(.degrees(sway && !reduceMotion ? (swayOn ? 2.5 : -2.5) : 0), anchor: .bottom)
        }
        .onAppear {
            guard sway && !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) { swayOn = true }
        }
    }

    func leaf(frac: Double, side: CGFloat, grow: Double, w: CGFloat, base: CGPoint, len: CGFloat) -> some View {
        let lw = w * (minimal ? 0.28 : 0.3), lh = w * (minimal ? 0.1 : 0.13)
        return Ellipse()
            .fill(wilted ? Color.gray.opacity(0.45) : Self.leafGreen)
            .frame(width: lw, height: lh)
            .offset(x: side * lw / 2)
            .rotationEffect(.degrees(Double(side) * -30))
            .scaleEffect(grow, anchor: .center)
            .opacity(grow > 0 ? 1 : 0)
            .position(x: w / 2 + w * 0.03, y: base.y - len * frac)
    }

    /// The flower head, drawn around its own center. `bloom` 0 = closed bud, 1 = fully open.
    @ViewBuilder
    func head(r: CGFloat, bloom: Double, color: Color) -> some View {
        // Opaque petals (lighter tint → color) with an outline in a darker shade, so white flowers show on light backgrounds.
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .gray
        let light = Color(nsColor: ns.blended(withFraction: 0.35, of: .white) ?? ns)
        let fill = LinearGradient(colors: [light, color], startPoint: .top, endPoint: .bottom)
        let edge = Color(nsColor: ns.blended(withFraction: 0.35, of: .black) ?? ns).opacity(0.45)
        let spread = 0.25 + 0.75 * bloom
        switch design {
        case .tulip:
            let a = 6 + 24 * bloom
            ZStack {
                ForEach([-a, a, 0], id: \.self) { ang in
                    Ellipse().fill(fill).overlay(Ellipse().stroke(edge, lineWidth: 0.75))
                        .frame(width: r * 0.95, height: r * 1.7)
                        .offset(y: -r * 0.35)
                        .rotationEffect(.degrees(ang), anchor: .bottom)
                }
            }
            .frame(width: r * 2, height: r * 2)
        default:
            let n = design == .daisy ? 12 : design == .poppy ? 4 : 6
            let pw = design == .daisy ? r * 0.38 : design == .poppy ? r * 1.25 : r * 0.9
            let ph = design == .daisy ? r * 1.25 : design == .poppy ? r * 1.2 : r * 1.3
            let center = design == .poppy ? Color(hex: "#4A3F35") : Color(hex: "#F2C94C")
            ZStack {
                if !minimal { Circle().fill(Self.stemGreen).frame(width: r * 0.7, height: r * 0.7).offset(y: r * 0.35) }
                ForEach(0..<n, id: \.self) { i in
                    Group {
                        if minimal {
                            Circle().fill(color).overlay(Circle().stroke(edge, lineWidth: 0.75)).frame(width: pw * 0.8, height: pw * 0.8)
                        } else {
                            Ellipse().fill(fill).overlay(Ellipse().stroke(edge, lineWidth: 0.75)).frame(width: pw, height: ph)
                        }
                    }
                    .offset(y: -ph * 0.5 * spread)
                    .rotationEffect(.degrees(Double(i) * 360 / Double(n) + (design == .poppy ? 45 : 0)))
                }
                Circle().fill(center).frame(width: r * 0.5 * (0.6 + 0.4 * bloom), height: r * 0.5 * (0.6 + 0.4 * bloom))
                    .opacity(bloom > 0.15 ? 1 : 0)
            }
            .frame(width: r * 2, height: r * 2)
        }
    }
}

/// The flower that grows with the current focus session (and stays in bloom through the break).
struct GrowingFlower: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var clock: Clock
    var minimal = false
    var size: CGSize

    var body: some View {
        let s = app.settings
        let focusing = app.focusActive
        let showBloom = !focusing && app.kind != .work && app.lastBloom != nil && s.flowerStayDuringBreak
        if s.flowerEnabled && (focusing || showBloom) {
            let (design, color) = flowerParts(focusing ? app.currentFlower : app.lastBloom)
            // An uninterrupted session has no length, so its flower takes one focus-length to bloom.
            let p = focusing ? (app.openEnded ? min(1, -clock.remaining / max(60, app.duration(.work)))
                                              : (clock.total > 0 ? 1 - clock.remaining / clock.total : 0)) : 1
            FlowerView(progress: p, design: design, color: color, minimal: minimal,
                       sway: showBloom || (app.openEnded && p >= 1), reduceMotion: s.reduceMotion)
                .frame(width: size.width * s.uiScale, height: size.height * s.uiScale)
                .animation(s.reduceMotion ? nil : .easeInOut(duration: 1), value: p)
                .transition(.opacity.combined(with: .scale(scale: 0.6, anchor: .bottom)))
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityLabel(focusing ? "Focus flower, \(Int(min(1, max(0, p)) * 100)) percent grown" : "Focus flower in bloom")
        }
    }
}

// MARK: - Garden plots

enum Ripeness { case unripe, ripe, moldy }

/// The fruit a day's work grows: green until you mark the day, ripe red if it was productive, moldy if it wasn't.
struct FruitView: View {
    let ripeness: Ripeness

    var body: some View {
        GeometryReader { g in
            let d = min(g.size.width, g.size.height)
            let (light, base, dark): (Color, Color, Color) = {
                switch ripeness {
                case .ripe: (Color(hex: "#FF8A73"), Color(hex: "#E5484D"), Color(hex: "#A52A33"))
                case .unripe: (Color(hex: "#CFE59A"), Color(hex: "#9CC25B"), Color(hex: "#6B8F3A"))
                case .moldy: (Color(hex: "#A9A27A"), Color(hex: "#7F7A55"), Color(hex: "#4F4B36"))
                }
            }()
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [light, base, dark], center: UnitPoint(x: 0.34, y: 0.3), startRadius: 0, endRadius: d * 0.62))
                    .overlay(Circle().stroke(dark.opacity(0.55), lineWidth: max(0.5, d * 0.03)))
                    .scaleEffect(x: 1, y: ripeness == .moldy ? 0.9 : 0.94, anchor: .bottom)   // a bit squat; mold sags
                if ripeness == .moldy {
                    // fuzzy pale patches
                    ForEach(0..<4, id: \.self) { i in
                        let pts: [(CGFloat, CGFloat, CGFloat)] = [(-0.16, -0.08, 0.3), (0.17, 0.1, 0.24), (0.02, 0.24, 0.17), (0.2, -0.17, 0.13)]
                        Circle()
                            .fill(Color(hex: "#D5DDCB").opacity(0.9))
                            .overlay(Circle().stroke(Color(hex: "#8FA39A").opacity(0.7), style: StrokeStyle(lineWidth: max(0.5, d * 0.025), dash: [d * 0.03, d * 0.03])))
                            .frame(width: d * pts[i].2, height: d * pts[i].2)
                            .offset(x: d * pts[i].0, y: d * pts[i].1 + d * 0.05)
                    }
                } else {
                    Ellipse().fill(Color.white.opacity(0.5))
                        .frame(width: d * 0.2, height: d * 0.11)
                        .rotationEffect(.degrees(-32))
                        .offset(x: -d * 0.17, y: -d * 0.15)
                }
                // calyx: little green star on top
                ForEach(0..<5, id: \.self) { i in
                    Ellipse()
                        .fill(ripeness == .moldy ? Color(hex: "#7C8566") : Color(hex: "#5E9E55"))
                        .frame(width: d * 0.1, height: d * 0.26)
                        .offset(y: -d * 0.1)
                        .rotationEffect(.degrees(Double(i) * 72 + 36))
                        .scaleEffect(x: 1, y: 0.55)
                        .offset(y: -d * 0.4)
                }
            }
            .frame(width: d, height: d)
            .position(x: g.size.width / 2, y: g.size.height / 2)
        }
    }
}

/// One garden plot. A flower grows if you journaled; the fruit's size is the hours you put in; its color is how the day went.
struct PlotView: View {
    var flower: Double            // 0 = bare soil · ~0.4 = sprout · 1 = full bloom
    var design: FlowerDesign = .cosmos
    var color: Color = Color(hex: "#B79CED")
    var fruit: Double = 0         // 0 = none … 1 = full size
    var ripeness: Ripeness = .unripe
    var faded = false             // days that haven't happened yet

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let d = fruit > 0 ? min(w, h) * (0.24 + 0.3 * fruit) : 0
            ZStack {
                // soil
                Ellipse()
                    .fill(Color(hex: "#8A6A4B").opacity(faded ? 0.12 : 0.38))
                    .frame(width: w * 0.86, height: max(4, h * 0.13))
                    .position(x: w / 2, y: h - max(3, h * 0.075))
                if flower > 0 {
                    FlowerView(progress: flower, design: design, color: color)
                        .frame(width: w * 0.78, height: h * 0.96)
                        .position(x: w * (fruit > 0 ? 0.42 : 0.5), y: h * 0.48)
                }
                if fruit > 0 {
                    // The fruit hangs low on a short stalk beside the stem.
                    Path { p in
                        p.move(to: CGPoint(x: w * 0.46, y: h * 0.74))
                        p.addQuadCurve(to: CGPoint(x: w * 0.72, y: h - d * 0.95 - h * 0.03), control: CGPoint(x: w * 0.66, y: h * 0.6))
                    }
                    .stroke(Color(hex: "#7FB77E"), style: StrokeStyle(lineWidth: max(1, w * 0.025), lineCap: .round))
                    .opacity(flower > 0 ? 1 : 0)
                    FruitView(ripeness: ripeness)
                        .frame(width: d, height: d)
                        .position(x: w * 0.72, y: h - d / 2 - h * 0.05)
                }
            }
        }
    }
}

/// Settings section: pick a design and color, preview the growth.
struct FlowerSettings: View {
    @EnvironmentObject var app: AppState
    @State private var preview = 0.8

    var body: some View {
        let s = $app.settings
        let colorHex = app.settings.flowerColor == "Random" ? FlowerPalette.presets[0].hex : FlowerPalette.hex(for: app.settings.flowerColor)
        Section {
            Toggle("Grow a flower during focus sessions", isOn: s.flowerEnabled)
            HStack(spacing: 10) {
                Text("Design")
                Spacer()
                ForEach(FlowerDesign.allCases, id: \.self) { d in
                    designButton(d.rawValue, design: d, hex: colorHex)
                }
                designButton("Random", design: nil, hex: colorHex)
            }
            HStack(spacing: 6) {
                Text("Color")
                Spacer()
                ForEach(FlowerPalette.presets, id: \.name) { c in
                    Button { app.settings.flowerColor = c.name } label: {
                        Circle().fill(Color(hex: c.hex)).frame(width: 18, height: 18)
                            .overlay(Circle().stroke(Color.primary.opacity(0.25), lineWidth: 0.5))
                            .overlay(Circle().stroke(Color.primary, lineWidth: app.settings.flowerColor == c.name ? 2 : 0).padding(-3))
                    }
                    .buttonStyle(.plain).help(c.name).accessibilityLabel(c.name)
                }
                Button { app.settings.flowerColor = "Random" } label: {
                    Image.lucide("shuffle").frame(width: 18, height: 18)
                        .overlay(Circle().stroke(Color.primary, lineWidth: app.settings.flowerColor == "Random" ? 2 : 0).padding(-3))
                }
                .buttonStyle(.plain).help("Random each session").accessibilityLabel("Random color")
                ColorPicker("Custom color", selection: Binding(get: { Color(hex: colorHex) }, set: { app.settings.flowerColor = $0.hex }),
                            supportsOpacity: false).labelsHidden()
            }
            Toggle("Keep the bloom showing during the break", isOn: s.flowerStayDuringBreak)
            HStack(alignment: .bottom, spacing: 24) {
                let (d, _) = flowerParts((app.settings.flowerDesign == "Random" ? "Cosmos" : app.settings.flowerDesign) + "|" + colorHex)
                VStack {
                    FlowerView(progress: preview, design: d, color: Color(hex: colorHex)).frame(width: 90, height: 120)
                    Text("Sidebar / corner").font(.app(size: 11 * AppState.shared.settings.uiScale)).foregroundStyle(.secondary)
                }
                VStack {
                    FlowerView(progress: preview, design: d, color: Color(hex: colorHex), minimal: true).frame(width: 34, height: 50)
                    Text("Icons-only").font(.app(size: 11 * AppState.shared.settings.uiScale)).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading) {
                    Text("Preview growth")
                    Slider(value: $preview, in: 0...1)
                }
            }
        } header: { Text("Flowers") } footer: {
            Text("This design and color is used for the flower on each day's plot, and for the one that grows in the sidebar during a focus session (a minimal one when the sidebar shows icons only, or in the bottom-left corner when it's hidden). “Random” gives each day its own.")
        }
    }

    func designButton(_ name: String, design: FlowerDesign?, hex: String) -> some View {
        let selected = app.settings.flowerDesign == name
        return Button { app.settings.flowerDesign = name } label: {
            VStack(spacing: 2) {
                if let design {
                    FlowerView(progress: 1, design: design, color: Color(hex: hex)).frame(width: 30, height: 40)
                } else {
                    Image.lucide("shuffle", size: 18).frame(width: 30, height: 40)
                }
                Text(name).font(.app(size: 10 * AppState.shared.settings.uiScale))
            }
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.2) : Color.clear))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name) design")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Garden journal

func dayKey(_ d: Date) -> String {
    let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
}

func dayFromKey(_ k: String) -> Date? {
    let p = k.split(separator: "-").compactMap { Int($0) }
    guard p.count == 3 else { return nil }
    return Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
}

/// A day's plot, drawn from its summary.
struct DayPlot: View {
    @EnvironmentObject var app: AppState
    let day: Date
    let summary: AppState.DaySummary

    var body: some View {
        let (design, color) = app.plotFlower(for: day)
        let fruit = app.fruitSize(hours: summary.hours)
        PlotView(flower: summary.journaled ? 1 : (fruit > 0 ? 0.42 : 0),
                 design: design, color: color,
                 fruit: summary.mark != nil ? max(0.12, fruit) : fruit,   // a marked day always shows at least a tiny fruit
                 ripeness: summary.ripeness,
                 faded: day > app.today)
    }
}

/// "Was this day productive?" Click the selected answer again to clear it.
struct DayMarkPicker: View {
    @EnvironmentObject var app: AppState
    let day: Date

    var body: some View {
        let mark = app.data.dayMarks[dayKey(day)]
        HStack(spacing: 5) {
            chip("Productive", "thumbs-up", "productive", Color(hex: "#30A46C"), mark)
            chip("Unproductive", "thumbs-down", "unproductive", Color(hex: "#8A8552"), mark)
        }
    }

    func chip(_ title: String, _ icon: String, _ value: String, _ color: Color, _ mark: String?) -> some View {
        let on = mark == value
        return Button {
            withAnimation(app.motion) {
                app.setMark(on ? nil : value, for: day)
            }
        } label: {
            Label(title, lucide: icon, size: 12)
                .font(.app(size: 11 * app.settings.uiScale, weight: on ? .semibold : .regular))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .foregroundStyle(on ? Color.white : Color.secondary)
                .background(Capsule().fill(on ? color : Color.secondary.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .help(on ? "Click again to clear" : "Mark this day as \(title.lowercased())")
        .accessibilityLabel("\(title) day")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The front page. Each day is a garden plot with what you did, how it went, and a note.
/// It works whether or not you used the timer: mark the day, log your hours, write a line.
struct JournalView: View {
    @EnvironmentObject var app: AppState
    @State private var daysShown = 30
    @AppStorage("gardenJournalOnly") private var journalOnly = false

    /// Days with any activity (plus today and any day opened from Statistics), newest first.
    var days: [Date] {
        var set = Set(app.daySummaries().keys)
        for s in app.data.sessions where s.kind != .work { set.insert(app.journalDay(s.start)) }
        set.insert(app.today)
        if let f = app.gardenFocusDay { set.insert(f) }
        return set.sorted(by: >)
    }

    /// Days that have a written journal entry, newest first.
    var noteDays: [Date] { app.daySummaries().filter { $0.value.hasNote }.keys.sorted(by: >) }

    var body: some View {
        let streak = app.journalStreak
        let todayDone = app.summary(app.today).journaled
        VStack(spacing: 0) {
            if journalOnly { entriesList } else { gardenList }
        }
        .paneTitle("Garden")
        .paneToolbar {
            HStack(spacing: 5) {
                Image.lucide("flame", size: 12)
                Text(streak.current > 0 ? "\(streak.current)-day streak" : "No streak yet")
                    .contentTransition(.numericText())
            }
            .font(.app(size: 12 * app.settings.uiScale))
            .foregroundStyle(streak.current > 0 ? Color.orange.opacity(0.85) : Color.secondary)
            .help(todayDone ? "Journal streak · today's done · best \(streak.best)" : "Journal streak · today's still open · best \(streak.best)")
            Toggle(isOn: $journalOnly) {
                Text("Entries only").font(.app(size: 12 * app.settings.uiScale)).foregroundStyle(.secondary)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .help("Only show days you wrote a journal entry")
        }
    }

    var gardenList: some View {
        let all = days
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(all.prefix(daysShown), id: \.self) { d in
                        DayGardenCard(day: d)
                            .overlay(RoundedRectangle(cornerRadius: 14)
                                .stroke(Color.accentColor.opacity(app.gardenFocusDay == d ? 0.8 : 0), lineWidth: 2))
                            .id(d)
                    }
                    if all.count > daysShown {
                        Button("Show older days") { daysShown += 30 }.frame(maxWidth: .infinity)
                    }
                }
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 18).padding(.bottom, 18).padding(.top, 8)
            }
            .onAppear { reveal(all, proxy) }
            .onChange(of: app.gardenFocusDay) { reveal(days, proxy) }
        }
    }

    /// Scroll to the day picked in Statistics (loading older days if needed).
    func reveal(_ all: [Date], _ proxy: ScrollViewProxy) {
        guard let f = app.gardenFocusDay, let idx = all.firstIndex(of: f) else { return }
        if idx >= daysShown { daysShown = idx + 1 }
        DispatchQueue.main.async {
            withAnimation(app.motion) { proxy.scrollTo(f, anchor: .top) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { if app.gardenFocusDay == f { app.gardenFocusDay = nil } }
        }
    }

    /// Compact list of written entries, grouped by month.
    var entriesList: some View {
        let entries = noteDays
        let months = Dictionary(grouping: entries) { Calendar.current.dateInterval(of: .month, for: $0)!.start }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 14, pinnedViews: [.sectionHeaders]) {
                if entries.isEmpty {
                    Text("No journal entries yet. Write in a day's notes and it'll show up here.")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 40)
                }
                ForEach(months.keys.sorted(by: >), id: \.self) { m in
                    Section {
                        ForEach(months[m]!, id: \.self) { d in
                            JournalEntryRow(day: d) {
                                journalOnly = false
                                app.gardenFocusDay = d
                            }
                        }
                    } header: {
                        Text(m.formatted(.dateTime.month(.wide).year()))
                            .font(.app(size: 12 * app.settings.uiScale, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                            .background(.background)
                    }
                }
            }
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 18).padding(.bottom, 18).padding(.top, 8)
        }
    }
}

/// One journal entry in the “Entries only” list.
struct JournalEntryRow: View {
    @EnvironmentObject var app: AppState
    let day: Date
    var open: () -> Void
    @State private var hover = false

    var body: some View {
        let sum = app.summary(day)
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                Text(day.formatted(.dateTime.day())).font(.app(size: 18 * app.settings.uiScale, weight: .semibold))
                Text(day.formatted(.dateTime.weekday(.abbreviated))).font(.app(size: 10 * app.settings.uiScale)).foregroundStyle(.secondary)
            }
            .frame(width: 34 * app.settings.uiScale)
            VStack(alignment: .leading, spacing: 4) {
                Text(app.data.dayNotes[dayKey(day)] ?? "")
                    .font(.app(size: 13 * app.settings.uiScale))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    if let m = sum.mark {
                        Label(m == "productive" ? "Productive" : "Unproductive",
                              lucide: m == "productive" ? "thumbs-up" : "thumbs-down", size: 11)
                            .foregroundStyle(m == "productive" ? Color(hex: "#30A46C") : Color(hex: "#8A8552"))
                    }
                    if sum.hours >= 1.0 / 60 { Text("\(fmtMinutes(sum.hours * 60)) worked") }
                }
                .font(.app(size: 10 * app.settings.uiScale)).foregroundStyle(.secondary)
            }
            Button(action: open) { Image.lucide("circle-arrow-out-up-right") }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .opacity(hover ? 1 : 0.35)
                .help("Open this day in the Garden")
                .accessibilityLabel("Open \(day.formatted(date: .complete, time: .omitted)) in the Garden")
        }
        .padding(.vertical, 8).padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(hover ? 0.09 : 0.05)))
        .onHover { hover = $0 }
    }
}

struct DayGardenCard: View {
    @EnvironmentObject var app: AppState
    let day: Date

    enum Entry: Identifiable {
        case session(SessionRecord), distraction(Distraction)
        var id: UUID { switch self { case .session(let s): s.id; case .distraction(let d): d.id } }
        var time: Date { switch self { case .session(let s): s.start; case .distraction(let d): d.date } }
    }

    var hoursBinding: Binding<Double> {
        let key = dayKey(day)
        return Binding(get: { app.data.dayHours[key] ?? 0 },
                       set: { v in
                           let n: Double? = v > 0 ? min(24, (v * 100).rounded() / 100) : nil
                           if app.data.dayHours[key] != n { app.data.dayHours[key] = n }
                       })
    }

    var body: some View {
        let cal = Calendar.current
        let (start, next) = app.dayRange(day)
        let sum = app.summary(day)
        let sessions = app.data.sessions.filter { $0.start >= start && $0.start < next }.sorted { $0.start < $1.start }
        let distractions = app.data.distractions.filter { $0.date >= start && $0.date < next }
        let done = app.data.tasks.filter { !$0.isEvent && ($0.completedAt.map { $0 >= start && $0 < next } ?? false) }
        let flips = app.data.coinFlips.filter { $0.date >= start && $0.date < next }.sorted { $0.date < $1.date }
        let entries = (sessions.map(Entry.session) + distractions.map(Entry.distraction)).sorted { $0.time < $1.time }
        let away = distractions.reduce(0) { $0 + $1.minutes }
        let isToday = day == app.today
        let isYesterday = cal.date(byAdding: .day, value: -1, to: app.today) == day
        let small = Font.app(size: 11 * app.settings.uiScale)
        let key = dayKey(day)

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                // The day's plot
                DayPlot(day: day, summary: sum)
                    .frame(width: 66 * app.settings.uiScale, height: 80 * app.settings.uiScale)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(hex: "#96C98F").opacity(0.12)))
                    .help(plotHelp(sum))
                    .accessibilityElement()
                    .accessibilityLabel(plotHelp(sum))

                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(isToday ? "Today" : isYesterday ? "Yesterday" : day.formatted(.dateTime.weekday(.wide)))
                            .font(.app(size: 17 * app.settings.uiScale, weight: .semibold))
                        Text(day.formatted(.dateTime.month(.wide).day().year())).foregroundStyle(.secondary)
                        if isToday && !cal.isDateInToday(day) {
                            // Past midnight, but the journal day hasn't rolled over yet.
                            Text("open until \(app.settings.dayStartHour) AM").font(small).foregroundStyle(.tertiary)
                        }
                        Spacer()
                        DayMarkPicker(day: day)
                    }
                    HStack(spacing: 14) {
                        Label(fmtMinutes(sum.hours * 60) + " worked", lucide: "clock", size: 12)
                            .contentTransition(.numericText())
                            .help("Timer \(fmtMinutes(sum.timedMin)) + logged by hand \(fmtMinutes(sum.manualHours * 60))")
                        if sum.pomodoros > 0 { Label("\(sum.pomodoros) pomodoro\(sum.pomodoros == 1 ? "" : "s")", lucide: "timer", size: 12) }
                        if sum.openSessions > 0 { Label("\(sum.openSessions) uninterrupted", lucide: "infinity", size: 12) }
                        Label("\(done.count) done", lucide: "circle-check", size: 12)
                        if !distractions.isEmpty {
                            Label("\(distractions.count) distraction\(distractions.count == 1 ? "" : "s")" + (away >= 1 ? " · \(fmtMinutes(away))" : ""),
                                  lucide: "hand", size: 12)
                        }
                    }
                    .font(small).foregroundStyle(.secondary)
                    .lineLimit(1)
                    // Hours that never went through the timer
                    HStack(spacing: 6) {
                        Text("Worked without the timer:").foregroundStyle(.secondary)
                        TextField("0", value: hoursBinding, format: .number.precision(.fractionLength(0...2)))
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 52 * app.settings.uiScale)
                            .accessibilityLabel("Hours worked without the timer")
                        Text("h").foregroundStyle(.secondary)
                        Stepper("", value: hoursBinding, in: 0...24, step: 0.5).labelsHidden()
                    }
                    .font(small)
                    .controlSize(.small)
                    .help("Add hours you worked without starting a session. They count toward the day's fruit and Statistics.")
                }
            }

            // Timeline of sessions and distractions
            if !entries.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(entries) { e in
                        switch e {
                        case .session(let s): JournalSessionRow(record: s)
                        case .distraction(let d): JournalDistractionRow(item: d)
                        }
                    }
                }
            }

            // What got finished
            if !done.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Got done").font(.app(size: 12 * app.settings.uiScale, weight: .semibold))
                    ForEach(done) { t in
                        Label(t.title, lucide: "circle-check")
                            .foregroundStyle(.primary)
                    }
                }
            }

            DayNoteEditor(key: key, placeholder: isToday ? "How did today go?" : "How did this day go?",
                          label: "Notes for \(day.formatted(date: .complete, time: .omitted))")

            // A footnote, not a headline: what the coin said.
            if !flips.isEmpty {
                Label(coinLine(flips), lucide: "coins", size: 11)
                    .font(.app(size: 10 * app.settings.uiScale))
                    .foregroundStyle(.tertiary)
                    .help(flips.map { "\($0.date.formatted(date: .omitted, time: .shortened)) \(coinWord($0.result))" }.joined(separator: "\n"))
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.18)))
    }

    func coinWord(_ r: String) -> String { r == "W" ? "work" : r == "R" ? "relax" : "landed on its edge" }

    func coinLine(_ flips: [CoinFlipRecord]) -> String {
        if flips.count <= 4 { return "Coin: " + flips.map { coinWord($0.result) }.joined(separator: " · ") }
        let w = flips.filter { $0.result == "W" }.count, r = flips.filter { $0.result == "R" }.count, e = flips.count - w - r
        return "Coin flipped \(flips.count) times: \(w) work · \(r) relax" + (e > 0 ? " · \(e) on its edge" : "")
    }

    func plotHelp(_ s: AppState.DaySummary) -> String {
        var parts = [s.journaled ? "Journaled, so a flower grew" : "No journal entry yet, so no flower"]
        if s.hours >= 1.0 / 12 { parts.append("fruit sized for \(fmtMinutes(s.hours * 60)) of work") }
        parts.append(s.mark == "productive" ? "ripe: marked productive" : s.mark == "unproductive" ? "moldy: marked unproductive" : "not marked yet")
        return parts.joined(separator: " · ")
    }
}

/// A day's journal note. Typing stays local and is saved a moment after you pause,
/// so a keystroke doesn't redraw the whole Garden and recount every statistic.
struct DayNoteEditor: View {
    @EnvironmentObject var app: AppState
    let key: String
    let placeholder: String
    let label: String
    @State private var text = ""
    @State private var pending: DispatchWorkItem?

    var body: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .font(.app(size: 13 * app.settings.uiScale))
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 70)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.07)))
                .accessibilityLabel(label)
            if text.isEmpty {
                Text(placeholder)
                    .foregroundStyle(.tertiary).padding(.horizontal, 11).padding(.vertical, 6)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { text = app.data.dayNotes[key] ?? "" }
        .onChange(of: text) { schedule() }
        .onChange(of: app.data.dayNotes[key]) { _, new in
            // Picked up from elsewhere (another Mac, an import) while nothing is waiting to be saved here.
            if pending == nil, (new ?? "") != text { text = new ?? "" }
        }
        .onReceive(NotificationCenter.default.publisher(for: .flushEdits)) { _ in commit() }
        .onDisappear(perform: commit)
    }

    func schedule() {
        pending?.cancel()
        let w = DispatchWorkItem { commit() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    func commit() {
        pending?.cancel()
        pending = nil
        let v: String? = text.isEmpty ? nil : text
        if app.data.dayNotes[key] != v { app.data.dayNotes[key] = v }
    }
}

struct JournalSessionRow: View {
    @EnvironmentObject var app: AppState
    let record: SessionRecord
    @State private var editing = false
    @State private var hover = false

    var body: some View {
        let r = record
        let isFocus = r.kind == .work
        let task = app.data.tasks.first { $0.id == r.taskID }?.title
        let small = Font.app(size: 11 * app.settings.uiScale)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Circle().fill(app.color(for: r.kind)).frame(width: 7, height: 7)
                Text(r.start.formatted(date: .omitted, time: .shortened)).monospacedDigit()
                    .frame(width: 70 * app.settings.uiScale, alignment: .leading)
                    .foregroundStyle(isFocus ? .primary : .secondary)
                Text(r.label)
                    .foregroundStyle(isFocus ? .primary : .secondary)
                Text(fmtMinutes(r.minutes)).monospacedDigit().foregroundStyle(.secondary)
                if !r.completed { Text(r.isOpen ? "not finished" : "ended early").font(small).foregroundStyle(.secondary) }
                if let task { Text("· \(task)").lineLimit(1).foregroundStyle(.secondary) }
                Spacer()
                if isFocus {
                    Image.lucide("square-pen").foregroundStyle(.secondary).opacity(hover ? 1 : 0)
                        .accessibilityHidden(true)
                }
            }
            if let n = r.notes, !n.isEmpty {
                Text(n).font(small).foregroundStyle(.secondary)
                    .padding(.leading, 85 * app.settings.uiScale)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 3).padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(hover ? Color.secondary.opacity(0.08) : Color.clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { editing = true }
        .popover(isPresented: $editing, arrowEdge: .trailing) {
            SessionNotesView(title: "\(r.label) · \(r.start.formatted(date: .omitted, time: .shortened))–\(r.end.formatted(date: .omitted, time: .shortened))",
                             task: task,
                             notes: Binding(get: { app.data.sessions.first { $0.id == r.id }?.notes ?? "" },
                                            set: { v in if let i = app.data.sessions.firstIndex(where: { $0.id == r.id }) { app.data.sessions[i].notes = v.isEmpty ? nil : v } }))
                .environmentObject(app)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Edit notes for this session")
    }
}

struct JournalDistractionRow: View {
    @EnvironmentObject var app: AppState
    let item: Distraction
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            Image.lucide("hand", size: 12).foregroundStyle(.secondary).frame(width: 12)
            Text(item.date.formatted(date: .omitted, time: .shortened)).monospacedDigit()
                .frame(width: 70 * app.settings.uiScale, alignment: .leading).foregroundStyle(.secondary)
            Text("Distraction").foregroundStyle(.orange)
            Text(item.minutes >= 1 ? fmtMinutes(item.minutes) : "brief").monospacedDigit().foregroundStyle(.secondary)
            if !item.note.isEmpty { Text("· \(item.note)").lineLimit(1).foregroundStyle(.secondary) }
            Spacer()
            Button { app.data.distractions.removeAll { $0.id == item.id } } label: { Image.lucide("x", size: 12) }
                .buttonStyle(.borderless).foregroundStyle(.secondary).opacity(hover ? 1 : 0)
                .accessibilityLabel("Delete distraction")
        }
        .padding(.vertical, 3).padding(.horizontal, 4)
        .onHover { hover = $0 }
        .accessibilityElement(children: .combine)
    }
}

/// "Log a distraction": how long you were away (0 = just a moment) and, optionally, what happened.
/// Small ✋ button (bottom-right of the Timer page) that opens the distraction prompt.
struct DistractionButton: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        Button { app.showDistractionSheet = true } label: {
            Image.lucide("hand", size: 16)
                .frame(width: 34 * app.settings.uiScale, height: 34 * app.settings.uiScale)
                .background(Circle().fill(.regularMaterial))
                .overlay(Circle().stroke(Color.secondary.opacity(0.25)))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Log a distraction or time away (⇧⌘X)")
        .accessibilityLabel("Log distraction")
        .popover(isPresented: $app.showDistractionSheet, arrowEdge: .top) {
            DistractionSheet(close: { app.showDistractionSheet = false }).environmentObject(app)
        }
    }
}

struct DistractionSheet: View {
    @EnvironmentObject var app: AppState
    var close: () -> Void
    private func dismiss() { close() }
    @State private var minutes = 0
    @State private var note = ""
    @FocusState private var noteFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Log a distraction", lucide: "hand", size: 16).font(.app(size: 15 * app.settings.uiScale, weight: .semibold))
            VStack(alignment: .leading, spacing: 6) {
                Text("How long were you away?").foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach([0, 1, 2, 5, 10, 15, 30], id: \.self) { m in
                        Button(m == 0 ? "Brief" : "\(m)m") { minutes = m }
                            .buttonStyle(.bordered)
                            .tint(minutes == m ? Color.accentColor : nil)
                    }
                }
                HStack {
                    TextField("Minutes", value: $minutes, format: .number)
                        .frame(width: 60).multilineTextAlignment(.trailing)
                    Stepper("minutes", value: $minutes, in: 0...600)
                }
            }
            TextField("What pulled you away? (optional)", text: $note)
                .textFieldStyle(.roundedBorder)
                .focused($noteFocused)
                .onSubmit(save)
            HStack {
                if app.focusActive {
                    Text("Logged against the current focus session").font(.app(size: 11 * app.settings.uiScale)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Log", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { noteFocused = true }
    }

    func save() {
        app.logDistraction(minutes: Double(max(0, minutes)), note: note.trimmingCharacters(in: .whitespaces))
        dismiss()
    }
}

// MARK: - Today's sessions panel

/// Collapsible list of today's sessions (top-right of the Timer). Click one to write notes about it.
struct TodaySessionsPanel: View {
    @EnvironmentObject var app: AppState
    @AppStorage("showTodaySessions") private var expandedSetting = false
    var inPopover = false
    var expanded: Bool { inPopover || expandedSetting }

    var body: some View {
        let (s, e) = app.todayRange
        let sessions = app.data.sessions.filter { $0.start >= s && $0.start < e }.sorted { $0.start < $1.start }
        let focus = sessions.filter { $0.kind == .work }
        VStack(alignment: .leading, spacing: 6) {
            if inPopover {
                HStack {
                    Text("Today's sessions").font(.app(size: 14 * app.settings.uiScale, weight: .semibold))
                    Spacer()
                    Text("\(sessions.count)").foregroundStyle(.secondary).monospacedDigit()
                }
            } else {
            Button {
                withAnimation(app.motion) { expandedSetting.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image.lucide("chevron-right", size: 12)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundStyle(.secondary)
                    Text(expanded ? "Hide today's sessions" : "Show today's sessions")
                    Spacer()
                    Text("\(sessions.count)").foregroundStyle(.secondary).monospacedDigit()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? "Hide today's sessions" : "Show today's sessions, \(sessions.count) so far")
            }
            if expanded {
                Divider()
                if sessions.isEmpty && app.isIdle {
                    Text("No sessions yet today").foregroundStyle(.secondary).padding(.vertical, 4)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(sessions) { r in SessionLine(record: r) }
                            if !app.isIdle { LiveSessionLine() }
                        }
                    }
                    .frame(maxHeight: 340)
                    Divider()
                    Text("Worked \(fmtMinutes(focus.reduce(0) { $0 + $1.minutes })) · \(focus.filter { $0.completed && !$0.isOpen }.count) pomodoros · click a session to add notes")
                        .font(.app(size: 10.5 * app.settings.uiScale))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(inPopover ? 14 : 10)
        .frame(width: (inPopover ? 300 : 270) * app.settings.uiScale)
        .background(inPopover ? nil : RoundedRectangle(cornerRadius: 12).fill(.regularMaterial))
        .overlay(inPopover ? nil : RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.2)))
    }
}

struct SessionLine: View {
    @EnvironmentObject var app: AppState
    let record: SessionRecord
    @State private var showNotes = false
    @State private var hover = false

    var body: some View {
        let r = record
        let hasNotes = !(r.notes ?? "").isEmpty
        HStack(spacing: 8) {
            Circle().fill(app.color(for: r.kind)).frame(width: 7, height: 7)
            Text(r.start.formatted(date: .omitted, time: .shortened)).monospacedDigit()
                .frame(width: 66 * app.settings.uiScale, alignment: .leading)
            Text(r.label)
                .foregroundStyle(r.kind == .work ? .primary : .secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if hasNotes { Image.lucide("notepad-text", size: 12).foregroundStyle(.secondary).accessibilityLabel("Has notes") }
            Text(fmtMinutes(r.minutes)).monospacedDigit().foregroundStyle(.secondary)
            Image.lucide(r.completed ? "check" : "x", size: 11)
                .foregroundStyle(r.completed ? Color.green : Color.secondary)
                .accessibilityLabel(r.completed ? "Completed" : "Ended early")
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(hover || showNotes ? Color.secondary.opacity(0.12) : Color.clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { showNotes = true }
        .popover(isPresented: $showNotes, arrowEdge: .leading) {
            SessionNotesView(title: "\(r.label) · \(r.start.formatted(date: .omitted, time: .shortened))–\(r.end.formatted(date: .omitted, time: .shortened))",
                             task: app.data.tasks.first { $0.id == r.taskID }?.title,
                             notes: Binding(get: { app.data.sessions.first { $0.id == r.id }?.notes ?? "" },
                                            set: { v in if let i = app.data.sessions.firstIndex(where: { $0.id == r.id }) { app.data.sessions[i].notes = v.isEmpty ? nil : v } }))
                .environmentObject(app)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens notes for this session")
    }
}

struct LiveSessionLine: View {
    @EnvironmentObject var app: AppState
    @State private var showNotes = false

    var body: some View {
        let start = app.sessionStart ?? Date()
        HStack(spacing: 8) {
            Circle().fill(app.sessionColor).frame(width: 7, height: 7)
            Text(start.formatted(date: .omitted, time: .shortened)).monospacedDigit()
                .frame(width: 66 * app.settings.uiScale, alignment: .leading)
            Text(app.openEnded ? "Uninterrupted" : app.kind == .work ? "Focus" : "Break")
            Spacer(minLength: 4)
            if !app.liveNotes.isEmpty { Image.lucide("notepad-text", size: 12).foregroundStyle(.secondary) }
            Text(app.running ? "now" : "paused")
                .foregroundStyle(app.sessionColor)
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(app.sessionColor.opacity(0.12)))
        .contentShape(Rectangle())
        .onTapGesture { showNotes = true }
        .popover(isPresented: $showNotes, arrowEdge: .leading) {
            SessionNotesView(title: "\(app.openEnded ? "Uninterrupted" : app.kind.title) · started \(start.formatted(date: .omitted, time: .shortened)) · in progress",
                             task: app.activeTask?.title,
                             notes: $app.liveNotes)
                .environmentObject(app)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

struct SessionNotesView: View {
    @EnvironmentObject var app: AppState
    let title: String
    let task: String?
    @Binding var notes: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.app(size: 13 * app.settings.uiScale, weight: .semibold))
            if let task { Label(task, lucide: "list-checks").foregroundStyle(.secondary) }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $notes)
                    .font(.app(size: 13 * app.settings.uiScale))
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                if notes.isEmpty {
                    Text("What did you get done? Tasks you complete during a focus session are added here automatically.")
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 150)
        }
        .padding(12)
        .frame(width: 320)
    }
}

struct FocusView: View {
    @EnvironmentObject var app: AppState
    @State private var hover = false

    var body: some View {
        GeometryReader { g in
            ZStack {
                Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
                BackgroundLayer()
                VStack(spacing: 30) {
                    Spacer()
                    TimerDisplay(size: min(g.size.width, g.size.height) * 0.62)
                    TimerControls().opacity(!app.settings.focusHideControls || hover ? 1 : 0.08)
                    Spacer()
                }
                VStack {
                    HStack {
                        Spacer()
                        Button { app.exitFocusMode() } label: { Label("Exit Focus", lucide: "x") }
                            .keyboardShortcut(.escape, modifiers: [])
                            .opacity(!app.settings.focusHideControls || hover ? 1 : 0.08)
                    }
                    Spacer()
                }
                .padding()
            }
        }
        .overlay(alignment: .bottomLeading) {
            GrowingFlower(size: CGSize(width: 130, height: 170)).padding(20)
        }
        .onHover { h in withAnimation(app.settings.reduceMotion ? nil : .easeOut(duration: 0.2)) { hover = h } }
    }
}

// MARK: - Notes

/// A plain-text editor that styles the first line as the note's title, like Notes on the Mac.
struct NoteEditor: NSViewRepresentable {
    @Binding var text: String
    var noteID: UUID
    var scale: Double
    var focusToken: Int

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        guard let tv = scroll.documentView as? NSTextView else { return scroll }
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.textContainerInset = NSSize(width: 24, height: 16)
        tv.string = text
        context.coordinator.shownID = noteID
        context.coordinator.shownScale = scale
        context.coordinator.focusToken = focusToken
        context.coordinator.style(tv)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        let c = context.coordinator
        let switched = c.shownID != noteID
        if switched { c.flush(deferred: true) }   // the previous note keeps its last keystrokes
        c.parent = self
        // While keystrokes are waiting to be saved, the text view is ahead of `text`, so don't overwrite it.
        if (tv.string != text && c.pending == nil) || switched || c.shownScale != scale {
            if tv.string != text {
                tv.string = text
                c.undo.removeAllActions()   // its history described the old text
            }
            c.shownScale = scale
            c.style(tv)
        }
        if switched {
            c.shownID = noteID
            c.undo.removeAllActions()
            tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            tv.scrollToBeginningOfDocument(nil)
        }
        if c.focusToken != focusToken {
            c.focusToken = focusToken
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) { coordinator.flush() }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoteEditor
        var shownID: UUID?
        var shownScale = 1.0
        var focusToken = 0
        /// Typing is saved a moment after you pause, so each keystroke doesn't re-sort and redraw the note list.
        var pending: DispatchWorkItem?
        /// The note's own undo history, apart from the window's, so ⌘Z here only ever touches this text.
        let undo = UndoManager()
        private var save: (() -> Void)?
        private var observer: NSObjectProtocol?

        init(_ p: NoteEditor) {
            parent = p
            super.init()
            observer = NotificationCenter.default.addObserver(forName: .flushEdits, object: nil, queue: .main) { [weak self] _ in self?.flush() }
        }
        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            if !tv.hasMarkedText() { style(tv) }
            let binding = parent.$text     // this note's binding, even if another note is selected before it saves
            save = { [weak tv] in
                guard let s = tv?.string, binding.wrappedValue != s else { return }
                binding.wrappedValue = s
            }
            pending?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.flush() }
            pending = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
        }

        /// Writes any waiting keystrokes. `deferred` waits for the current screen update to finish first.
        func flush(deferred: Bool = false) {
            pending?.cancel()
            pending = nil
            guard let save else { return }
            self.save = nil
            if deferred { DispatchQueue.main.async(execute: save) } else { save() }
        }

        func textViewDidChangeSelection(_ n: Notification) {
            guard let tv = n.object as? NSTextView, !tv.hasMarkedText() else { return }
            setTyping(tv)
        }

        var bodyFont: NSFont { AppFont.ns(15 * parent.scale) }
        var titleFont: NSFont { AppFont.ns(24 * parent.scale, weight: .semibold) }
        var paragraph: NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.lineSpacing = 3
            p.paragraphSpacing = 5
            return p
        }

        /// First paragraph = title, everything else = body.
        func style(_ tv: NSTextView) {
            guard let storage = tv.textStorage else { return }
            let s = storage.string as NSString
            storage.beginEditing()
            storage.setAttributes([.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph],
                                  range: NSRange(location: 0, length: s.length))
            let first = s.paragraphRange(for: NSRange(location: 0, length: 0))
            if first.length > 0 { storage.addAttribute(.font, value: titleFont, range: first) }
            storage.endEditing()
            setTyping(tv)
        }

        func setTyping(_ tv: NSTextView) {
            let s = tv.string as NSString
            let first = s.paragraphRange(for: NSRange(location: 0, length: 0))
            let caret = tv.selectedRange().location
            // In the title unless the caret is past the first line break.
            let firstEndsWithBreak = first.length > 0 && s.substring(with: first).last?.isNewline == true
            let inTitle = caret < first.length || (caret == first.length && !firstEndsWithBreak)
            tv.typingAttributes = [.font: inTitle ? titleFont : bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
        }
    }
}

/// Notes, in the style of the Mac's Notes app: a list on the left, the note on the right. The first line is the title.
struct NotesView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.inSidePane) private var inSidePane
    @Environment(\.inlineControls) private var inlineControls
    @AppStorage("selectedNote") private var selectedRaw = ""
    @State private var search = ""
    @State private var focusToken = 0

    var selectedID: UUID? { UUID(uuidString: selectedRaw) }
    var selectedNote: Note? { app.data.notes.first { $0.id == selectedID } }

    var shown: [Note] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return app.data.notes
            .filter { q.isEmpty || $0.body.lowercased().contains(q) }
            .sorted { $0.modified > $1.modified }
    }

    var body: some View {
        let notes = shown
        let pinned = notes.filter(\.pinned), rest = notes.filter { !$0.pinned }
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image.lucide("search", size: 13).foregroundStyle(.secondary)
                        TextField("Search", text: $search).textFieldStyle(.plain)
                        if !search.isEmpty {
                            Button { search = "" } label: { Image.lucide("circle-x", size: 13) }
                                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
                        }
                    }
                    .padding(.horizontal, 7).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.secondary.opacity(0.12)))
                    Button(action: newNote) { Image.lucide("square-pen", size: 16) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(Color.primary.opacity(0.65))
                        .help("New note (⌘N)")
                        .accessibilityLabel("New note")
                }
                .padding(10)
                List(selection: Binding(get: { selectedID }, set: { select($0) })) {
                    if !pinned.isEmpty {
                        Section("Pinned") { ForEach(pinned) { row($0) } }
                    }
                    Section(pinned.isEmpty ? "" : "Notes") { ForEach(rest) { row($0) } }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .overlay {
                    if notes.isEmpty {
                        Text(search.isEmpty ? "No notes yet" : "No matches").foregroundStyle(.secondary)
                    }
                }
                Text("\(app.data.notes.count) note\(app.data.notes.count == 1 ? "" : "s")")
                    .font(.app(size: 10 * app.settings.uiScale)).foregroundStyle(.tertiary)
                    .padding(.vertical, 6)
            }
            .frame(width: 270 * app.settings.uiScale)

            Divider()

            Group {
                if let note = selectedNote {
                    VStack(spacing: 0) {
                        Text(note.modified.formatted(date: .long, time: .shortened))
                            .font(.app(size: 11 * app.settings.uiScale))
                            .foregroundStyle(.tertiary)
                            .padding(.top, 10)
                        NoteEditor(text: bodyBinding(note.id), noteID: note.id, scale: app.settings.uiScale, focusToken: focusToken)
                    }
                } else {
                    VStack(spacing: 10) {
                        Image.lucide("notepad-text", size: 34).foregroundStyle(.tertiary)
                        Text(app.data.notes.isEmpty ? "Write your first note" : "Select a note").foregroundStyle(.secondary)
                        Button("New Note", action: newNote)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
        .paneTitle("Notes")
        .paneToolbar {
            Button { if let n = selectedNote { togglePin(n.id) } } label: {
                Label(selectedNote?.pinned == true ? "Unpin" : "Pin", lucide: selectedNote?.pinned == true ? "pin-off" : "pin", size: 16)
            }
            .disabled(selectedNote == nil)
            .help("Pin this note to the top")
            Button { if let n = selectedNote { delete(n.id) } } label: { Label("Delete", lucide: "trash-2", size: 16) }
                .disabled(selectedNote == nil)
                .help("Delete this note")
            Button(action: newNote) { Label("New Note", lucide: "square-pen", size: 16) }
                .help("New note (⌘N)")
        }
        .onAppear {
            if selectedNote == nil, let first = (pinned + rest).first { selectedRaw = first.id.uuidString }
        }
        .onChange(of: app.newNoteTrigger) { if !inSidePane { newNote() } }
        .onDisappear { removeEmpty(except: nil) }
    }

    func row(_ n: Note) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if n.pinned { Image.lucide("pin", size: 11).foregroundStyle(.secondary) }
                Text(n.title).fontWeight(.semibold).lineLimit(1)
            }
            HStack(spacing: 6) {
                Text(Calendar.current.isDateInToday(n.modified) ? n.modified.formatted(date: .omitted, time: .shortened)
                                                                 : n.modified.formatted(date: .numeric, time: .omitted))
                    .foregroundStyle(.secondary)
                Text(n.snippet).foregroundStyle(.tertiary).lineLimit(1)
            }
            .font(.app(size: 11 * app.settings.uiScale))
        }
        .padding(.vertical, 3)
        .tag(n.id)
        .contextMenu {
            Button(n.pinned ? "Unpin" : "Pin") { togglePin(n.id) }
            Button("Delete", role: .destructive) { delete(n.id) }
        }
    }

    func bodyBinding(_ id: UUID) -> Binding<String> {
        Binding(get: { app.data.notes.first { $0.id == id }?.body ?? "" },
                set: { v in
                    guard let i = app.data.notes.firstIndex(where: { $0.id == id }), app.data.notes[i].body != v else { return }
                    app.data.notes[i].body = v
                    app.data.notes[i].modified = Date()
                })
    }

    func select(_ id: UUID?) {
        let raw = id?.uuidString ?? ""
        guard raw != selectedRaw else { return }
        selectedRaw = raw
        removeEmpty(except: id)
    }

    /// Like Notes: a note you never typed in doesn't stick around.
    func removeEmpty(except id: UUID?) {
        let empty = app.data.notes.filter { $0.id != id && $0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !empty.isEmpty { app.data.notes.removeAll { n in empty.contains { $0.id == n.id } } }
    }

    func newNote() {
        search = ""
        if let blank = app.data.notes.first(where: { $0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            selectedRaw = blank.id.uuidString
        } else {
            let n = Note()
            app.data.notes.append(n)
            selectedRaw = n.id.uuidString
        }
        focusToken += 1
    }

    func togglePin(_ id: UUID) {
        if let i = app.data.notes.firstIndex(where: { $0.id == id }) { app.data.notes[i].pinned.toggle() }
    }

    func delete(_ id: UUID) {
        guard let n = app.data.notes.first(where: { $0.id == id }) else { return }
        let blank = n.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard blank || confirm("Delete “\(n.title)”?", info: "This can't be undone.") else { return }
        let order = shown.filter(\.pinned) + shown.filter { !$0.pinned }
        let idx = order.firstIndex { $0.id == id }
        app.data.notes.removeAll { $0.id == id }
        if selectedID == id {
            let left = order.filter { $0.id != id }
            selectedRaw = (idx.flatMap { left.indices.contains($0) ? left[$0] : left.last })?.id.uuidString ?? ""
        }
    }
}

// MARK: - Tasks

/// Title, then Tab to a time ("7:30 AM"), then Tab to a date ("tomorrow"). Enter adds from any field; Esc cancels.
struct QuickEntry: View {
    @EnvironmentObject var app: AppState
    @Environment(\.undoManager) private var undoManager
    var placeholder: String
    var baseDay: Date? = nil
    var autoFocus = false
    var focusTrigger = 0
    var onSubmit: (String, Date?) -> Void
    var onCancel: (() -> Void)? = nil

    enum Field { case title, time, day }
    @State private var title = ""
    @State private var time = ""
    @State private var day = ""
    @FocusState private var focus: Field?

    var parsed: (date: Date?, ok: Bool) {
        parseDue(time: time, day: day, baseDay: baseDay, defaultHour: app.settings.defaultDueHour)
    }

    var body: some View {
        HStack(spacing: 10) {
            Image.lucide("plus", size: 14).foregroundStyle(.secondary)
            TextField(placeholder, text: $title)
                .focused($focus, equals: .title)
                .onSubmit(submit)
            Divider().frame(height: 16)
            TextField("Time", text: $time)
                .focused($focus, equals: .time)
                .frame(width: 64 * app.settings.uiScale)
                .onSubmit(submit)
                .help("e.g. 7:30 AM, 7pm, 19:30, noon")
            Divider().frame(height: 16)
            TextField("Date", text: $day)
                .focused($focus, equals: .day)
                .frame(width: 88 * app.settings.uiScale)
                .onSubmit(submit)
                .help("e.g. today, tomorrow, fri, next monday, in 3 days, 10/4, Oct 4")
            let p = parsed
            if !p.ok {
                Image.lucide("triangle-alert", size: 13).foregroundStyle(.orange).help("Can't read that date or time")
            } else if let d = p.date, !(time.isEmpty && day.isEmpty) {
                Text(fmtDue(d)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            }
            if let onCancel {
                Button(action: onCancel) { Image.lucide("x", size: 13) }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).accessibilityLabel("Close")
            }
        }
        .textFieldStyle(.plain)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        .onExitCommand { onCancel?() }
        .onAppear { if autoFocus { DispatchQueue.main.async { focus = .title } } }
        .onChange(of: focusTrigger) { focus = .title }
    }

    func submit() {
        let p = parsed
        guard p.ok else { NSSound.beep(); return }
        guard !title.trimmingCharacters(in: .whitespaces).isEmpty else { focus = .title; return }
        undoManager?.removeAllActions()   // the fields are about to be cleared; ⌘Z then takes back the new task instead
        onSubmit(title, p.date)
        title = ""; time = ""; day = ""
        focus = .title
    }
}

/// Edits a task's (or one of its subtasks') title in place. Return or clicking away saves, Esc cancels,
/// an empty title is ignored.
struct RenameField: View {
    @EnvironmentObject var app: AppState
    let id: UUID
    var subtask: UUID? = nil
    @Binding var active: Bool
    var font: Font? = nil
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Title", text: $text)
            .textFieldStyle(.plain)
            .font(font)
            .focused($focused)
            .onAppear {
                let task = app.data.tasks.first { $0.id == id }
                text = subtask.flatMap { sid in task?.subtasks.first { $0.id == sid }?.title } ?? task?.title ?? ""
                DispatchQueue.main.async { focused = true }
            }
            .onSubmit(commit)
            .onExitCommand { active = false }
            .onChange(of: focused) { _, now in if !now && active { commit() } }
    }

    func commit() {
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty, let i = app.data.tasks.firstIndex(where: { $0.id == id }) {
            if let sid = subtask {
                if let j = app.data.tasks[i].subtasks.firstIndex(where: { $0.id == sid }), app.data.tasks[i].subtasks[j].title != title {
                    app.data.tasks[i].subtasks[j].title = title
                }
            } else if app.data.tasks[i].title != title {
                app.data.tasks[i].title = title
            }
        }
        active = false
    }
}

struct TaskRow: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var gate = DragGate.shared
    let task: TaskItem
    var showGroup = true
    var onEdit: () -> Void
    @State private var hover = false
    @State private var adding = false
    @State private var collapsed = false
    @State private var renaming = false
    @State private var renamingSubtask: UUID?

    var body: some View {
        let t = task
        VStack(alignment: .leading, spacing: 5) {
            mainLine(t)
            if !collapsed {
                ForEach(t.subtasks) { s in subtaskLine(s, in: t) }
            }
            if adding {
                QuickEntry(placeholder: "Subtask — Tab for time and date", autoFocus: true,
                           onSubmit: { title, due in app.addSubtask(title, due: due, to: t.id) },
                           onCancel: { adding = false })
                    .padding(.leading, 28)
            }
        }
        .padding(.vertical, 3)
        .onHover { h in hover = h }
        .simultaneousGesture(TapGesture().onEnded { selectClick(t.id) })
        .modifier(SystemDrag(enabled: !renaming && renamingSubtask == nil && !adding
                                && (app.settings.dragModifier == "none" || gate.held),
                             payload: { app.dragPayload(task: t.id) },
                             preview: DragChip(title: app.selectedTasks.count > 1 && app.selectedTasks.contains(t.id) ? "\(app.selectedTasks.count) tasks" : t.title,
                                              color: app.itemColor(t), scale: app.settings.uiScale)))
        .contextMenu {
            Button("Rename") { renaming = true }
            Button("Edit…", action: onEdit)
            Button("Add Subtask") { adding = true; collapsed = false }
            Button("Focus on This") { app.startTask(t.id) }
            Button(t.done ? "Mark Not Done" : "Mark Done") { app.toggleDone(t.id) }
            Menu("Priority") { ForEach(Priority.allCases) { p in Button(p.label) { app.binding(for: t.id).wrappedValue.priority = p } } }
            Menu("Move to Group") {
                Button("No Group") { app.place([t.id], in: .all, toGroup: .some(nil), before: nil, shown: [], reorder: false) }
                ForEach(app.data.groups) { g in
                    Button(g.name) { app.place([t.id], in: .all, toGroup: g.id, before: nil, shown: [], reorder: false) }
                }
            }
            Button("Duplicate") { app.duplicateTask(t.id) }
            if !t.isEvent {
                Button(t.isStudy ? "Make Due Date" : "Make Study Session") { app.binding(for: t.id).wrappedValue.isStudy.toggle() }
                if !t.isStudy { Button("Add Study Session") { app.addStudySession(for: t.id) } }
            }
            Button("Add to Calendar App") { app.addToCalendar([t]) }.disabled(t.dueDate == nil)
            Divider()
            Button("Delete", role: .destructive) { app.deleteTask(t.id) }
        }
    }

    func selectClick(_ id: UUID) { selectionClick(app, id) }

    func mainLine(_ t: TaskItem) -> some View {
        let overdue = !t.done && (t.dueDate.map { $0 < Date() } ?? false)
        return HStack(alignment: .top, spacing: 10) {
            Button { app.toggleDone(t.id) } label: {
                Image.lucide(t.done ? "circle-check" : "circle", size: 17)
                    .foregroundStyle(t.done ? Color.green : (t.priority == .none ? Color.secondary : t.priority.color))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(t.done ? "Mark \(t.title) not done" : "Mark \(t.title) done")

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if t.priority != .none {
                        Text(t.priority.symbol).fontWeight(.semibold).foregroundStyle(t.priority.color)
                            .accessibilityLabel("\(t.priority.label) priority")
                    }
                    if renaming {
                        RenameField(id: t.id, active: $renaming)
                    } else {
                        Text(t.title).strikethrough(t.done).foregroundStyle(t.done ? .secondary : .primary)
                    }
                    if app.activeTaskID == t.id { Image.lucide("timer").foregroundStyle(app.sessionColor).accessibilityLabel("Active") }
                }
                HStack(spacing: 10) {
                    if t.isEvent { Label("Event", lucide: "calendar", size: 12).foregroundStyle(app.itemColor(t)) }
                    else if t.isStudy { Label("Study session", lucide: "book-open-text", size: 12).foregroundStyle(app.itemColor(t)) }
                    else if showGroup, let g = app.group(t.group) {
                        HStack(spacing: 4) {
                            Circle().fill(Color(hex: g.color)).frame(width: 7, height: 7)
                            Text(g.name)
                        }
                    }
                    if let d = t.dueDate {
                        Label(fmtDue(d), lucide: "calendar", size: 12).foregroundStyle(overdue ? Color.red : Color.secondary)
                    }
                    if t.recurrence != .none { Label(t.recurrence.label, lucide: "repeat", size: 12) }
                    if t.reminder != nil && !t.reminderFired { Image.lucide("bell", size: 12).accessibilityLabel("Reminder set") }
                    if !t.subtasks.isEmpty {
                        Button { collapsed.toggle() } label: {
                            Label("\(t.subtasks.filter(\.done).count)/\(t.subtasks.count)", lucide: collapsed ? "chevron-right" : "chevron-down", size: 12)
                        }
                        .buttonStyle(.plain)
                        .help(collapsed ? "Show subtasks" : "Hide subtasks")
                    }
                    ForEach(t.tags, id: \.self) { Text("#\($0)").foregroundStyle(Color.accentColor) }
                }
                .font(.app(size: 11 * app.settings.uiScale))
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
            }
            Spacer()
            Button { adding = true; collapsed = false } label: { Label("Subtask", lucide: "plus") }
                .buttonStyle(.borderless)
                .opacity(hover && !adding && !t.done ? 1 : 0)
                .disabled(t.done)
                .help("Add a subtask")
                .accessibilityLabel("Add subtask to \(t.title)")
            if t.isEvent {
                Text(fmtDuration(app.minutes(t))).foregroundStyle(.secondary)
            } else if t.completedPomodoros > 0 || t.plannedPomodoros > 1 {
                Label("\(t.completedPomodoros)/\(t.plannedPomodoros)", lucide: "timer", size: 12)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .help("Pomodoros done / planned")
                    .accessibilityLabel("\(t.completedPomodoros) of \(t.plannedPomodoros) pomodoros")
            }
            if !t.done && !t.isEvent {
                Button { app.startTask(t.id) } label: { Image.lucide("circle-play") }
                    .buttonStyle(.borderless).help("Focus on this task").accessibilityLabel("Start focus on \(t.title)")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { renaming = true }
        .help("Double-click to rename · drag to move · right-click for more")
        .accessibilityAction(named: "Rename") { renaming = true }
        .accessibilityAction(named: "Edit") { onEdit() }
    }

    func subtaskLine(_ s: Subtask, in t: TaskItem) -> some View {
        HStack(spacing: 8) {
            Button { app.toggleSubtask(s.id, in: t.id) } label: {
                Image.lucide(s.done ? "square-check" : "square")
                    .foregroundStyle(s.done ? Color.green : Color.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(s.done ? "Mark \(s.title) not done" : "Mark \(s.title) done")
            if renamingSubtask == s.id {
                RenameField(id: t.id, subtask: s.id,
                            active: Binding(get: { renamingSubtask == s.id }, set: { if !$0 { renamingSubtask = nil } }))
            } else {
                Text(s.title).strikethrough(s.done).foregroundStyle(s.done ? .secondary : .primary)
            }
            if let d = s.due {
                Label(fmtDue(d), lucide: "clock", size: 12)
                    .font(.app(size: 11 * app.settings.uiScale))
                    .foregroundStyle(!s.done && d < Date() ? Color.red : Color.secondary)
            }
            Spacer()
            Button { app.deleteSubtask(s.id, in: t.id) } label: { Image.lucide("x", size: 12) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .opacity(hover ? 1 : 0)
                .accessibilityLabel("Delete subtask \(s.title)")
        }
        .padding(.leading, 28)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { renamingSubtask = s.id }
        .contextMenu {
            Button("Rename Subtask") { renamingSubtask = s.id }
            Button(s.done ? "Mark Not Done" : "Mark Done") { app.toggleSubtask(s.id, in: t.id) }
            Divider()
            Button("Delete Subtask", role: .destructive) { app.deleteSubtask(s.id, in: t.id) }
        }
        .accessibilityAction(named: "Rename") { renamingSubtask = s.id }
    }
}

/// A click on a task: with Shift or ⌘ it adds/removes it from the selection; a plain click clears the selection.
func selectionClick(_ app: AppState, _ id: UUID) {
    let f = NSEvent.modifierFlags
    if f.contains(.shift) || f.contains(.command) { app.toggleSelect(id) }
    else if !app.selectedTasks.isEmpty { app.selectedTasks = [] }
}

/// The slow, soft motion for opening and closing a bubble.
extension Animation {
    static let bubble = Animation.spring(response: 0.55, dampingFraction: 0.92)
}

struct TaskListView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.inSidePane) private var inSidePane
    @Environment(\.openWindow) private var openWindow
    let filter: TaskFilter
    @State private var search = ""
    @State private var showDone = false
    @AppStorage("taskSort") private var sortRaw = TaskSort.manual.rawValue
    @State private var editing: TaskItem?
    /// Where a dragged task would land, shown as a line between rows.
    @State private var spot: DropSpot?
    @State private var addingGroup = false
    @State private var groupName = ""
    @Namespace private var bubbles

    var sort: TaskSort { TaskSort(rawValue: sortRaw) ?? .manual }
    var title: String { Page.tasks(filter).title(app) }
    var items: [TaskItem] { app.tasks(filter, search: search, showDone: showDone, sort: sort) }

    /// All Tasks shows the bubbles; a search, or any other list, is one bubble.
    var showsBubbles: Bool { filter == .all && search.isEmpty }

    var body: some View {
        let items = self.items
        VStack(spacing: 0) {
            if filter != .completed {
                HStack(spacing: 8) {
                    QuickEntry(placeholder: inSidePane ? "Add a task" : "Add a task — e.g. “Essay #school @Group !2 ~3”, then Tab for time and date",
                               autoFocus: !inSidePane && app.newTaskFocus > 0, focusTrigger: inSidePane ? 0 : app.newTaskFocus,
                               onSubmit: { title, due in app.addTask(title, due: due, context: filter) })
                }
                .padding(.horizontal, inSidePane ? 12 : 28)
                .padding(.top, inSidePane ? 10 : 2)
                .padding(.bottom, 6)
            }
            ScrollView {
                Group {
                    if showsBubbles { grid(items) } else { single(items) }
                }
                .padding(.horizontal, inSidePane ? 12 : 28)
                .padding(.vertical, 12)
                .padding(.bottom, 40)
                .animation(app.motion, value: items.map(\.id))
            }
            .overlay(alignment: .bottom) { selectionBar }
        }
        .paneTitle(title)
        .paneToolbar {
            searchField
            if inSidePane {
                // A side view is narrow: everything in one menu, so nothing overlaps.
                Menu {
                    Picker("Sort", selection: $sortRaw) { ForEach(TaskSort.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) } }
                    if filter != .completed { Toggle("Show done", isOn: $showDone) }
                    Divider()
                    moreItems(items)
                } label: { Label("Options", lucide: "circle-ellipsis", size: 14) }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Sort, show done and more")
            } else {
                Picker("Sort", selection: $sortRaw) { ForEach(TaskSort.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) } }
                    .labelsHidden()
                    .help("Sort order — dragging a task switches to your own order")
                    .fixedSize()
                if filter != .completed { Toggle("Show done", isOn: $showDone).fixedSize() }
                Button { app.openSide(.assistant) } label: { Label("Assistant", lucide: "sparkles", size: 16) }
                    .help("Open the assistant beside this list")
                    .disabled(app.sidePanes.contains(.assistant) || app.page == .assistant)
                Menu { moreItems(items) } label: { Label("More", lucide: "circle-ellipsis", size: 16) }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
            }
        }
        .sheet(item: $editing) { t in TaskEditor(id: t.id).environmentObject(app) }
        .onExitCommand { if !app.selectedTasks.isEmpty { app.selectedTasks = [] } }
    }

    var searchField: some View {
        HStack(spacing: 4) {
            Image.lucide("search", size: 12).foregroundStyle(.secondary)
            TextField("Search", text: $search).textFieldStyle(.plain)
            if !search.isEmpty {
                Button { search = "" } label: { Image.lucide("circle-x", size: 12) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 7).padding(.vertical, 3)
        .frame(width: (inSidePane ? 120 : 170) * app.settings.uiScale)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.12)))
        .help("Search tasks, notes, tags")
    }

    @ViewBuilder func moreItems(_ items: [TaskItem]) -> some View {
        if filter == .all { Button("New Group") { addingGroup = true } }
        if case .group(let id) = filter {
            Button("Open in New Window") { openWindow(id: "group", value: id) }
        }
        Button("Add these tasks to the Calendar app") { app.addToCalendar(items) }
        if filter == .completed {
            Button("Delete all completed…", role: .destructive) {
                if confirm("Delete all completed tasks?") { app.undoable("Delete Completed") { app.data.tasks.removeAll { $0.done } } }
            }
        }
    }

    /// Shows how many tasks are picked, while some are.
    @ViewBuilder var selectionBar: some View {
        let n = app.selectedTasks.count
        if n > 0 {
            HStack(spacing: 10) {
                Text("\(n) selected").fontWeight(.semibold)
                Text("drag any of them to move all").foregroundStyle(.secondary)
                Button("Clear") { app.selectedTasks = [] }.buttonStyle(.borderless)
            }
            .font(.app(size: 12 * app.settings.uiScale))
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Capsule().fill(.regularMaterial))
            .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.4)))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: Bubbles

    /// Every bubble: "No group" first (it can't be renamed or moved), then your groups.
    func bubbleList(_ items: [TaskItem]) -> [(key: String, group: TaskGroup?, tasks: [TaskItem])] {
        let loose = items.filter { app.group($0.group) == nil }
        return [("ungrouped", nil, loose)] + app.data.groups.map { g in (g.id.uuidString, g, items.filter { $0.group == g.id }) }
    }

    /// The bubbles as small tiles in a grid; the open one spans the full width above them.
    func grid(_ items: [TaskItem]) -> some View {
        let all = bubbleList(items)
        let open = all.first { $0.key == app.expandedBubble }
        let scale = app.settings.uiScale
        return VStack(alignment: .leading, spacing: 12) {
            if let open {
                bubble(open, expanded: true)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260 * scale, maximum: 460 * scale), spacing: 16, alignment: .top)],
                      alignment: .leading, spacing: 16) {
                ForEach(all.filter { $0.key != open?.key }, id: \.key) { b in
                    bubble(b, expanded: false)
                }
                newGroupTile
            }
        }
    }

    func bubble(_ b: (key: String, group: TaskGroup?, tasks: [TaskItem]), expanded: Bool) -> some View {
        GroupBubble(key: b.key, group: b.group, tasks: b.tasks, expanded: expanded, spot: $spot,
                    onEdit: { editing = $0 }, drop: drop,
                    toggle: {
                        withAnimation(app.settings.reduceMotion ? nil : .bubble) {
                            app.expandedBubble = app.expandedBubble == b.key ? "" : b.key
                        }
                    })
            .matchedGeometryEffect(id: b.key, in: bubbles)
            .zIndex(expanded ? 1 : 0)
    }

    /// Any list other than All Tasks: one bubble holding its rows.
    func single(_ items: [TaskItem]) -> some View {
        VStack(spacing: 0) {
            if items.isEmpty {
                Text(search.isEmpty ? "Nothing here — add a task above, or drag one in" : "No matches")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            }
            rows(items, container: "", group: nil)
        }
        .padding(6)
        .background(BubbleShape(color: Color.secondary, highlighted: spot?.container == ""))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.06), radius: 6, y: 3)
    }

    /// Rows that take drops between them, plus a drop space under the last one.
    func rows(_ list: [TaskItem], container: String, group: UUID??) -> some View {
        TaskRows(list: list, container: container, spot: $spot, showGroup: !showsBubbles,
                 onEdit: { editing = $0 }, perform: { ids, before in drop(ids, group, before, list) })
    }

    /// Something dropped into this list: into `group` (nil = leave as is), just before `before` among `list`.
    func drop(_ ids: [UUID], _ group: UUID??, _ before: UUID?, _ list: [TaskItem]) {
        if sort != .manual { sortRaw = TaskSort.manual.rawValue }   // a hand-placed order only shows in your order
        app.place(ids, in: filter, toGroup: group, before: before, shown: list)
    }

    var newGroupTile: some View {
        HStack(spacing: 8) {
            if addingGroup {
                Image.lucide("circle-plus").foregroundStyle(Color.accentColor)
                TextField("Group name — Return to add", text: $groupName)
                    .textFieldStyle(.plain)
                    .onSubmit {
                        app.addGroup(groupName)
                        groupName = ""
                        addingGroup = false
                    }
                    .onExitCommand { groupName = ""; addingGroup = false }
            } else {
                Button { addingGroup = true } label: { Label("New group", lucide: "plus") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        .onDrop(of: [.text], isTargeted: nil) { providers in   // a bubble dropped here moves to the end
            loadDropped(providers) { strings in
                for s in strings where s.hasPrefix("group:") {
                    if let id = UUID(uuidString: String(s.dropFirst(6))) { app.moveGroup(id, before: nil) }
                }
            }
            return true
        }
    }
}

/// Full task rows that take drops between them, plus a drop space under the last one.
struct TaskRows: View {
    @EnvironmentObject var app: AppState
    let list: [TaskItem]
    let container: String
    @Binding var spot: DropSpot?
    var showGroup = true
    var onEdit: (TaskItem) -> Void
    let perform: ([UUID], UUID?) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(list) { t in
                DropRow(id: t.id, container: container, spot: $spot, list: list, perform: perform) {
                    TaskRow(task: t, showGroup: showGroup) { onEdit(t) }
                }
            }
            Color.clear
                .frame(height: list.isEmpty ? 30 : 12)
                .overlay(alignment: .top) { if spot == DropSpot(container: container) { DropLine() } }
                .contentShape(Rectangle())
                .onDrop(of: [.text], delegate: TaskDrop(app: app, target: $spot, spot: { _ in DropSpot(container: container) },
                                                         perform: { ids, _ in perform(ids, nil) }))
        }
    }
}

/// A bubble's look: a soft fill in its color, a lit top edge and a slightly darker bottom, like a gentle bevel.
struct BubbleShape: View {
    let color: Color
    var highlighted = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        shape
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay(shape.fill(LinearGradient(colors: [color.opacity(0.13), color.opacity(0.05)], startPoint: .top, endPoint: .bottom)))
            .overlay(shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.55), color.opacity(0.18), color.opacity(0.3)],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .overlay(highlighted ? shape.strokeBorder(color.opacity(0.85), lineWidth: 1.5) : nil)
    }
}

/// The window's search field, or (in a side view) a small one of its own.
struct TaskSearch: ViewModifier {
    @Binding var search: String
    let inline: Bool
    func body(content: Content) -> some View {
        if inline {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    Image.lucide("search", size: 12).foregroundStyle(.secondary)
                    TextField("Search", text: $search).textFieldStyle(.plain)
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))
                .padding(.horizontal, 10).padding(.top, 8)
                content
            }
        } else {
            content.searchable(text: $search, prompt: "Search tasks, notes, tags")
        }
    }
}

/// The insertion line where a dragged task will land.
struct DropLine: View {
    var body: some View {
        HStack(spacing: 0) {
            Circle().strokeBorder(Color.accentColor, lineWidth: 2).frame(width: 8, height: 8)
            Rectangle().fill(Color.accentColor).frame(height: 2)
        }
        .offset(y: -4)
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

/// A task row that takes drops: the top half drops before it, the bottom half after it.
struct DropRow<Content: View>: View {
    @EnvironmentObject var app: AppState
    let id: UUID
    let container: String
    @Binding var spot: DropSpot?
    let list: [TaskItem]
    let perform: ([UUID], UUID?) -> Void
    @ViewBuilder var content: Content
    @State private var height: CGFloat = 40
    @State private var hover = false

    var body: some View {
        content
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(app.selectedTasks.contains(id) ? Color.accentColor.opacity(0.18) : Color.primary.opacity(hover ? 0.045 : 0)))
            .onHover { hover = $0 }
            .modifier(JustAdded(id: id))
            .background(GeometryReader { g in
                Color.clear.onAppear { height = g.size.height }.onChange(of: g.size.height) { _, h in height = h }
            })
            .overlay(alignment: .top) { if spot == DropSpot(container: container, row: id) { DropLine() } }
            .overlay(alignment: .bottom) { if spot == DropSpot(container: container, row: id, after: true) { DropLine().offset(y: 8) } }
            .onDrop(of: [.text], delegate: TaskDrop(app: app, target: $spot,
                                                     spot: { DropSpot(container: container, row: id, after: $0.location.y > height / 2) },
                                                     perform: { ids, s in perform(ids, s.after ? next(after: id) : id) }))
    }

    func next(after id: UUID) -> UUID? {
        guard let i = list.firstIndex(where: { $0.id == id }), i + 1 < list.count else { return nil }
        return list[i + 1].id
    }
}

/// Takes dropped tasks (from any list, the calendar, another window) and reports where they'd land while hovering.
struct TaskDrop: DropDelegate {
    let app: AppState
    @Binding var target: DropSpot?
    let spot: (DropInfo) -> DropSpot
    let perform: ([UUID], DropSpot) -> Void

    var foreign: Bool { app.dragKind == .page || app.dragKind == .group }
    func validateDrop(info: DropInfo) -> Bool { !foreign && info.hasItemsConforming(to: [.text]) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard !foreign else { return DropProposal(operation: .forbidden) }
        let s = spot(info)
        if target != s { withAnimation(.easeOut(duration: 0.12)) { target = s } }
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) {
        let s = spot(info)
        if target?.container == s.container && target?.row == s.row { withAnimation(.easeOut(duration: 0.12)) { target = nil } }
    }
    func performDrop(info: DropInfo) -> Bool {
        let s = spot(info)
        target = nil
        loadDropped(info.itemProviders(for: [.text])) { strings in
            let ids = droppedIDs(strings)
            if !ids.isEmpty { perform(ids, s) }
        }
        return true
    }
}

/// A bubble on All Tasks. Small, it's a tile with a condensed list; double-click it to open it full width
/// (one at a time), double-click its top again to close it. Drag tasks in and out, drag the top to reorder bubbles,
/// right-click the top for name, color and more. `group` nil is the "No group" bubble.
struct GroupBubble: View {
    @EnvironmentObject var app: AppState
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var gate = DragGate.shared
    let key: String
    let group: TaskGroup?
    let tasks: [TaskItem]
    let expanded: Bool
    @Binding var spot: DropSpot?
    var onEdit: (TaskItem) -> Void
    let drop: ([UUID], UUID??, UUID?, [TaskItem]) -> Void
    let toggle: () -> Void
    @State private var renaming = false
    @State private var name = ""
    @State private var headerHover = false
    @FocusState private var nameFocused: Bool

    var color: Color { group.map { Color(hex: $0.color) } ?? Color.secondary }
    var title: String { group?.name ?? "No group" }
    var container: String { key }
    var open: Int { tasks.filter { !$0.done }.count }
    static let tileRows = 6

    var body: some View {
        let scale = app.settings.uiScale
        VStack(alignment: .leading, spacing: 0) {
            header(scale)
            if expanded {
                TaskRows(list: tasks, container: container, spot: $spot, showGroup: false, onEdit: onEdit,
                         perform: { ids, before in drop(ids, .some(group?.id), before, tasks) })
                    .padding(.horizontal, 6)
                    .padding(.bottom, 6)
                    .transition(.opacity)
            } else {
                compactList(scale)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(BubbleShape(color: color, highlighted: spot?.container == container))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(expanded ? 0.1 : 0.06), radius: expanded ? 10 : 5, y: expanded ? 4 : 2)
        .overlay(alignment: .leading) {
            if spot == DropSpot(container: "groups", row: group?.id) && group != nil {
                Capsule().fill(Color.accentColor).frame(width: 3).padding(.vertical, 6).offset(x: -7)
            }
        }
    }

    /// The small tile's list: one line per task, the first few only.
    func compactList(_ scale: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(tasks.prefix(Self.tileRows)) { t in
                CompactTaskLine(task: t)
            }
            if tasks.count > Self.tileRows {
                Text("+\(tasks.count - Self.tileRows) more").font(.app(size: 11 * scale)).foregroundStyle(.secondary)
                    .padding(.leading, 2)
            }
            if tasks.isEmpty {
                Text("Drag tasks here").font(.app(size: 11 * scale)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: toggle)
        // The whole small tile takes drops: tasks join the group at the end.
        .onDrop(of: [.text], delegate: TaskDrop(app: app, target: $spot, spot: { _ in DropSpot(container: container) },
                                                 perform: { ids, _ in drop(ids, .some(group?.id), nil, tasks) }))
    }

    func header(_ scale: Double) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 9 * scale, height: 9 * scale)
                .shadow(color: color.opacity(0.5), radius: 2)
            if renaming {
                TextField("Group name", text: $name)
                    .textFieldStyle(.plain)
                    .font(.app(size: 13 * scale, weight: .semibold))
                    .focused($nameFocused)
                    .onSubmit(commitName)
                    .onExitCommand { renaming = false }
                    .onChange(of: nameFocused) { _, f in if !f && renaming { commitName() } }
            } else {
                Text(title).font(.app(size: 13 * scale, weight: .semibold))
                    .foregroundStyle(group == nil ? .secondary : .primary)
                    .lineLimit(1)
            }
            Text("\(open)")
                .font(.app(size: 11 * scale, weight: .medium)).monospacedDigit()
                .foregroundStyle(color)
                .padding(.horizontal, 7).padding(.vertical, 1)
                .background(Capsule().fill(color.opacity(0.14)))
                .contentTransition(.numericText())
            Spacer(minLength: 4)
            Button(action: toggle) {
                Image.lucide(expanded ? "chevron-down" : "maximize-2", size: 12)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .opacity(headerHover || expanded ? 1 : 0)
            .help(expanded ? "Make small again (or double-click the top)" : "Open (or double-click)")
            .accessibilityLabel(expanded ? "Close \(title)" : "Open \(title)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onHover { headerHover = $0 }
        .onTapGesture(count: 2, perform: toggle)
        .modifier(SystemDrag(enabled: group != nil && !renaming && (app.settings.dragModifier == "none" || gate.held),
                             payload: { app.dragPayload(group: group?.id ?? UUID()) },
                             preview: DragChip(title: title, color: color, scale: scale)))
        .onDrop(of: [.text], delegate: HeaderDrop(app: app, group: group, container: container, spot: $spot, dropTasks: { ids in
            drop(ids, .some(group?.id), nil, tasks)
        }))
        .contextMenu {
            Button(expanded ? "Make Small" : "Open", action: toggle)
            if let group {
                Button("Rename") { name = group.name; renaming = true; DispatchQueue.main.async { nameFocused = true } }
                Menu("Color") {
                    ForEach(TaskGroup.palette, id: \.hex) { c in
                        Button(c.name) { app.updateGroup(group.id) { $0.color = c.hex } }
                    }
                }
                Divider()
                Button("Open in New Window") { openWindow(id: "group", value: group.id) }
                Button("Open Side by Side") { app.openSide(.tasks(.group(group.id))) }
                Divider()
                Button("Delete Group", role: .destructive) { app.deleteGroup(group.id) }
            }
        }
        .accessibilityAction(named: expanded ? "Make Small" : "Open", toggle)
    }

    func commitName() {
        let n = name.trimmingCharacters(in: .whitespaces)
        if let group, !n.isEmpty { app.updateGroup(group.id) { $0.name = n } }
        renaming = false
    }
}

/// One task in a small bubble: checkbox and title on a single line. Drag it anywhere; shift-click to select several.
struct CompactTaskLine: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var gate = DragGate.shared
    let task: TaskItem

    var body: some View {
        let t = task
        let scale = app.settings.uiScale
        let selected = app.selectedTasks.contains(t.id)
        HStack(spacing: 6) {
            Button { app.toggleDone(t.id) } label: {
                Image.lucide(t.done ? "circle-check" : "circle", size: 13)
                    .foregroundStyle(t.done ? Color.green : (t.priority == .none ? Color.secondary : t.priority.color))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(t.done ? "Mark \(t.title) not done" : "Mark \(t.title) done")
            Text(t.title)
                .font(.app(size: 12 * scale))
                .strikethrough(t.done)
                .foregroundStyle(t.done ? .secondary : .primary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if let d = t.dueDate, !t.done, d < Date() { Circle().fill(Color.red).frame(width: 5, height: 5) }
        }
        .padding(.horizontal, 4).padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.accentColor.opacity(selected ? 0.2 : 0)))
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { selectionClick(app, t.id) })
        .modifier(JustAdded(id: t.id, radius: 5))
        .modifier(SystemDrag(enabled: app.settings.dragModifier == "none" || gate.held,
                             payload: { app.dragPayload(task: t.id) },
                             preview: DragChip(title: app.selectedTasks.count > 1 && selected ? "\(app.selectedTasks.count) tasks" : t.title,
                                               color: app.itemColor(t), scale: scale)))
        .contextMenu {
            Button(t.done ? "Mark Not Done" : "Mark Done") { app.toggleDone(t.id) }
            Button("Focus on This") { app.startTask(t.id) }.disabled(t.done || t.isEvent)
            Button("Duplicate") { app.duplicateTask(t.id) }
            if !t.isEvent {
                Button(t.isStudy ? "Make Due Date" : "Make Study Session") { app.binding(for: t.id).wrappedValue.isStudy.toggle() }
            }
            Divider()
            Button("Delete", role: .destructive) { app.deleteTask(t.id) }
        }
    }
}

/// The top of a bubble: tasks dropped here join the group (at the end); a dragged bubble lands just before it.
struct HeaderDrop: DropDelegate {
    let app: AppState
    let group: TaskGroup?
    let container: String
    @Binding var spot: DropSpot?
    let dropTasks: ([UUID]) -> Void

    var mySpot: DropSpot {
        app.dragKind == .group ? DropSpot(container: "groups", row: group?.id) : DropSpot(container: container)
    }
    func validateDrop(info: DropInfo) -> Bool {
        app.dragKind != .page && !(app.dragKind == .group && group == nil) && info.hasItemsConforming(to: [.text])
    }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        let s = mySpot
        if spot != s { withAnimation(.easeOut(duration: 0.12)) { spot = s } }
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) { if spot == mySpot { withAnimation(.easeOut(duration: 0.12)) { spot = nil } } }
    func performDrop(info: DropInfo) -> Bool {
        spot = nil
        let target = group?.id
        loadDropped(info.itemProviders(for: [.text])) { strings in
            for s in strings where s.hasPrefix("group:") {
                if let id = UUID(uuidString: String(s.dropFirst(6))), let target { app.moveGroup(id, before: target) }
            }
            let ids = droppedIDs(strings)
            if !ids.isEmpty { dropTasks(ids) }
        }
        return true
    }
}

// MARK: - Calendar

/// The look of a calendar card. Plain values only, so it can also be the drag preview
/// (drag previews are rendered outside the app's environment).
struct CardFace: View {
    let task: TaskItem
    let color: Color
    let minutes: Int
    let eventOpacity: Double
    let scale: Double
    var compact = false
    var showTime = true
    var height: CGFloat? = nil
    var titleField: AnyView? = nil     // the rename field, while renaming

    @ViewBuilder var counts: some View {
        if !task.isEvent { Label("\(task.plannedPomodoros)", lucide: "timer", size: 11) }
        if !task.subtasks.isEmpty { Label("\(task.subtasks.filter(\.done).count)/\(task.subtasks.count)", lucide: "list-checks", size: 11) }
    }

    var body: some View {
        let t = task
        let small = Font.app(size: 11 * scale)
        HStack(alignment: .top, spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if t.isEvent && !compact { Image.lucide("calendar", size: 11).foregroundStyle(color) }
                    if let titleField {
                        titleField.font(compact ? small : .app(size: 13 * scale))
                    } else {
                        Group {
                            if compact {
                                Text(t.title).font(small).lineLimit(1)
                            } else {
                                WordSafeText(text: t.title, size: 13 * scale, lines: 3)
                            }
                        }
                            .strikethrough(t.done)
                            .foregroundStyle(t.done ? .secondary : .primary)
                    }
                }
                if !compact {
                    let start = t.dueDate.map { $0.formatted(date: .omitted, time: .shortened) }
                    let range = t.dueDate.map { "\($0.formatted(date: .omitted, time: .shortened))–\($0.addingTimeInterval(Double(minutes) * 60).formatted(date: .omitted, time: .shortened))" }
                    // One fixed layout (no trial measuring, so the calendar stays quick to lay out):
                    // on the wide day timeline, the time range and counts on one line; in week and
                    // "No date" columns, the start time, then the counts.
                    Group {
                        if height != nil {
                            HStack(spacing: 6) {
                                if showTime, let range { Text(range) }
                                counts
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 2) {
                                if showTime, let start { Text(start) }
                                HStack(spacing: 6) { counts }
                            }
                        }
                    }
                    .lineLimit(1)
                    .font(small)
                    .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(compact ? 3 : 6)
        .frame(height: height, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 6).fill(
            t.isEvent ? color.opacity(eventOpacity) : Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(t.isEvent ? color.opacity(0.4) : Color.secondary.opacity(0.25)))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// A calendar card. Double-click renames it; quick and full edits are in the right-click menu.
/// `systemDrag` uses macOS drag-and-drop (between days / columns); the day timeline turns it off and moves cards itself.
struct TaskCard: View {
    @EnvironmentObject var app: AppState
    let task: TaskItem
    var compact = false
    var showTime = true
    var height: CGFloat? = nil
    var systemDrag = true
    var onEdit: () -> Void
    @State private var quickEdit = false
    @State private var renaming = false

    var body: some View {
        let t = task
        let color = app.itemColor(t)
        let face = CardFace(task: t, color: color, minutes: app.minutes(t), eventOpacity: app.settings.eventOpacity,
                            scale: app.settings.uiScale, compact: compact, showTime: showTime, height: height,
                            titleField: renaming ? AnyView(RenameField(id: t.id, active: $renaming).environmentObject(app)) : nil)
        face
            .modifier(JustAdded(id: t.id, radius: 6))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { renaming = true }
            .popover(isPresented: $quickEdit, arrowEdge: .trailing) {
                QuickEditPopover(id: t.id, onFullEdit: onEdit).environmentObject(app)
            }
            .modifier(SystemDrag(enabled: systemDrag && !renaming, payload: { app.dragPayload(task: t.id) },
                                 preview: CardFace(task: t, color: color, minutes: app.minutes(t), eventOpacity: max(0.5, app.settings.eventOpacity),
                                                   scale: app.settings.uiScale).frame(width: 190)))
            .contextMenu {
                Button("Rename") { renaming = true }
                Button("Quick Edit…") { quickEdit = true }
                Button("Edit…", action: onEdit)
                Button(t.done ? "Mark Not Done" : "Mark Done") { app.toggleDone(t.id) }
                Button(t.isEvent ? "Make Focus Task" : "Make Event") { app.binding(for: t.id).wrappedValue.isEvent.toggle() }
                if !t.isEvent {
                    Button(t.isStudy ? "Make Due Date" : "Make Study Session") { app.binding(for: t.id).wrappedValue.isStudy.toggle() }
                    if !t.isStudy { Button("Add Study Session") { app.addStudySession(for: t.id) } }
                }
                if !t.isEvent { Button("Focus on This") { app.startTask(t.id) } }
                Button("Duplicate") { app.duplicateTask(t.id) }
                Button("Remove Date") { app.undoable("Remove Date") { app.move(t.id, to: nil) } }.disabled(t.dueDate == nil)
                Divider()
                Button("Delete", role: .destructive) { app.deleteTask(t.id) }
            }
            .accessibilityElement(children: renaming ? .contain : .combine)
            .accessibilityLabel("\(t.isEvent ? "Event" : "Task"): \(t.title)")
            .accessibilityHint("Double-click to rename. Drag to change the time or day.")
            .accessibilityAction(named: "Rename") { renaming = true }
            .accessibilityAction(named: "Quick Edit") { quickEdit = true }
    }
}

struct SystemDrag<Preview: View>: ViewModifier {
    let enabled: Bool
    let payload: () -> String       // asked when the drag starts
    let preview: Preview
    func body(content: Content) -> some View {
        if enabled {
            content.onDrag { NSItemProvider(object: payload() as NSString) } preview: { preview }
        } else {
            content
        }
    }
}

/// A fresh copy glows softly for a moment, so it's clear a new one was added and where.
struct JustAdded: ViewModifier {
    @EnvironmentObject var app: AppState
    let id: UUID
    var radius: CGFloat = 8
    func body(content: Content) -> some View {
        let on = app.highlighted == id
        content.overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(on ? 0.7 : 0), lineWidth: 1.5)
                .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.accentColor.opacity(on ? 0.08 : 0)))
                .animation(.easeOut(duration: 0.5), value: on)
                .allowsHitTesting(false)
        )
    }
}

/// Text that wraps only between words: if one word is wider than the space (a narrow calendar column),
/// the size steps down until the longest word fits, instead of the word being split ("starb/ucks").
/// Decided during layout from the space offered (no measuring state, so no extra update passes).
struct WordSafeText: View {
    let text: String
    let size: CGFloat
    var lines = 3
    static let steps: [CGFloat] = [1, 0.9, 0.8, 0.7]

    var body: some View {
        let words: [Substring] = text.split(whereSeparator: { $0.isWhitespace })
        let word = words.max { $0.count < $1.count }.map { String($0) } ?? text
        WordFitLayout {
            ForEach(Self.steps, id: \.self) { f in Text(word).font(.app(size: size * f)).fixedSize().hidden() }
            ForEach(Self.steps, id: \.self) { f in Text(text).font(.app(size: size * f)).lineLimit(lines) }
            // Last resort when even the smallest size can't fit the longest word: one line ending in "…".
            Text(text).font(.app(size: size * 0.9)).lineLimit(1).truncationMode(.tail)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// Lays out the first text whose longest word fits the width; the others are put away.
/// Subviews: n hidden single-word probes, the n full texts (largest first), then a one-line fallback.
struct WordFitLayout: Layout {
    /// Index among the full texts (0…n-1), or n for the one-line fallback.
    func pick(_ subviews: Subviews, _ width: CGFloat?) -> Int {
        let n = (subviews.count - 1) / 2
        guard let width, n > 0 else { return 0 }
        for i in 0..<n where subviews[i].sizeThatFits(.unspecified).width <= width { return i }
        return n
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let n = (subviews.count - 1) / 2
        guard n > 0 else { return .zero }
        let s = subviews[n + pick(subviews, proposal.width)].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? s.width, height: s.height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let n = (subviews.count - 1) / 2
        let chosen = n + pick(subviews, bounds.width)
        for (i, v) in subviews.enumerated() {
            if i == chosen {
                v.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
            } else {
                v.place(at: CGPoint(x: bounds.minX, y: bounds.minY), proposal: .zero)
            }
        }
    }
}

/// What you see under the pointer while dragging a task.
struct DragChip: View {
    let title: String
    let color: Color
    let scale: Double
    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 8 * scale, height: 8 * scale)
            Text(title).font(.app(size: 13 * scale, weight: .medium)).lineLimit(1)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .frame(maxWidth: 280 * scale)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(color.opacity(0.5)))
    }
}

/// Lets the timeline show where an incoming drag (e.g. from “No date”) will land, before it's dropped.
struct TimelineDrop: DropDelegate {
    var app = AppState.shared
    var hover: (CGFloat?) -> Void
    var perform: (UUID, CGFloat) -> Void
    func dropUpdated(info: DropInfo) -> DropProposal? { hover(info.location.y); return DropProposal(operation: .move) }
    func dropExited(info: DropInfo) { hover(nil) }
    func performDrop(info: DropInfo) -> Bool {
        let y = info.location.y
        hover(nil)
        for p in info.itemProviders(for: [.text]) {
            _ = p.loadObject(ofClass: NSString.self) { obj, _ in
                if let s = obj as? String {
                    let ids = droppedIDs([s])
                    DispatchQueue.main.async { app.undoable(app.copyKeyHeld ? "Duplicate Task" : "Move Task") { for id in ids { perform(id, y) } } }
                }
            }
        }
        return true
    }
}

// MARK: Shared item controls (popover + editor)

struct DurationRow: View {
    @EnvironmentObject var app: AppState
    let id: UUID
    var body: some View {
        let t = app.binding(for: id)
        let item = t.wrappedValue
        HStack {
            Text("Length")
            Spacer()
            Text(fmtDuration(app.minutes(item)) + (item.durationMinutes == nil ? " (auto)" : "")).monospacedDigit()
                .foregroundStyle(item.durationMinutes == nil ? .secondary : .primary)
            Stepper("Length", value: Binding(get: { app.minutes(item) }, set: { t.wrappedValue.durationMinutes = min(1440, max(5, $0)) }),
                    in: 5...1440, step: 15).labelsHidden()
            if item.durationMinutes != nil {
                Button("Auto") { t.wrappedValue.durationMinutes = nil }.controlSize(.small)
                    .help(item.isEvent ? "Use the default event length" : "Match planned pomodoros")
            }
        }
    }
}

struct ColorRow: View {
    @EnvironmentObject var app: AppState
    let id: UUID
    static let swatches = ["#7BC47F", "#5AA9E6", "#F4A259", "#E5484D", "#B388EB", "#F7D154", "#4ECDC4", "#8E8E93"]
    var body: some View {
        let t = app.binding(for: id)
        let current = t.wrappedValue.color
        HStack(spacing: 6) {
            Text("Color")
            Spacer()
            Button { t.wrappedValue.color = nil } label: {
                Image.lucide("ban").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).help("Automatic color").accessibilityLabel("Automatic color")
            ForEach(Self.swatches, id: \.self) { hex in
                Button { t.wrappedValue.color = hex } label: {
                    Circle().fill(Color(hex: hex)).frame(width: 16, height: 16)
                        .overlay(Circle().stroke(Color.primary, lineWidth: current == hex ? 2 : 0).padding(-3))
                }
                .buttonStyle(.plain).accessibilityLabel("Color \(hex)")
            }
            ColorPicker("Custom color", selection: Binding(get: { app.itemColor(t.wrappedValue) }, set: { t.wrappedValue.color = $0.hex }),
                        supportsOpacity: false).labelsHidden()
        }
    }
}

struct ReminderRow: View {
    @EnvironmentObject var app: AppState
    let id: UUID
    var body: some View {
        let t = app.binding(for: id)
        let item = t.wrappedValue
        let options = [0, 5, 10, 15, 30, 60, 120, 1440]
        let current: Int = {
            guard let r = item.reminder, let d = item.dueDate else { return -1 }
            let m = Int((d.timeIntervalSince(r) / 60).rounded())
            return options.contains(m) ? m : -2
        }()
        Picker("Reminder", selection: Binding(get: { current }, set: { v in
            guard v != -2 else { return }
            t.wrappedValue.reminder = v < 0 ? nil : item.dueDate?.addingTimeInterval(-Double(v) * 60)
            t.wrappedValue.reminderFired = false
        })) {
            Text("None").tag(-1)
            Text("At start").tag(0)
            ForEach(options.dropFirst(), id: \.self) { m in Text("\(m == 1440 ? "1 day" : fmtDuration(m)) before").tag(m) }
            if current == -2 { Text("Custom").tag(-2) }
        }
        .disabled(item.dueDate == nil)
    }
}

struct QuickEditPopover: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    var onFullEdit: () -> Void

    var body: some View {
        let t = app.binding(for: id)
        let item = t.wrappedValue
        VStack(alignment: .leading, spacing: 10) {
            TextField("Title", text: t.title)
                .textFieldStyle(.roundedBorder)
                .font(.app(size: 14 * app.settings.uiScale, weight: .semibold))
            Picker("Type", selection: t.kind) {
                ForEach(ItemKind.allCases) { k in Label(k.label, lucide: k.icon).tag(k) }
            }
            .pickerStyle(.segmented).labelsHidden()
            DatePicker("Starts", selection: Binding(get: { item.dueDate ?? app.defaultDue() }, set: { app.move(id, to: $0) }))
            DurationRow(id: id)
            if !item.isEvent {
                Stepper("Pomodoros planned: \(item.plannedPomodoros)", value: t.plannedPomodoros, in: 0...50)
                Picker("Priority", selection: t.priority) { ForEach(Priority.allCases) { Text($0.label).tag($0) } }
                    .pickerStyle(.segmented)
            }
            ColorRow(id: id)
            ReminderRow(id: id)
            TextField(item.isEvent ? "Notes, location…" : "Notes", text: t.notes, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(2...5)
            HStack {
                Toggle("Done", isOn: Binding(get: { item.done }, set: { _ in app.toggleDone(id) }))
                Spacer()
                Button(role: .destructive) { dismiss(); app.deleteTask(id) } label: { Image.lucide("trash-2") }
                    .help("Delete").accessibilityLabel("Delete")
                Button("All details…") { dismiss(); onFullEdit() }
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}

/// Task/Event switch shown next to calendar add bars.
struct KindPicker: View {
    @Binding var kind: ItemKind
    var body: some View {
        Picker("Type", selection: $kind) {
            ForEach(ItemKind.allCases) { k in Label(k.short, lucide: k.icon).tag(k) }
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .help("Task with a due date (red strip), planned study session (green strip), or event (errand, appointment)")
    }
}

/// Handles a drop of task IDs (dragged cards).
/// Task ids in dropped text (one per line when several selected tasks are dragged together).
func droppedIDs(_ items: [String]) -> [UUID] {
    items.flatMap { $0.split(whereSeparator: \.isNewline) }.compactMap { UUID(uuidString: String($0)) }
}

struct CalendarView: View {
    @EnvironmentObject var app: AppState
    @State private var mode = "Week"
    @State private var anchor = Calendar.current.startOfDay(for: Date())
    @State private var openDay: Date?
    @State private var editing: TaskItem?
    @State private var showDone = true
    @State private var newKind: ItemKind = .task

    private var cal: Calendar { Calendar.current }

    var body: some View {
        Group {
            if let d = openDay {
                DayView(day: Binding(get: { d }, set: { openDay = $0 }),
                        onBack: { anchor = d; openDay = nil },
                        onEdit: { editing = $0 })
            } else {
                VStack(spacing: 0) {
                    header
                    // The quick-add row floats over a fixed slot, so typing in it never makes the calendar
                    // below lay itself out again (that made every keystroke slow).
                    Color.clear
                        .frame(height: 38 * app.settings.uiScale)
                        .frame(maxWidth: .infinity)
                        .overlay {
                            HStack(spacing: 8) {
                                KindPicker(kind: $newKind)
                                QuickEntry(placeholder: newKind == .event ? "Event — e.g. “Get groceries =45m”, Tab for time and date"
                                                        : newKind == .study ? "Study session — Tab for time and date"
                                                        : "Task due — Tab for time and date",
                                           baseDay: cal.startOfDay(for: Date()),
                                           onSubmit: { title, due in app.addTask(title, due: due, context: .all, kind: newKind) })
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.bottom, 10)
                    Divider()
                    HStack(alignment: .top, spacing: 0) {
                        if mode == "Week" { week } else { month }
                        Divider()
                        UnscheduledColumn(onEdit: { editing = $0 }).frame(width: 190 * app.settings.uiScale)
                    }
                }
            }
        }
        .paneTitle("Calendar")
        .sheet(item: $editing) { t in TaskEditor(id: t.id).environmentObject(app) }
    }

    var header: some View {
        HStack(spacing: 10) {
            Button { step(-1) } label: { Image.lucide("chevron-left") }.accessibilityLabel("Previous \(mode.lowercased())")
            Button("Today") { anchor = cal.startOfDay(for: Date()) }
            Button { step(1) } label: { Image.lucide("chevron-right") }.accessibilityLabel("Next \(mode.lowercased())")
            Text(rangeTitle).font(.app(size: 17 * app.settings.uiScale, weight: .semibold))
            Spacer()
            Toggle("Show done", isOn: $showDone)
            Picker("View", selection: $mode) { Text("Week").tag("Week"); Text("Month").tag("Month") }
                .pickerStyle(.segmented).labelsHidden().frame(width: 140)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 6)
    }

    var rangeTitle: String {
        if mode == "Month" { return anchor.formatted(.dateTime.month(.wide).year()) }
        let days = weekDays
        return "\(days[0].formatted(.dateTime.month(.abbreviated).day())) – \(days[6].formatted(.dateTime.month(.abbreviated).day().year()))"
    }

    func step(_ n: Int) {
        anchor = mode == "Week" ? cal.date(byAdding: .day, value: 7 * n, to: anchor)! : cal.date(byAdding: .month, value: n, to: anchor)!
    }

    var weekDays: [Date] {
        let start = cal.dateInterval(of: .weekOfYear, for: anchor)?.start ?? anchor
        return (0..<7).map { cal.date(byAdding: .day, value: $0, to: start)! }
    }

    var week: some View {
        HStack(spacing: 0) {
            ForEach(Array(weekDays.enumerated()), id: \.element) { i, d in
                if i > 0 { Divider() }
                DayColumn(day: d, showDone: showDone, onOpen: { openDay = d }, onEdit: { editing = $0 })
            }
        }
    }

    var month: some View {
        let first = cal.dateInterval(of: .month, for: anchor)?.start ?? anchor
        let gridStart = cal.dateInterval(of: .weekOfYear, for: first)?.start ?? first
        let days = (0..<42).map { cal.date(byAdding: .day, value: $0, to: gridStart)! }
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { i in
                    Text(days[i].formatted(.dateTime.weekday(.abbreviated)))
                        .font(.app(size: 11 * app.settings.uiScale)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 5)
            Divider()
            ForEach(0..<6, id: \.self) { r in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { c in
                        let d = days[r * 7 + c]
                        if c > 0 { Divider() }
                        MonthCell(day: d, inMonth: cal.isDate(d, equalTo: first, toGranularity: .month), showDone: showDone,
                                  onOpen: { openDay = d }, onEdit: { editing = $0 })
                    }
                }
                .frame(maxHeight: .infinity)
                Divider()
            }
        }
    }
}

struct DayColumn: View {
    @EnvironmentObject var app: AppState
    let day: Date
    let showDone: Bool
    var onOpen: () -> Void
    var onEdit: (TaskItem) -> Void
    @State private var targeted = false

    var body: some View {
        let cal = Calendar.current
        let tasks = app.tasks(on: day).filter { showDone || !$0.done }
        let isToday = cal.isDateInToday(day)
        let scale = app.settings.uiScale
        VStack(spacing: 6) {
            Button(action: onOpen) {
                VStack(spacing: 2) {
                    Text(day.formatted(.dateTime.weekday(.abbreviated)))
                        .font(.app(size: 11 * scale)).foregroundStyle(.secondary)
                    Text(day.formatted(.dateTime.day()))
                        .font(.app(size: 18 * scale, weight: isToday ? .semibold : .regular))
                        .foregroundStyle(isToday ? Color.white : Color.primary)
                        .frame(width: 32 * scale, height: 32 * scale)
                        .background(Circle().fill(isToday ? Color.accentColor : Color.clear))
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open this day")
            .accessibilityLabel("Open \(day.formatted(date: .complete, time: .omitted)), \(tasks.count) tasks")
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(tasks) { t in TaskCard(task: t, onEdit: { onEdit(t) }) }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 30)
            }
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(targeted ? Color.accentColor.opacity(0.14) : (cal.isDateInWeekend(day) ? Color.secondary.opacity(0.05) : Color.clear))
        .dropDestination(for: String.self) { items, _ in
            app.dropOnDay(droppedIDs(items), day)
            return true
        } isTargeted: { targeted = $0 }
    }
}

struct MonthCell: View {
    @EnvironmentObject var app: AppState
    let day: Date
    let inMonth: Bool
    let showDone: Bool
    var onOpen: () -> Void
    var onEdit: (TaskItem) -> Void
    @State private var targeted = false

    var body: some View {
        let tasks = app.tasks(on: day).filter { showDone || !$0.done }
        let isToday = Calendar.current.isDateInToday(day)
        let scale = app.settings.uiScale
        VStack(alignment: .leading, spacing: 3) {
            Button(action: onOpen) {
                Text(day.formatted(.dateTime.day()))
                    .font(.app(size: 12 * scale, weight: isToday ? .semibold : .regular))
                    .foregroundStyle(isToday ? Color.white : (inMonth ? Color.primary : Color.secondary))
                    .frame(minWidth: 22 * scale, minHeight: 22 * scale)
                    .background(Circle().fill(isToday ? Color.accentColor : Color.clear))
            }
            .buttonStyle(.plain)
            .help("Open this day")
            .accessibilityLabel("Open \(day.formatted(date: .complete, time: .omitted)), \(tasks.count) tasks")
            ForEach(tasks.prefix(3)) { t in TaskCard(task: t, compact: true, onEdit: { onEdit(t) }) }
            if tasks.count > 3 {
                Button("+\(tasks.count - 3) more", action: onOpen)
                    .buttonStyle(.plain).font(.app(size: 11 * scale)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(targeted ? Color.accentColor.opacity(0.14) : (inMonth ? Color.clear : Color.secondary.opacity(0.05)))
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { items, _ in
            app.dropOnDay(droppedIDs(items), day)
            return true
        } isTargeted: { targeted = $0 }
    }
}

struct UnscheduledColumn: View {
    @EnvironmentObject var app: AppState
    var onEdit: (TaskItem) -> Void
    @State private var targeted = false
    @State private var text = ""

    var body: some View {
        let tasks = app.data.tasks.filter { $0.dueDate == nil && !$0.done }.sorted { $0.priority.rawValue > $1.priority.rawValue }
        VStack(alignment: .leading, spacing: 8) {
            Text("No date").font(.app(size: 14 * app.settings.uiScale, weight: .semibold))
            Text("Drag onto a day or time to schedule. Drop here to clear a date.")
                .font(.app(size: 11 * app.settings.uiScale)).foregroundStyle(.secondary)
            TextField("Add undated task…", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit { app.addTask(text, context: .all); text = "" }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(tasks) { t in TaskCard(task: t, onEdit: { onEdit(t) }) }
                }
                .padding(.bottom, 30)
            }
        }
        .padding(10)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(targeted ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.04))
        .dropDestination(for: String.self) { items, _ in
            app.undoable("Remove Date") { for id in droppedIDs(items) { app.move(id, to: nil) } }
            return true
        } isTargeted: { targeted = $0 }
    }
}

/// One day, either as an hour-by-hour timeline or as a plain list of everything happening.
/// Timeline: drag cards to change time, drag a card's bottom edge to change its length,
/// double-click empty space to add something there. Events sit behind focus tasks.
struct DayView: View {
    @EnvironmentObject var app: AppState
    @Binding var day: Date
    var onBack: () -> Void
    var onEdit: (TaskItem) -> Void
    @State private var targeted = false
    @State private var newKind: ItemKind = .task
    @State private var resizing: (id: UUID, delta: CGFloat)?
    @State private var moving: (id: UUID, dy: CGFloat, offTimeline: Bool)?
    @State private var dropHoverY: CGFloat?
    @State private var shiftDown = false
    @State private var flagMonitor: Any?

    private let gutter: CGFloat = 60
    private var cal: Calendar { Calendar.current }
    private var hourH: CGFloat { CGFloat(app.settings.calendarHourHeight) * app.settings.uiScale }

    struct Block: Identifiable {
        var id: UUID { task.id }
        let task: TaskItem
        let y: CGFloat
        let minutes: Int
        let col: Int
    }

    var body: some View {
        let items = app.tasks(on: day)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button(action: onBack) { Label("Calendar", lucide: "chevron-left") }
                    .keyboardShortcut(.cancelAction)
                Divider().frame(height: 18)
                Button { day = cal.date(byAdding: .day, value: -1, to: day)! } label: { Image.lucide("chevron-left") }
                    .accessibilityLabel("Previous day")
                Button("Today") { day = cal.startOfDay(for: Date()) }
                Button { day = cal.date(byAdding: .day, value: 1, to: day)! } label: { Image.lucide("chevron-right") }
                    .accessibilityLabel("Next day")
                Text(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(.app(size: 17 * app.settings.uiScale, weight: .semibold))
                Spacer()
            }
            .padding(10)
            Color.clear.frame(height: 38 * app.settings.uiScale).frame(maxWidth: .infinity).overlay {
            HStack(spacing: 8) {
                KindPicker(kind: $newKind)
                QuickEntry(placeholder: newKind == .event ? "Event — e.g. “Groceries =45m”, Tab for time"
                                        : newKind == .study ? "Study session — Tab for time" : "Task due — Tab for time",
                           baseDay: day,
                           onSubmit: { title, due in app.addTask(title, due: due, context: .all, kind: newKind) })
            }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            Divider()
            HStack(spacing: 0) {
                timeline(items)
                Divider()
                UnscheduledColumn(onEdit: onEdit).frame(width: 190 * app.settings.uiScale)
            }
        }
    }

    // MARK: Timeline

    func layout(_ items: [TaskItem]) -> ([Block], Int) {
        var blocks: [Block] = []
        var colEnds: [Int] = []
        for t in items {
            guard let d = t.dueDate else { continue }
            let start = cal.component(.hour, from: d) * 60 + cal.component(.minute, from: d)
            let mins = min(app.minutes(t), 24 * 60 - start)
            let col = colEnds.firstIndex { $0 <= start } ?? colEnds.count
            if col == colEnds.count { colEnds.append(start + mins) } else { colEnds[col] = start + mins }
            blocks.append(Block(task: t, y: CGFloat(start) / 60 * hourH, minutes: mins, col: col))
        }
        return (blocks, max(1, colEnds.count))
    }

    func time(atY y: CGFloat) -> Date {
        let mins = min(max(0, Int((y / hourH * 60 / 15).rounded(.down)) * 15), 24 * 60 - 15)
        return cal.date(bySettingHour: mins / 60, minute: mins % 60, second: 0, of: day) ?? day
    }

    func scrollTarget(_ items: [TaskItem]) -> Int {
        if let first = items.compactMap(\.dueDate).min() { return max(0, cal.component(.hour, from: first) - 1) }
        if cal.isDateInToday(day) { return max(0, cal.component(.hour, from: Date()) - 1) }
        return min(23, max(0, app.settings.calendarStartHour))
    }

    // MARK: Dragging & snapping

    /// 15-minute steps, or 5 while Shift is held.
    var step: Int { (shiftDown || NSEvent.modifierFlags.contains(.shift)) ? 5 : 15 }
    var stepHint: String { step == 5 ? "5-min steps" : "hold ⇧ for 5-min steps" }

    func snap(_ minutes: Double) -> Int { Int((minutes / Double(step)).rounded()) * step }
    func y(_ minuteOfDay: Int) -> CGFloat { CGFloat(minuteOfDay) / 60 * hourH }
    func clock(_ minuteOfDay: Int) -> String {
        (cal.date(bySettingHour: minuteOfDay / 60 % 24, minute: minuteOfDay % 60, second: 0, of: day) ?? day)
            .formatted(date: .omitted, time: .shortened)
    }
    func startMinute(_ t: TaskItem) -> Int {
        guard let d = t.dueDate else { return 0 }
        return cal.component(.hour, from: d) * 60 + cal.component(.minute, from: d)
    }

    /// Where a card being moved would start, snapped and kept inside the day.
    func movedStart(_ b: Block, dy: CGFloat) -> Int {
        min(max(0, snap(Double(startMinute(b.task)) + Double(dy / hourH * 60))), 24 * 60 - b.minutes)
    }

    /// Length of a card being resized, snapped.
    func resizedMinutes(_ b: Block, dy: CGFloat) -> Int {
        min(max(step, snap(Double(b.minutes) + Double(dy / hourH * 60))), 24 * 60 - startMinute(b.task))
    }

    func height(_ b: Block) -> CGFloat {
        let mins = resizing?.id == b.id ? resizedMinutes(b, dy: resizing!.delta) : b.minutes
        return max(22, y(mins))
    }

    /// The accent line + label shown while moving, resizing or dropping.
    struct Guide { let y: CGFloat; let text: String }

    var guide: Guide? {
        let items = app.tasks(on: day)
        if let m = moving, let t = items.first(where: { $0.id == m.id }) {
            let b = Block(task: t, y: 0, minutes: min(app.minutes(t), 24 * 60 - startMinute(t)), col: 0)
            if m.offTimeline { return Guide(y: y(startMinute(t)), text: "Release over “No date” to unschedule") }
            let s = movedStart(b, dy: m.dy)
            return Guide(y: y(s), text: "\(clock(s)) – \(clock(s + b.minutes))  ·  \(stepHint)")
        }
        if let r = resizing, let t = items.first(where: { $0.id == r.id }) {
            let b = Block(task: t, y: 0, minutes: min(app.minutes(t), 24 * 60 - startMinute(t)), col: 0)
            let mins = resizedMinutes(b, dy: r.delta)
            let end = startMinute(t) + mins
            return Guide(y: y(end), text: "Ends \(clock(end)) · \(fmtDuration(mins))  ·  \(stepHint)")
        }
        if let h = dropHoverY {
            let s = min(max(0, snap(Double(h / hourH * 60))), 24 * 60 - step)
            return Guide(y: y(s), text: "Drop at \(clock(s))  ·  \(stepHint)")
        }
        return nil
    }

    func chip(_ text: String) -> some View {
        Text(text)
            .font(.app(size: 11 * app.settings.uiScale, weight: .semibold))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Capsule().fill(Color.accentColor))
            .foregroundStyle(.white)
    }

    func moveGesture(_ b: Block, timelineWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("timeline"))
            .onChanged { v in moving = (b.id, v.translation.height, v.location.x > timelineWidth - 2) }
            .onEnded { v in
                if v.location.x > timelineWidth - 2 {
                    app.moveOrCopy(b.id, to: nil)
                } else {
                    let s = movedStart(b, dy: v.translation.height)
                    app.moveOrCopy(b.id, to: cal.date(bySettingHour: s / 60, minute: s % 60, second: 0, of: day))
                }
                moving = nil
            }
    }

    /// Bottom-edge handle: drag to change an item's length.
    func resizeHandle(_ b: Block, x: CGFloat, width: CGFloat) -> some View {
        Rectangle()
            .fill(Color.primary.opacity(resizing?.id == b.id ? 0.3 : 0.001))
            .frame(width: width * 0.5, height: 7)
            .clipShape(Capsule())
            .contentShape(Rectangle())
            .offset(x: x + width * 0.25, y: b.y + height(b) - 5)
            .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("timeline"))
                .onChanged { v in resizing = (b.id, v.translation.height) }
                .onEnded { v in
                    app.binding(for: b.id).wrappedValue.durationMinutes = resizedMinutes(b, dy: v.translation.height)
                    resizing = nil
                })
            .help("Drag to change length (hold ⇧ for 5-min steps)")
            .accessibilityHidden(true)
    }

    /// A card on the timeline; follows the pointer (snapped) while being moved, leaving a dashed outline behind.
    @ViewBuilder
    func blockView(_ b: Block, x: CGFloat, width: CGFloat, raised: Bool, timelineWidth: CGFloat) -> some View {
        let m = moving?.id == b.id ? moving : nil
        let top = m.map { $0.offTimeline ? b.y : y(movedStart(b, dy: $0.dy)) } ?? b.y
        if m != nil {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .frame(width: width, height: height(b))
                .offset(x: x, y: b.y)
                .allowsHitTesting(false)
        }
        TaskCard(task: b.task, compact: height(b) < 40, height: height(b), systemDrag: false, onEdit: { onEdit(b.task) })
            .frame(width: width)
            .shadow(color: .black.opacity(m != nil ? 0.35 : (raised ? 0.15 : 0)), radius: m != nil ? 8 : 2, y: m != nil ? 4 : 1)
            .scaleEffect(m != nil ? 1.02 : 1)
            .opacity(m?.offTimeline == true ? 0.45 : 1)
            .offset(x: x, y: top)
            .zIndex(m != nil ? 10 : (raised ? 2 : 1))
            .gesture(moveGesture(b, timelineWidth: timelineWidth))
        if m == nil {
            resizeHandle(b, x: x, width: width).zIndex(3)
        }
    }

    func timeline(_ items: [TaskItem]) -> some View {
        let (eventBlocks, eventCols) = layout(items.filter(\.isEvent))
        let (taskBlocks, taskCols) = layout(items.filter { !$0.isEvent })
        let eventRanges = eventBlocks.map { ($0.y, $0.y + y($0.minutes)) }
        return GeometryReader { geo in
            let avail = max(120, geo.size.width - gutter - 10)
            let eventW = avail / CGFloat(eventCols)
            let inset = min(150, avail * 0.35)   // focus tasks shift right over events so the event title stays readable
            ScrollViewReader { proxy in
                ScrollView {
                    ZStack(alignment: .topLeading) {
                        VStack(spacing: 0) {
                            ForEach(0..<24, id: \.self) { h in
                                HStack(alignment: .top, spacing: 6) {
                                    Text(cal.date(bySettingHour: h, minute: 0, second: 0, of: day)!.formatted(.dateTime.hour()))
                                        .font(.app(size: 10 * app.settings.uiScale))
                                        .foregroundStyle(.secondary)
                                        .frame(width: gutter - 8, alignment: .trailing)
                                        .offset(y: -6)
                                    Rectangle().fill(Color.secondary.opacity(0.2)).frame(height: 1)
                                }
                                .frame(height: hourH, alignment: .top)
                                .id(h)
                            }
                        }
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2, coordinateSpace: .local) { loc in
                                var t = TaskItem(title: newKind == .event ? "New event" : newKind == .study ? "Study session" : "New task")
                                t.kind = newKind
                                t.dueDate = time(atY: loc.y)
                                app.data.tasks.append(t)
                                onEdit(t)
                            }
                        // Events first, so focus tasks draw on top of them.
                        ForEach(eventBlocks) { b in
                            blockView(b, x: gutter + CGFloat(b.col) * eventW, width: eventW - 4, raised: false, timelineWidth: geo.size.width)
                        }
                        ForEach(taskBlocks) { b in
                            let bottom = b.y + y(b.minutes)
                            let overEvent = eventRanges.contains { $0.0 < bottom && b.y < $0.1 }
                            let left = overEvent ? inset : 0
                            let colW = max(60, (avail - left) / CGFloat(taskCols))
                            blockView(b, x: gutter + left + CGFloat(b.col) * colW, width: colW - 4, raised: overEvent, timelineWidth: geo.size.width)
                        }
                        if cal.isDateInToday(day) {
                            let now = Date()
                            HStack(spacing: 0) {
                                Circle().fill(Color.red).frame(width: 8, height: 8)
                                Rectangle().fill(Color.red).frame(height: 1.5)
                            }
                            .offset(x: gutter - 4, y: y(startMinute(TaskItem(title: "", dueDate: now))) - 4)
                            .frame(width: geo.size.width - gutter + 4)
                            .allowsHitTesting(false)
                        }
                        if let g = guide {
                            Rectangle().fill(Color.accentColor)
                                .frame(width: geo.size.width - gutter, height: 2)
                                .offset(x: gutter - 2, y: g.y - 1)
                                .allowsHitTesting(false)
                                .zIndex(20)
                            chip(g.text)
                                .offset(x: gutter + 6, y: g.y < 26 ? g.y + 6 : g.y - 24)
                                .allowsHitTesting(false)
                                .zIndex(21)
                        }
                    }
                    .frame(height: 24 * hourH)
                    .coordinateSpace(name: "timeline")
                    .background(dropHoverY != nil ? Color.accentColor.opacity(0.05) : Color.clear)
                    .onDrop(of: [.text], delegate: TimelineDrop(
                        hover: { dropHoverY = $0 },
                        perform: { id, dropY in
                            let s = min(max(0, snap(Double(dropY / hourH * 60))), 24 * 60 - step)
                            app.moveOrCopy(id, to: cal.date(bySettingHour: s / 60, minute: s % 60, second: 0, of: day))
                        }))
                }
                .onAppear { proxy.scrollTo(scrollTarget(items), anchor: .top) }
                .onChange(of: day) { proxy.scrollTo(scrollTarget(app.tasks(on: day)), anchor: .top) }
            }
        }
        .onAppear {
            // Re-render as Shift is pressed/released mid-drag so the snapped time updates immediately.
            flagMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { e in
                shiftDown = e.modifierFlags.contains(.shift)
                return e
            }
        }
        .onDisappear { if let m = flagMonitor { NSEvent.removeMonitor(m); flagMonitor = nil } }
    }
}

struct TaskEditor: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    @State private var tagText = ""

    var body: some View {
        let t = app.binding(for: id)
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Title", text: t.title)
                    TextField("Notes", text: t.notes, axis: .vertical).lineLimit(3...8)
                }
                Section {
                    Picker("Priority", selection: t.priority) { ForEach(Priority.allCases) { Text($0.label).tag($0) } }
                        .pickerStyle(.segmented)
                    Picker("Group", selection: t.group) {
                        Text("None").tag(UUID?.none)
                        ForEach(app.data.groups) { Text($0.name).tag(Optional($0.id)) }
                    }
                    TextField("Tags (comma separated)", text: $tagText)
                        .onChange(of: tagText) {
                            t.wrappedValue.tags = tagText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        }
                }
                Section("Calendar") {
                    Picker("Type", selection: t.kind) { ForEach(ItemKind.allCases) { Text($0.label).tag($0) } }
                        .pickerStyle(.segmented)
                    DurationRow(id: id)
                    ColorRow(id: id)
                }
                if !t.wrappedValue.isEvent {
                    Section("Pomodoros") {
                        Stepper("Planned: \(t.wrappedValue.plannedPomodoros)", value: t.plannedPomodoros, in: 0...50)
                        Stepper("Completed: \(t.wrappedValue.completedPomodoros)", value: t.completedPomodoros, in: 0...500)
                    }
                }
                Section("Schedule") {
                    Toggle("Due date", isOn: Binding(get: { t.wrappedValue.dueDate != nil },
                                                     set: { t.wrappedValue.dueDate = $0 ? app.defaultDue() : nil }))
                    if t.wrappedValue.dueDate != nil {
                        DatePicker("Due", selection: Binding(get: { t.wrappedValue.dueDate ?? Date() }, set: { t.wrappedValue.dueDate = $0 }))
                        Picker("Repeat", selection: t.recurrence) { ForEach(Recurrence.allCases, id: \.self) { Text($0.label).tag($0) } }
                    }
                    Toggle("Reminder", isOn: Binding(get: { t.wrappedValue.reminder != nil }, set: {
                        t.wrappedValue.reminder = $0 ? (t.wrappedValue.dueDate ?? Date().addingTimeInterval(3600)) : nil
                        t.wrappedValue.reminderFired = false
                    }))
                    if t.wrappedValue.reminder != nil {
                        DatePicker("Remind at", selection: Binding(get: { t.wrappedValue.reminder ?? Date() }, set: {
                            t.wrappedValue.reminder = $0
                            t.wrappedValue.reminderFired = false
                        }))
                    }
                }
                Section("Subtasks") {
                    ForEach(t.subtasks) { $s in
                        HStack {
                            Toggle("", isOn: $s.done).labelsHidden()
                            TextField("Subtask", text: $s.title).strikethrough(s.done)
                            if let d = s.due {
                                Text(fmtDue(d)).foregroundStyle(.secondary)
                                Button { s.due = nil } label: { Image.lucide("alarm-clock-off") }
                                    .buttonStyle(.borderless).help("Remove subtask date")
                            }
                            Button { t.wrappedValue.subtasks.removeAll { $0.id == s.id } } label: { Image.lucide("circle-minus") }
                                .buttonStyle(.borderless).accessibilityLabel("Delete subtask")
                        }
                    }
                    QuickEntry(placeholder: "Add subtask…", onSubmit: { title, due in app.addSubtask(title, due: due, to: id) })
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("Delete", role: .destructive) { dismiss(); app.deleteTask(id) }
                Button("Add to Calendar") { app.addToCalendar([t.wrappedValue]) }.disabled(t.wrappedValue.dueDate == nil)
                Spacer()
                Button("Focus on This") { app.startTask(id); dismiss() }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 520, height: 640)
        .onAppear { tagText = t.wrappedValue.tags.joined(separator: ", ") }
    }
}

// MARK: - Statistics

/// What you see after clicking a day's plot.
struct DayStatsPopover: View {
    @EnvironmentObject var app: AppState
    let day: Date
    let summary: AppState.DaySummary
    var openGarden: () -> Void

    var body: some View {
        let s = summary
        VStack(alignment: .leading, spacing: 8) {
            Text(day.formatted(.dateTime.weekday(.wide).month(.wide).day().year())).font(.app(size: 15 * AppState.shared.settings.uiScale, weight: .semibold))
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow {
                    Text("Day").foregroundStyle(.secondary)
                    Text(s.mark == "productive" ? "Productive" : s.mark == "unproductive" ? "Unproductive" : "Not marked")
                        .foregroundStyle(s.mark == "productive" ? Color(hex: "#30A46C") : s.mark == "unproductive" ? Color(hex: "#8A8552") : Color.secondary)
                }
                GridRow { Text("Worked").foregroundStyle(.secondary); Text(fmtMinutes(s.hours * 60)) }
                if s.manualHours > 0 && s.timedMin >= 1 {
                    GridRow { Text("").foregroundStyle(.secondary)
                        Text("timer \(fmtMinutes(s.timedMin)) · by hand \(fmtMinutes(s.manualHours * 60))").font(.app(size: 11 * AppState.shared.settings.uiScale)).foregroundStyle(.secondary) }
                }
                if s.pomodoros > 0 { GridRow { Text("Pomodoros").foregroundStyle(.secondary); Text("\(s.pomodoros)") } }
                if s.openSessions > 0 { GridRow { Text("Uninterrupted").foregroundStyle(.secondary); Text("\(s.openSessions) · \(fmtMinutes(s.openMin))") } }
                GridRow { Text("Tasks done").foregroundStyle(.secondary); Text("\(s.tasksDone)") }
                if s.distractions > 0 { GridRow { Text("Distractions").foregroundStyle(.secondary); Text("\(s.distractions)") } }
                if s.flips > 0 { GridRow { Text("Coin flips").foregroundStyle(.secondary); Text("\(s.flips)") } }
            }
            .monospacedDigit()
            Label(s.hasNote ? "Has a journal entry" : "No journal entry", lucide: s.hasNote ? "book-open-text" : "book", size: 12)
                .font(.app(size: 11 * AppState.shared.settings.uiScale)).foregroundStyle(.secondary)
            Button(action: openGarden) { Label(s.journaled ? "Open in Garden" : "Journal This Day", lucide: "sprout") }
                .keyboardShortcut(.defaultAction)
        }
        .font(.app(size: 13 * app.settings.uiScale))
        .padding(14)
        .frame(minWidth: 230, alignment: .leading)
    }
}

/// The garden: one plot per day (month view) or one per month (year view).
struct GardenPlots: View {
    @EnvironmentObject var app: AppState
    @Binding var mode: String        // "Month" | "Year"
    @Binding var anchor: Date        // any day inside the month / year on show
    let summaries: [Date: AppState.DaySummary]
    @State private var selected: Date?

    struct MonthSum {
        var elapsed = 0, journaled = 0, productive = 0, unproductive = 0
        var hours = 0.0
    }

    var cal: Calendar { Calendar.current }
    var unit: Calendar.Component { mode == "Year" ? .year : .month }
    var periodStart: Date { cal.dateInterval(of: unit, for: anchor)?.start ?? anchor }
    var title: String {
        mode == "Year" ? periodStart.formatted(.dateTime.year()) : periodStart.formatted(.dateTime.month(.wide).year())
    }

    func step(_ n: Int) {
        withAnimation(app.motion) {
            anchor = cal.date(byAdding: unit, value: n, to: periodStart) ?? anchor
        }
    }

    var body: some View {
        let small = Font.app(size: 10 * app.settings.uiScale)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("Garden").font(.app(size: 15 * AppState.shared.settings.uiScale, weight: .semibold))
                Spacer()
                Button { step(-1) } label: { Image.lucide("chevron-left") }
                    .accessibilityLabel(mode == "Year" ? "Previous year" : "Previous month")
                Text(title)
                    .font(.app(size: 13 * app.settings.uiScale, weight: .semibold))
                    .frame(minWidth: 130 * app.settings.uiScale)
                    .contentTransition(.numericText())
                Button { step(1) } label: { Image.lucide("chevron-right") }
                    .disabled((cal.date(byAdding: unit, value: 1, to: periodStart) ?? .distantFuture) > app.today)
                    .accessibilityLabel(mode == "Year" ? "Next year" : "Next month")
                Button("Today") {
                    withAnimation(app.motion) { anchor = app.today }
                }
                .disabled(cal.isDate(anchor, equalTo: app.today, toGranularity: unit))
                Picker("View", selection: $mode.animation(app.motion)) {
                    Text("Month").tag("Month")
                    Text("Year").tag("Year")
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 130)
            }
            .buttonStyle(.borderless)

            Group {
                if mode == "Year" { yearGrid } else { monthGrid }
            }
            .id("\(mode)-\(periodStart.timeIntervalSinceReferenceDate)")
            .transition(.opacity)

            // Legend
            HStack(spacing: 14) {
                HStack(spacing: 4) {
                    FlowerView(progress: 1, design: .cosmos, color: Color(hex: FlowerPalette.presets[0].hex), minimal: true).frame(width: 12, height: 16)
                    Text("journaled")
                }
                HStack(spacing: 4) {
                    FruitView(ripeness: .unripe).frame(width: 8, height: 8)
                    FruitView(ripeness: .unripe).frame(width: 13, height: 13)
                    Text("hours worked (full size at \(app.settings.fullFruitHours.formatted())h)")
                }
                HStack(spacing: 4) { FruitView(ripeness: .ripe).frame(width: 13, height: 13); Text("productive") }
                HStack(spacing: 4) { FruitView(ripeness: .moldy).frame(width: 13, height: 13); Text("unproductive") }
                HStack(spacing: 4) { FruitView(ripeness: .unripe).frame(width: 13, height: 13); Text("not marked") }
                Spacer()
            }
            .font(small).foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary.opacity(0.35)))
    }

    // MARK: Month — one plot per day

    var monthGrid: some View {
        let first = periodStart
        let count = cal.range(of: .day, in: .month, for: first)?.count ?? 30
        let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        let symbols = cal.shortWeekdaySymbols
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
            ForEach(0..<7, id: \.self) { i in
                Text(symbols[(i + cal.firstWeekday - 1) % 7])
                    .font(.app(size: 10 * app.settings.uiScale)).foregroundStyle(.secondary)
            }
            ForEach(0..<lead, id: \.self) { _ in Color.clear.frame(height: 1) }
            ForEach(0..<count, id: \.self) { i in
                dayCell(cal.date(byAdding: .day, value: i, to: first)!, number: i + 1)
            }
        }
    }

    func dayCell(_ d: Date, number: Int) -> some View {
        let s = summaries[d] ?? AppState.DaySummary()
        let future = d > app.today
        let isToday = d == app.today
        let label = d.formatted(date: .abbreviated, time: .omitted) + ": "
            + (future ? "not here yet" : s.isEmpty ? "nothing recorded"
               : [s.journaled ? "journaled" : nil,
                  s.hours >= 1.0 / 60 ? "\(fmtMinutes(s.hours * 60)) worked" : nil,
                  s.mark].compactMap { $0 }.joined(separator: ", "))
        return VStack(spacing: 1) {
            DayPlot(day: d, summary: s)
                .frame(width: 48 * app.settings.uiScale, height: 56 * app.settings.uiScale)
            Text("\(number)")
                .font(.app(size: 10 * app.settings.uiScale, weight: isToday ? .semibold : .regular))
                .foregroundStyle(isToday ? Color.primary : Color.secondary)
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color(hex: "#96C98F").opacity(future ? 0.04 : 0.11)))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(selected == d ? 0.7 : isToday ? 0.3 : 0), lineWidth: 1))
        .opacity(future ? 0.55 : 1)
        .contentShape(Rectangle())
        .onTapGesture { if !future { selected = d } }
        .help(label)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityAddTraits(future ? [] : .isButton)
        .popover(isPresented: Binding(get: { selected == d }, set: { if !$0, selected == d { selected = nil } }), arrowEdge: .bottom) {
            DayStatsPopover(day: d, summary: s) {
                selected = nil
                app.openGarden(on: d)
            }
            .environmentObject(app)
        }
    }

    // MARK: Year — one plot per month

    func monthSum(_ start: Date) -> MonthSum {
        var m = MonthSum()
        let count = cal.range(of: .day, in: .month, for: start)?.count ?? 30
        let firstEver = summaries.keys.min() ?? app.today
        for i in 0..<count {
            let d = cal.date(byAdding: .day, value: i, to: start)!
            guard d <= app.today else { break }
            if d >= firstEver { m.elapsed += 1 }
            guard let s = summaries[d] else { continue }
            if s.journaled { m.journaled += 1 }
            if s.mark == "productive" { m.productive += 1 }
            if s.mark == "unproductive" { m.unproductive += 1 }
            m.hours += s.hours
        }
        return m
    }

    var yearGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
            ForEach(0..<12, id: \.self) { i in
                monthCell(cal.date(byAdding: .month, value: i, to: periodStart)!)
            }
        }
    }

    func monthCell(_ start: Date) -> some View {
        let m = monthSum(start)
        let future = start > app.today
        let isNow = cal.isDate(start, equalTo: app.today, toGranularity: .month)
        let (design, color) = app.plotFlower(for: start)
        // The flower opens as more of the month is journaled; the fruit is the average day's hours.
        let fruit = app.fruitSize(hours: m.hours / Double(max(1, m.elapsed)))
        let marked = m.productive + m.unproductive > 0
        let caption = future ? " " : m.elapsed == 0 ? "—"
            : "\(m.journaled) journaled · \(fmtMinutes(m.hours * 60))"
        let label = start.formatted(.dateTime.month(.wide).year()) + ": "
            + (future ? "not here yet" : "\(m.journaled) days journaled, \(fmtMinutes(m.hours * 60)) worked, \(m.productive) productive, \(m.unproductive) unproductive")
        return VStack(spacing: 2) {
            PlotView(flower: m.journaled > 0 ? 0.5 + 0.5 * Double(m.journaled) / Double(max(1, m.elapsed)) : (fruit > 0 ? 0.42 : 0),
                     design: design, color: color,
                     fruit: marked ? max(0.12, fruit) : fruit,
                     ripeness: m.productive > m.unproductive ? .ripe : m.unproductive > m.productive ? .moldy : .unripe,
                     faded: future)
                .frame(width: 76 * app.settings.uiScale, height: 88 * app.settings.uiScale)
            Text(start.formatted(.dateTime.month(.wide)))
                .font(.app(size: 12 * app.settings.uiScale, weight: isNow ? .semibold : .medium))
            Text(caption)
                .font(.app(size: 10 * app.settings.uiScale)).foregroundStyle(.secondary)
                .monospacedDigit().lineLimit(1)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(hex: "#96C98F").opacity(future ? 0.04 : 0.11)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(isNow ? 0.3 : 0), lineWidth: 1))
        .opacity(future ? 0.55 : 1)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !future else { return }
            withAnimation(app.motion) {
                anchor = start
                mode = "Month"
            }
        }
        .help(future ? label : label + " — click to open the month")
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityAddTraits(future ? [] : .isButton)
    }
}

struct StatsView: View {
    @EnvironmentObject var app: AppState
    @AppStorage("statsGardenMode") private var mode = "Month"
    @State private var anchor = Date()

    func card(_ title: String, _ value: String, _ icon: String, sub: String = "") -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, lucide: icon).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.app(size: 24 * app.settings.uiScale, weight: .semibold)).monospacedDigit()
                .contentTransition(.numericText())
            Text(sub.isEmpty ? " " : sub).font(.app(size: 10.5 * app.settings.uiScale)).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary.opacity(0.6)))
        .accessibilityElement(children: .combine)
    }

    func days(_ n: Int) -> String { "\(n) day\(n == 1 ? "" : "s")" }

    func groupName(of taskID: UUID?) -> String {
        guard let id = taskID, let t = app.data.tasks.first(where: { $0.id == id }) else { return "No task" }
        return app.group(t.group)?.name ?? t.project ?? "No group"
    }

    var body: some View {
        let cal = Calendar.current
        let sums = app.daySummaries()
        let unit: Calendar.Component = mode == "Year" ? .year : .month
        let pStart = cal.dateInterval(of: unit, for: anchor)?.start ?? anchor
        let pEnd = cal.date(byAdding: unit, value: 1, to: pStart) ?? pStart
        let title = mode == "Year" ? pStart.formatted(.dateTime.year()) : pStart.formatted(.dateTime.month(.wide).year())

        // The days of this period that have actually happened, starting from your first recorded day.
        let firstEver = sums.keys.min() ?? app.today
        let lastDay = min(app.today, cal.date(byAdding: .day, value: -1, to: pEnd) ?? pEnd)
        let firstDay = max(pStart, firstEver)
        let elapsed = firstDay <= lastDay ? (cal.dateComponents([.day], from: firstDay, to: lastDay).day ?? 0) + 1 : 0
        let inPeriod = sums.filter { $0.key >= pStart && $0.key < pEnd }.map(\.value)
        let hours = inPeriod.reduce(0) { $0 + $1.hours }
        let timed = inPeriod.reduce(0) { $0 + $1.timedMin }
        let manual = inPeriod.reduce(0) { $0 + $1.manualHours }
        let journaled = inPeriod.filter(\.journaled).count
        let productive = inPeriod.filter { $0.mark == "productive" }.count
        let unproductive = inPeriod.filter { $0.mark == "unproductive" }.count
        let active = inPeriod.filter { !$0.isEmpty }.count
        let nothing = max(0, elapsed - active)
        let pomodoros = inPeriod.reduce(0) { $0 + $1.pomodoros }
        let pomodoroMin = inPeriod.reduce(0) { $0 + $1.pomodoroMin }
        let openCount = inPeriod.reduce(0) { $0 + $1.openSessions }
        let openMin = inPeriod.reduce(0) { $0 + $1.openMin }
        let tasksDone = inPeriod.reduce(0) { $0 + $1.tasksDone }

        // Session detail uses the real time span of those journal days.
        let from = app.dayRange(pStart).0, to = app.dayRange(pEnd).0
        let sessions = app.data.sessions.filter { $0.kind == .work && $0.start >= from && $0.start < to }
        let totalMin = sessions.reduce(0) { $0 + $1.minutes }
        let dist = app.data.distractions.filter { $0.date >= from && $0.date < to }
        let flips = app.data.coinFlips.filter { $0.date >= from && $0.date < to }
        let color = app.color(for: .work)
        let byProject = Dictionary(grouping: sessions) { s in
            groupName(of: s.taskID)
        }.mapValues { $0.reduce(0) { $0 + $1.minutes } }.sorted { $0.value > $1.value }
        let byHour = Dictionary(grouping: sessions) { cal.component(.hour, from: $0.start) }
            .mapValues { $0.reduce(0) { $0 + $1.minutes } }

        let today = app.summary(app.today)
        let js = app.journalStreak, ps = app.productiveStreak

        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // Right now
                HStack(spacing: 12) {
                    card("Worked today", fmtMinutes(today.hours * 60), "clock",
                         sub: today.mark == "productive" ? "marked productive" : today.mark == "unproductive" ? "marked unproductive"
                            : today.journaled ? "journaled" : "not journaled yet")
                    card("Journal streak", days(js.current), "flame", sub: "best \(days(js.best))")
                    card("Productive streak", days(ps.current), "thumbs-up", sub: "best \(days(ps.best))")
                    card("Pomodoros today", "\(app.pomodorosToday)", "target",
                         sub: today.openSessions > 0 ? "+ \(today.openSessions) uninterrupted" : "")
                }

                GardenPlots(mode: $mode, anchor: $anchor, summaries: sums)

                // The period on show in the garden
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(title).font(.app(size: 15 * AppState.shared.settings.uiScale, weight: .semibold))
                        Text(elapsed == 0 ? "nothing recorded yet" : "\(days(elapsed)) so far")
                            .font(.app(size: 11 * app.settings.uiScale)).foregroundStyle(.secondary)
                    }
                    Text("Days").font(.app(size: 11 * app.settings.uiScale, weight: .semibold)).foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150 * app.settings.uiScale), spacing: 12)], spacing: 12) {
                        card("Journaled", "\(journaled)", "book-open-text", sub: elapsed > 0 ? "of \(days(elapsed))" : "")
                        card("Productive days", "\(productive)", "thumbs-up",
                             sub: productive + unproductive > 0 ? "\(productive * 100 / (productive + unproductive))% of marked days" : "")
                        card("Unproductive days", "\(unproductive)", "thumbs-down")
                        card("Nothing at all", "\(nothing)", "moon", sub: "no journal, hours or sessions")
                    }
                    Text("Work").font(.app(size: 11 * app.settings.uiScale, weight: .semibold)).foregroundStyle(.secondary)
                        .padding(.top, 4)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150 * app.settings.uiScale), spacing: 12)], spacing: 12) {
                        card("Hours worked", fmtMinutes(hours * 60), "hourglass",
                             sub: manual > 0 ? "timer \(fmtMinutes(timed)) · by hand \(fmtMinutes(manual * 60))" : "all from the timer")
                        card("Pomodoros", "\(pomodoros)", "timer", sub: fmtMinutes(pomodoroMin) + " of focus")
                        card("Uninterrupted", "\(openCount)", "infinity", sub: fmtMinutes(openMin))
                        card("Tasks completed", "\(tasksDone)", "list-checks")
                        card("Distractions", "\(dist.count)", "hand",
                             sub: dist.reduce(0) { $0 + $1.minutes } >= 1 ? fmtMinutes(dist.reduce(0) { $0 + $1.minutes }) + " away" : "")
                        card("Coin flips", "\(flips.count)", "coins",
                             sub: flips.isEmpty ? "" : "\(flips.filter { $0.result == "W" }.count) work · \(flips.filter { $0.result == "R" }.count) relax")
                    }
                }

                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Timer sessions by group").font(.app(size: 15 * AppState.shared.settings.uiScale, weight: .semibold))
                        if byProject.isEmpty { Text("No sessions in \(title)").foregroundStyle(.secondary) }
                        ForEach(byProject, id: \.key) { k, v in
                            HStack {
                                Text(k)
                                Spacer()
                                Text(fmtMinutes(v)).monospacedDigit().foregroundStyle(.secondary)
                            }
                            ProgressView(value: v, total: max(1, totalMin)).tint(color)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Time of day").font(.app(size: 15 * AppState.shared.settings.uiScale, weight: .semibold))
                        Chart((0..<24).map { ($0, byHour[$0] ?? 0) }, id: \.0) { h, m in
                            BarMark(x: .value("Hour", h), y: .value("Minutes", m)).foregroundStyle(color.opacity(0.7))
                        }
                        .chartXScale(domain: 0...23)
                        .frame(height: 140)
                    }
                    .frame(maxWidth: .infinity)
                }

                Text("Recent sessions").font(.app(size: 15 * AppState.shared.settings.uiScale, weight: .semibold))
                let recent = app.data.sessions.suffix(15).reversed()
                if recent.isEmpty { Text("Sessions you run with the timer show up here").foregroundStyle(.secondary) }
                ForEach(Array(recent)) { s in
                    HStack {
                        Circle().fill(app.color(for: s.kind)).frame(width: 8, height: 8)
                        Text(s.label)
                        Text(s.start.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                        if let t = app.data.tasks.first(where: { $0.id == s.taskID }) { Text("· \(t.title)").foregroundStyle(.secondary) }
                        Spacer()
                        if s.pauses > 0 { Text("\(s.pauses) pause\(s.pauses == 1 ? "" : "s")").foregroundStyle(.secondary) }
                        Text(fmtMinutes(s.minutes)).monospacedDigit()
                        Image.lucide(s.completed ? "circle-check" : "circle-x")
                            .foregroundStyle(s.completed ? Color.green : Color.secondary)
                            .accessibilityLabel(s.completed ? "Completed" : "Not finished")
                    }
                }
            }
            .padding(24)
        }
        .paneTitle("Statistics")
        .onAppear { anchor = app.today }
    }
}

// MARK: - Coin flip

func shade(_ c: Color, _ amount: Double) -> Color {
    let n = NSColor(c).usingColorSpace(.sRGB) ?? .gray
    return Color(nsColor: (amount >= 0 ? n.blended(withFraction: amount, of: .white) : n.blended(withFraction: -amount, of: .black)) ?? n)
}

/// One side of the coin: reeded edge, an inner rim, an engraved icon + words, and a glint that slides with the spin.
struct CoinFace: View {
    let work: Bool
    let color: Color
    let size: CGFloat
    var glint: Double = 0   // -1…1: where the light sits

    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [shade(color, 0.22), color, shade(color, -0.2)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            // reeded edge
            Circle()
                .strokeBorder(Color.white.opacity(0.28), style: StrokeStyle(lineWidth: size * 0.035, dash: [size * 0.008, size * 0.012]))
            // raised inner rim
            Circle().strokeBorder(shade(color, -0.3).opacity(0.55), lineWidth: size * 0.014).padding(size * 0.075)
            Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: size * 0.006).padding(size * 0.089)
            VStack(spacing: size * 0.035) {
                Image(systemName: work ? "bolt.fill" : "cup.and.saucer.fill")
                    .font(.app(size: size * (work ? 0.25 : 0.22), weight: .semibold))
                Text(work ? "START\nWORKING" : "RELAX\nFOR A BIT")
                    .font(.system(size: size * 0.082, weight: .heavy, design: .rounded))
                    .tracking(size * 0.008)
                    .multilineTextAlignment(.center)
                    .lineSpacing(-size * 0.01)
            }
            // stamped into the metal: dark letters with a lit lower lip
            .foregroundStyle(shade(color, -0.48))
            .shadow(color: .white.opacity(0.45), radius: 0, y: size * 0.007)
            .shadow(color: .black.opacity(0.18), radius: 0, y: -size * 0.004)
            // glint
            Circle()
                .fill(LinearGradient(stops: [.init(color: .clear, location: 0.25),
                                             .init(color: .white.opacity(0.12 + 0.3 * abs(glint)), location: 0.5),
                                             .init(color: .clear, location: 0.75)],
                                     startPoint: UnitPoint(x: 0, y: 0.5 + glint * 0.8 - 0.5),
                                     endPoint: UnitPoint(x: 1, y: 0.5 + glint * 0.8 + 0.5)))
                .blendMode(.plusLighter)
                .allowsHitTesting(false)
        }
        .frame(width: size, height: size)
        .compositingGroup()
    }
}

/// The coin seen at `angle` degrees around its horizontal axis (0 = work side up, 180 = relax side up), with thickness.
struct Coin: View {
    let angle: Double
    let workColor: Color
    let restColor: Color
    let size: CGFloat

    var body: some View {
        let r = angle * .pi / 180
        let front = cos(r) >= 0
        let edge = size * 0.075
        let rim = shade(front ? workColor : restColor, -0.42)
        ZStack {
            // Edge: stacked discs behind the face, shifted toward the back of the coin.
            ForEach(0..<7, id: \.self) { i in
                Circle()
                    .fill(shade(rim, i == 6 ? -0.15 : Double(i) * 0.03))
                    .frame(width: size, height: size)
                    .rotation3DEffect(.degrees(angle), axis: (1, 0, 0), perspective: 0.35)
                    .offset(y: edge * sin(r) * Double(7 - i) / 7)
            }
            // Solid side of the coin between the stacked discs, with ridges — what you see when it's edge-on.
            if abs(sin(r)) > 0.01 {
                Rectangle()
                    .fill(LinearGradient(colors: [shade(rim, 0.18), rim, shade(rim, -0.2)], startPoint: .leading, endPoint: .trailing))
                    .overlay {
                        HStack(spacing: size * 0.012) {
                            ForEach(0..<Int(size / (size * 0.012 + 1)), id: \.self) { _ in
                                Rectangle().fill(Color.black.opacity(0.16)).frame(width: 1)
                            }
                        }
                    }
                    .frame(width: size * (1 - 0.02 * abs(cos(r))), height: edge * abs(sin(r)))
                    .clipShape(RoundedRectangle(cornerRadius: edge * 0.25))
                    .offset(y: edge * sin(r) / 2)
            }
            CoinFace(work: front, color: front ? workColor : restColor, size: size, glint: sin(r))
                .scaleEffect(y: front ? 1 : -1)   // so the back reads upright once flipped over
                .rotation3DEffect(.degrees(angle), axis: (1, 0, 0), perspective: 0.35)
        }
    }
}

/// Everything about the coin at one moment of a flip — a pure function of time so the motion is exact at any frame rate.
/// `angle` spins it end over end; `roll` turns it in the picture plane (90 = standing on its edge).
struct CoinPose {
    var angle: Double, lift: CGFloat, scale: CGFloat, blur: CGFloat, roll: Double = 0

    static let load = 0.14       // thumb loads: coin dips and tips back
    static let air = 1.12        // up, spinning, slowing so the last few turns are readable
    static let settle = 0.46     // lands, one small bounce, rocks to rest
    static let edgeSettle = 1.15 // lands on its edge and teeters before it stands still
    static func total(edge: Bool) -> Double { load + air + (edge ? edgeSettle : settle) }
    static let height: CGFloat = 150

    static func at(_ t: Double, from: Double, to: Double, fromRoll: Double, edge: Bool) -> CoinPose {
        let tip = -16.0
        if t < load {
            let e = smooth(t / load)
            return CoinPose(angle: from + tip * e, lift: -7 * e, scale: 1 - 0.035 * e, blur: 0, roll: fromRoll)
        }
        if t < load + air {
            let p = (t - load) / air
            let span = to - (from + tip)
            // Fast off the thumb, then decelerating — the result stays a mystery until the last turn or two.
            let spin = 0.4 * p + 0.6 * (1 - pow(1 - p, 3))
            let degPerSec = span * (0.4 + 1.8 * pow(1 - p, 2)) / air
            let h = 4 * p * (1 - p)
            // An edge landing tumbles upright on the way down; otherwise any leftover tilt straightens out early.
            let roll = edge ? 90 * smooth(max(0, (p - 0.5) / 0.5)) : fromRoll * (1 - smooth(min(1, p / 0.35)))
            return CoinPose(angle: from + tip + span * spin,
                            lift: height * h - 7 * pow(1 - p, 6),
                            scale: 1 + 0.13 * sin(.pi * p),
                            blur: min(1.6, degPerSec / 2400),
                            roll: roll)
        }
        if edge {
            // Lands upright, hops once, then teeters side to side — wobbling slower and slower — and stays up.
            let u = min(t - load - air, edgeSettle)
            let hop = 9 * exp(-8 * u) * abs(sin(u * .pi / 0.2))
            return CoinPose(angle: to + 20 * exp(-3.4 * u) * sin(15 * u),
                            lift: hop, scale: 1, blur: 0,
                            roll: 90 + 11 * exp(-3 * u) * sin(10 * u + 0.5) - 11 * exp(-3 * u) * sin(0.5))
        }
        let u = min(t - load - air, settle)
        // One small bounce and a damped rock back to flat.
        let bounce = 13 * exp(-9 * u) * abs(sin(u * .pi / 0.2))
        let rock = 9 * exp(-7.5 * u) * sin(u * 30)
        return CoinPose(angle: to + rock, lift: bounce, scale: 1, blur: 0)
    }

    static func smooth(_ x: Double) -> Double { x * x * (3 - 2 * x) }
}

/// Work or rest? A coin decides. Lives in its own sidebar tab.
struct CoinFlipView: View {
    @EnvironmentObject var app: AppState
    @AppStorage("coinHistory") private var history = ""        // "W"/"R"/"E", newest last
    @AppStorage("coinEdgeNote") private var edgeNote = ""      // written for the next time it lands on its edge
    @AppStorage("coinEdgeLastMessage") private var lastEdgeMessage = -1

    enum Outcome: Equatable { case work, rest, edge(Int) }

    static let edgeChance = 0.02
    static let edgeMessages: [(title: String, subtitle: String)] = [
        ("Go outside!", "It's beautiful, I swear."),
        ("Take a gander outside your window.", "Think about what you are trying to accomplish, right now."),
        ("Why do you believe you are here,", "on this bountiful, wonderful planet?"),
        ("What makes you special?", ""),
        ("“If it's heads, I'll take a nap, and if it's tails, I'll go grab a snac… WHAATT”", "go work :)"),
    ]

    struct Flip { let start: Date; let from: Double; let to: Double; let fromRoll: Double; let outcome: Outcome }
    @State private var flip: Flip?
    @State private var restAngle = 0.0       // 0 = work side up, 180 = relax side up, 90 = on its edge
    @State private var restRoll = 0.0
    @State private var outcome: Outcome?     // nil before the first flip
    @State private var hover = false
    @State private var impact = 0            // dust ring on landing: 0 hidden · 1 just landed · 2 spread out
    @State private var glow = false          // one pulse around the coin on reveal
    @State private var pressed = false       // the Flip button squishes…
    @State private var ripple = true         // …and sends out a ring (true = finished/hidden)
    @State private var noteDraft = ""
    @State private var reveals = 0           // bumps on every landing so the result animates in even when it repeats

    let size: CGFloat = 180
    static let edgeColor = Color(hex: "#D9A441")

    var workColor: Color { app.color(for: .work) }
    var restColor: Color { app.color(for: .shortBreak) }
    func color(_ o: Outcome?) -> Color? {
        switch o {
        case .work: workColor
        case .rest: restColor
        case .edge: Self.edgeColor
        case nil: nil
        }
    }

    var body: some View {
        let accent = flip == nil ? color(outcome) : nil
        VStack(spacing: 0) {
            Spacer(minLength: 10)
            stage
                .background(
                    RadialGradient(colors: [(accent ?? .clear).opacity(0.16), .clear], center: .bottom, startRadius: 10, endRadius: 320)
                        .animation(.easeOut(duration: 0.6), value: accent == nil)
                        .allowsHitTesting(false))
            caption
                .frame(minHeight: 150, alignment: .top)
                .padding(.top, 18)
            Spacer(minLength: 10)
            recent
                .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .paneTitle("Coin Flip")
        .onAppear(perform: runPendingEdgeFlip)
        .onChange(of: app.pendingEdgeFlip) { runPendingEdgeFlip() }
    }

    func runPendingEdgeFlip() {
        guard app.pendingEdgeFlip else { return }
        app.pendingEdgeFlip = false
        // A beat so the window is in front before the coin goes up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { toss(forceEdge: true) }
    }

    // MARK: Stage

    func pose(at date: Date) -> CoinPose {
        guard let f = flip else {
            return CoinPose(angle: restAngle + (hover ? -10 : 0), lift: hover ? 6 : 0, scale: 1, blur: 0, roll: restRoll)
        }
        let edge = f.outcome != .work && f.outcome != .rest
        return CoinPose.at(date.timeIntervalSince(f.start), from: f.from, to: f.to, fromRoll: f.fromRoll, edge: edge)
    }

    var stage: some View {
        TimelineView(.animation(paused: flip == nil)) { ctx in
            stageFrame(pose(at: ctx.date))
        }
        .contentShape(Rectangle())
        .onHover { h in
            guard !app.settings.reduceMotion else { return }
            withAnimation(.ui) { hover = h }
        }
        .onTapGesture { toss() }
        .accessibilityElement()
        .accessibilityLabel("Coin. One side says start working, the other says relax for a bit.")
        .accessibilityHint("Flips the coin")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toss() }
    }

    /// One frame of the stage: ground shadow, landing ring and the coin.
    func stageFrame(_ pose: CoinPose) -> some View {
        let h: CGFloat = max(0, pose.lift) / CoinPose.height
        let upright: CGFloat = abs(sin(pose.roll * .pi / 180))   // 1 = standing on its edge
        let ringColor: Color = color(flip?.outcome ?? outcome) ?? .secondary
        let glowColor: Color = flip == nil ? (color(outcome) ?? .clear) : .clear
        let shadowWidth: CGFloat = size * 0.85 * (1 - 0.45 * h) * (pose.lift < 0 ? 1.04 : 1) * (1 - 0.72 * upright)
        let coinY: CGFloat = -pose.lift - size * 0.12 * (1 - upright) + size * 0.02 * upright
        return ZStack(alignment: .bottom) {
            // Ground shadow: tightens and fades as the coin rises; a sliver when it stands on its edge.
            Ellipse()
                .fill(Color.black.opacity(Double(0.3 * (1 - 0.65 * h))))
                .frame(width: shadowWidth, height: size * 0.11)
                .blur(radius: 6 + 6 * h)
            // Impact: a faint ring that spreads along the ground when it lands.
            Ellipse()
                .stroke(ringColor, lineWidth: 2)
                .frame(width: size * 0.9, height: size * 0.14)
                .scaleEffect(impact == 2 ? 1.9 : 0.9)
                .opacity(impact == 1 ? 0.55 : 0)
            Coin(angle: pose.angle, workColor: workColor, restColor: restColor, size: size)
                .rotationEffect(.degrees(pose.roll))
                .scaleEffect(pose.scale)
                .blur(radius: pose.blur)
                .background(
                    Circle()
                        .stroke(glowColor, lineWidth: 3)
                        .scaleEffect(glow ? 1.42 : 1)
                        .opacity(glow ? 0 : 0.7))
                // Standing on its edge, the bottom of the coin touches the ground.
                .offset(y: coinY)
        }
        .frame(width: size * 2.2, height: size + CoinPose.height + size * 0.35, alignment: .bottom)
    }

    // MARK: Caption

    /// A flip button that visibly reacts — it squishes and sends out a ring — whether clicked or triggered with Space.
    func flipButton(_ title: String, prominent: Bool = false) -> some View {
        let tint = color(outcome) ?? Color.accentColor
        return Button { toss() } label: {
            Label(title, lucide: "refresh-cw").padding(.horizontal, 4)
        }
        .keyboardShortcut(.space, modifiers: [])
        .modifier(ProminentIf(on: prominent, tint: tint))
        .scaleEffect(pressed ? 0.97 : 1)
        .background(
            Capsule()
                .stroke(tint, lineWidth: 2)
                .scaleEffect(ripple ? 1.55 : 1)
                .opacity(ripple ? 0 : 0.7)
                .allowsHitTesting(false))
    }

    struct ProminentIf: ViewModifier {
        let on: Bool
        let tint: Color
        func body(content: Content) -> some View {
            if on { content.buttonStyle(.borderedProminent).tint(tint) } else { content.buttonStyle(.bordered) }
        }
    }

    @ViewBuilder var caption: some View {
        let small = Font.app(size: 13 * app.settings.uiScale)
        let big = Font.app(size: 30 * app.settings.uiScale, weight: .semibold)
        VStack(spacing: 10) {
            switch outcome {
            case .work?, .rest?:
                let work = outcome == .work
                Text(work ? "Start working." : "Relax for a bit.")
                    .font(big)
                    .foregroundStyle(work ? workColor : restColor)
                Text(work ? "\(Int(app.settings.workMinutes)) minutes of focus. The coin believes in you."
                          : "Take \(Int(app.settings.shortBreakMinutes)) minutes. Stretch, refill your water, look out a window.")
                    .font(small).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    if app.isIdle {
                        Button { begin(work) } label: {
                            Label(work ? "Start Focus" : "Start Break", lucide: work ? "zap" : "coffee")
                                .padding(.horizontal, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(work ? workColor : restColor)
                        .keyboardShortcut(.defaultAction)
                    } else {
                        Button("Go to Timer") { app.page = .timer }
                            .help("A session is already in progress")
                    }
                    flipButton("Flip again")
                }
                .controlSize(.large)
                .padding(.top, 4)
            case .edge(let i)?:
                edgeCaption(i, big: big, small: small)
            case nil:
                Text("Work, or rest?").font(big)
                Text("Let the coin decide. Click it, or press Space.")
                    .font(small).foregroundStyle(.secondary)
                flipButton("Flip", prominent: true)
                    .controlSize(.large)
                    .padding(.top, 4)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 520)
        // Let the button's press animation play before the caption steps aside for the coin.
        .opacity(flip == nil ? 1 : 0)
        .offset(y: flip == nil ? 0 : 6)
        .animation(flip == nil ? .easeOut(duration: 0.25) : .easeOut(duration: 0.22).delay(0.2), value: flip == nil)
        .id("\(outcomeKey)-\(reveals)")
        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 14)).combined(with: .scale(scale: 0.96)),
                                removal: .opacity))
    }

    var outcomeKey: String {
        switch outcome { case .work?: "W"; case .rest?: "R"; case .edge(let i)?: "E\(i)"; case nil: "?" }
    }

    @ViewBuilder func edgeCaption(_ i: Int, big: Font, small: Font) -> some View {
        let m = Self.edgeMessages[i]
        Text("It landed on its edge")
            .font(.app(size: 11 * app.settings.uiScale, weight: .semibold))
            .foregroundStyle(Self.edgeColor)
        Text(m.title).font(i == 4 ? .app(size: 20 * app.settings.uiScale, weight: .semibold) : big)
        if !m.subtitle.isEmpty {
            Text(m.subtitle)
                .font(i == 4 ? .app(size: 17 * app.settings.uiScale, weight: .semibold) : small)
                .foregroundStyle(i == 4 ? Self.edgeColor : .secondary)
        }
        VStack(alignment: .leading, spacing: 6) {
            if !edgeNote.isEmpty {
                Label {
                    Text(edgeNote).textSelection(.enabled)
                } icon: {
                    Image.lucide("mail-open", size: 12).foregroundStyle(Self.edgeColor)
                }
                .font(small)
                .help("The note you left for this moment last time")
            }
            HStack(spacing: 6) {
                TextField(edgeNote.isEmpty ? "Leave a note for the next time this happens…" : "Replace it with a new note for next time…",
                          text: $noteDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(saveNote)
                Button("Save", action: saveNote).disabled(noteDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Self.edgeColor.opacity(0.08)))
        .frame(maxWidth: 420)
        .padding(.top, 4)
        HStack(spacing: 10) {
            if i == 4 && app.isIdle {
                Button { begin(true) } label: { Label("Start Focus", lucide: "zap").padding(.horizontal, 6) }
                    .buttonStyle(.borderedProminent).tint(workColor)
            }
            flipButton("Flip again")
        }
        .controlSize(.large)
    }

    func saveNote() {
        let n = noteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        edgeNote = n
        noteDraft = ""
    }

    // MARK: Recent flips

    @ViewBuilder var recent: some View {
        if !history.isEmpty {
            let w = history.filter { $0 == "W" }.count, r = history.filter { $0 == "R" }.count
            let e = history.count - w - r
            HStack(spacing: 6) {
                Text("\(history.count) flip\(history.count == 1 ? "" : "s") · \(w) work · \(r) relax")
                    .font(.app(size: 11 * app.settings.uiScale)).foregroundStyle(.secondary)
                    .monospacedDigit()
                // One gold dot for every time it has landed on its edge.
                ForEach(0..<e, id: \.self) { _ in
                    Circle().fill(Self.edgeColor).frame(width: 7, height: 7)
                }
                .help("Landed on its edge \(e) time\(e == 1 ? "" : "s")")
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(history.count) flips: \(w) work, \(r) relax" + (e > 0 ? ", \(e) on its edge" : ""))
        }
    }

    // MARK: Actions

    func toss(forceEdge: Bool = false) {
        guard flip == nil else { return }
        let o: Outcome
        if forceEdge || Double.random(in: 0..<1) < Self.edgeChance {
            // Don't repeat the previous edge message.
            let choices = Self.edgeMessages.indices.filter { $0 != lastEdgeMessage }
            o = .edge(choices.randomElement()!)
        } else {
            o = Bool.random() ? .work : .rest
        }

        // The press: squish the button and send out a ring.
        withAnimation(.easeOut(duration: 0.08)) { pressed = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            withAnimation(.easeOut(duration: 0.16)) { pressed = false }
        }
        ripple = false
        DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.45)) { ripple = true } }

        if app.settings.reduceMotion {
            withAnimation(.easeInOut(duration: 0.3)) {
                restAngle = o == .work ? 0 : o == .rest ? 180 : 90
                restRoll = o == .work || o == .rest ? 0 : 90
                outcome = o
            }
            record(o)
            return
        }

        let target: Double = o == .work ? 0 : o == .rest ? 180 : 90
        let from = restAngle + (hover ? -10 : 0)
        let minSpin = 1620.0                    // ~4.5 turns, then on to the right side
        let base = from + minSpin
        let extra = ((target - base).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let edge = o != .work && o != .rest
        impact = 0
        glow = false
        flip = Flip(start: Date(), from: from, to: base + extra, fromRoll: restRoll, outcome: o)
        if app.settings.soundEnabled { app.playSound("Tink", volume: 0.25 * app.settings.soundVolume) }

        // Touchdown: thud, haptic, dust ring.
        DispatchQueue.main.asyncAfter(deadline: .now() + CoinPose.load + CoinPose.air) {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            if app.settings.soundEnabled { app.playSound("Pop", volume: 0.5 * app.settings.soundVolume) }
            impact = 1
            DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.55)) { impact = 2 } }
        }
        // At rest: reveal.
        DispatchQueue.main.asyncAfter(deadline: .now() + CoinPose.total(edge: edge)) {
            restAngle = target
            restRoll = edge ? 90 : 0
            flip = nil
            if edge {
                NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
                if app.settings.soundEnabled { app.playSound("Glass", volume: 0.45 * app.settings.soundVolume) }
            }
            withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) { outcome = o; reveals += 1 }
            withAnimation(.easeOut(duration: edge ? 1.1 : 0.7)) { glow = true }
            record(o)
        }
    }

    func record(_ o: Outcome) {
        app.data.coinFlips.append(CoinFlipRecord(date: Date(), result: o == .work ? "W" : o == .rest ? "R" : "E"))
        switch o {
        case .work: history += "W"
        case .rest: history += "R"
        case .edge(let i):
            history += "E"
            lastEdgeMessage = i
            noteDraft = ""
        }
    }

    func begin(_ work: Bool) {
        guard app.isIdle else { return }
        app.setKind(work ? .work : .shortBreak)
        app.start()
        app.page = .timer
    }
}

// MARK: - Settings

struct NumberRow: View {
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step = 1.0
    var unit = ""
    var body: some View {
        HStack {
            Text(label)
            Spacer()
            TextField("", value: $value, format: .number).frame(width: 60).multilineTextAlignment(.trailing).labelsHidden()
            if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
            Stepper("", value: $value, in: range, step: step).labelsHidden()
        }
    }
}

struct IntRow: View {
    let label: String
    @Binding var value: Int
    var range: ClosedRange<Int>
    var body: some View {
        HStack {
            Text(label)
            Spacer()
            TextField("", value: $value, format: .number).frame(width: 60).multilineTextAlignment(.trailing).labelsHidden()
            Stepper("", value: $value, in: range).labelsHidden()
        }
    }
}

struct SoundPicker: View {
    @EnvironmentObject var app: AppState
    let label: String
    @Binding var value: String
    var body: some View {
        HStack {
            Picker(label, selection: $value) {
                ForEach(systemSounds, id: \.self) { Text($0).tag($0) }
                if value.contains("/") { Text((value as NSString).lastPathComponent).tag(value) }
            }
            Button("File…") { if let p = chooseFile([.audio]) { value = p } }
            Button { app.playSound(value) } label: { Image.lucide("play") }.accessibilityLabel("Preview \(label)")
        }
    }
}

/// Edits a [String] as one item per line.
struct LinesEditor: View {
    @Binding var lines: [String]
    @State private var text = ""
    var body: some View {
        TextEditor(text: $text)
            .font(.system(.body, design: .monospaced))
            .frame(height: 90)
            .onAppear { text = lines.joined(separator: "\n") }
            .onChange(of: text) {
                lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }
    }
}

struct SettingsView: View {
    var body: some View {
        TabView {
            TimerSettings().tabItem { Label("Timer", lucide: "timer", size: 20) }
            AlertSettings().tabItem { Label("Sounds & Alerts", lucide: "bell", size: 20) }
            FocusSettings().tabItem { Label("Focus", lucide: "eye-off", size: 20) }
            JournalSettings().tabItem { Label("Journal", lucide: "sprout", size: 20) }
            AppearanceSettings().tabItem { Label("Appearance", lucide: "palette", size: 20) }
            ShortcutSettings().tabItem { Label("Shortcuts", lucide: "keyboard", size: 20) }
            AssistantSettings().tabItem { Label("Assistant", lucide: "sparkles", size: 20) }
            DataSettings().tabItem { Label("Data", lucide: "hard-drive", size: 20) }
        }
        .frame(width: 680, height: 600)
    }
}

struct JournalSettings: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        let s = $app.settings
        Form {
            Section {
                Picker("A new day starts at", selection: s.dayStartHour) {
                    ForEach(0...8, id: \.self) { h in Text(h == 0 ? "Midnight" : "\(h):00 AM").tag(h) }
                }
                LabeledContent("Right now it's", value: app.today.formatted(.dateTime.weekday(.wide).month(.wide).day()))
            } header: { Text("Journal day") } footer: {
                Text("If you stay up past midnight, the day isn't over yet. Until this hour, journaling, marking the day and any work you do all count for the day you're finishing — and your streaks follow the same rule. The to-do list and calendar still use the normal date.")
            }
            Section {
                NumberRow(label: "Hours for a full-size fruit", value: s.fullFruitHours, range: 1...16, step: 0.5, unit: "h")
                HStack(spacing: 18) {
                    ForEach([(Ripeness.unripe, "Not marked"), (.ripe, "Productive"), (.moldy, "Unproductive")], id: \.1) { r, name in
                        HStack(spacing: 6) {
                            FruitView(ripeness: r).frame(width: 22, height: 22)
                            Text(name).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: { Text("Garden plots") } footer: {
                Text("Every day gets a plot in the Garden and in Statistics. A flower grows when you journal (write a note or mark the day). The fruit grows with the hours you worked — timer sessions plus hours you add by hand — and ripens or molds depending on how you marked the day.")
            }
            FlowerSettings()
        }
        .formStyle(.grouped)
    }
}

struct TimerSettings: View {
    @EnvironmentObject var app: AppState
    @State private var presetName = ""
    @State private var quick = ""

    var body: some View {
        let s = $app.settings
        Form {
            Section("Session lengths") {
                NumberRow(label: "Focus", value: s.workMinutes, range: 1...240, unit: "min")
                NumberRow(label: "Short break", value: s.shortBreakMinutes, range: 1...120, unit: "min")
                NumberRow(label: "Long break", value: s.longBreakMinutes, range: 1...180, unit: "min")
                IntRow(label: "Long break after every", value: s.longBreakEvery, range: 1...20)
                IntRow(label: "Daily goal (pomodoros)", value: s.dailyGoal, range: 1...50)
            }
            Section("Presets") {
                ForEach(app.settings.presets) { p in
                    HStack {
                        Text(p.name)
                        Text("\(Int(p.work))/\(Int(p.shortBreak))/\(Int(p.longBreak)) ×\(p.longEvery)").foregroundStyle(.secondary)
                        Spacer()
                        Button("Apply") { app.apply(p) }
                        Button { app.settings.presets.removeAll { $0.name == p.name } } label: { Image.lucide("trash-2") }
                            .buttonStyle(.borderless).accessibilityLabel("Delete preset \(p.name)")
                    }
                }
                HStack {
                    TextField("Name", text: $presetName)
                    Button("Save current as preset") {
                        let n = presetName.trimmingCharacters(in: .whitespaces)
                        guard !n.isEmpty else { return }
                        app.settings.presets.removeAll { $0.name == n }
                        app.settings.presets.append(Preset(name: n, work: app.settings.workMinutes, shortBreak: app.settings.shortBreakMinutes,
                                                           longBreak: app.settings.longBreakMinutes, longEvery: app.settings.longBreakEvery))
                        presetName = ""
                    }
                }
            }
            Section("Flow") {
                Toggle("Auto-start breaks", isOn: s.autoStartBreaks)
                Toggle("Auto-start focus after a break", isOn: s.autoStartWork)
                TextField("Quick-start buttons (minutes, comma separated)", text: $quick)
                    .onAppear { quick = app.settings.quickStartMinutes.map { String(Int($0)) }.joined(separator: ", ") }
                    .onSubmit { app.settings.quickStartMinutes = quick.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) } }
            }
            Section {
                Button { app.startOpenSession() } label: { Label("Start an Uninterrupted Session", lucide: "infinity") }
            } header: { Text("Uninterrupted sessions") } footer: {
                Text("For work that doesn't need the pomodoro method: no countdown and no breaks. The timer counts up until you press Finish, and the time is logged like any other focus session. Start one from the Timer page (next to Quick start), the Timer menu, or the menu bar.")
            }
            Section("Accountability") {
                IntRow(label: "Max pauses per focus session (0 = unlimited)", value: s.maxPausesPerSession, range: 0...20)
                Toggle("Ask before skipping or resetting a focus session", isOn: s.confirmSkipOrReset)
            }
        }
        .formStyle(.grouped)
    }
}

struct AlertSettings: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        let s = $app.settings
        Form {
            Section("Sound") {
                Toggle("Play sounds", isOn: s.soundEnabled)
                SoundPicker(label: "Focus ends", value: s.workEndSound)
                SoundPicker(label: "Break ends", value: s.breakEndSound)
                SoundPicker(label: "Task reminder", value: s.reminderSound)
                HStack { Text("Volume"); Slider(value: s.soundVolume, in: 0...1) }
                IntRow(label: "Repeat alert sound", value: s.soundRepeats, range: 1...10)
                Toggle("Ticking sound during focus", isOn: s.tickSound)
                if app.settings.tickSound { HStack { Text("Tick volume"); Slider(value: s.tickVolume, in: 0...1) } }
            }
            Section("Notifications") {
                Toggle("Desktop notifications", isOn: s.notificationsEnabled)
                HStack {
                    Button("Send test notification") { app.notify("Pomodoro", "Notifications are working") }
                    Button("Open macOS notification settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                    }
                }
            }
            Section("Visual alerts (no sound needed)") {
                Toggle("Flash the screen when a session ends", isOn: s.visualFlash)
                HStack { Text("Flash strength"); Slider(value: s.flashIntensity, in: 0.1...0.9) }
                Button("Preview flash") { app.flash(NSColor(app.color(for: .work))) }
                Toggle("Bounce the Dock icon", isOn: s.bounceDock)
            }
        }
        .formStyle(.grouped)
    }
}

struct FocusSettings: View {
    @EnvironmentObject var app: AppState
    @Environment(\.openWindow) private var openWindow
    @AppStorage("coinHistory") private var coinHistory = ""
    @State private var confirmClear = false
    var body: some View {
        let s = $app.settings
        Form {
            Section("Focus mode") {
                Toggle("Enter distraction-free mode when focus starts", isOn: s.focusModeOnStart)
                Toggle("Fade controls until the mouse moves", isOn: s.focusHideControls)
            }
            Section {
                HStack {
                    Text("Land on its edge")
                    Spacer()
                    Button("Flip Now") {
                        app.focusMode = false
                        app.page = .coin
                        app.pendingEdgeFlip = true
                        openWindow(id: "main")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    .help("Opens Coin Flip and flips the coin so it lands on its edge")
                }
                HStack {
                    let edges = coinHistory.filter { $0 == "E" }.count
                    Text("Flip counter")
                    Text("\(coinHistory.count) flip\(coinHistory.count == 1 ? "" : "s")" + (edges > 0 ? ", \(edges) on edge" : ""))
                        .foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    Button("Clear…") { confirmClear = true }
                        .disabled(coinHistory.isEmpty)
                }
            } header: { Text("Coin flip") } footer: {
                Text("Clearing resets the flip count and the gold edge dots on the Coin Flip page. Your note for the next edge landing is kept, and so are the flips already written into the Garden.")
            }
            .confirmationDialog("Clear the flip counter?", isPresented: $confirmClear) {
                Button("Clear Counter", role: .destructive) { coinHistory = "" }
            } message: {
                Text("This resets all \(coinHistory.count) flips and can't be undone.")
            }
            Section("Ambient sound") {
                Picker("Sound", selection: s.ambientSound) {
                    ForEach(["Off", "White noise", "Pink noise", "Brown noise", "Custom file"], id: \.self) { Text($0) }
                }
                if app.settings.ambientSound == "Custom file" {
                    HStack {
                        Text(app.settings.ambientFile.isEmpty ? "No file chosen" : (app.settings.ambientFile as NSString).lastPathComponent)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Choose…") { if let p = chooseFile([.audio]) { app.settings.ambientFile = p } }
                    }
                }
                HStack { Text("Volume"); Slider(value: s.ambientVolume, in: 0...1) }
                Toggle("Only during focus (silent on breaks)", isOn: s.ambientOnlyDuringFocus)
            }
            Section {
                Toggle("Block apps during focus", isOn: s.blockApps)
                Picker("When a blocked app opens", selection: s.appBlockAction) {
                    Text("Hide it").tag("hide")
                    Text("Quit it").tag("quit")
                }
                LinesEditor(lines: s.blockedApps)
                Menu("Add a running app") {
                    ForEach(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName).sorted(), id: \.self) { n in
                        Button(n) { if !app.settings.blockedApps.contains(n) { app.settings.blockedApps.append(n) } }
                    }
                }
            } header: { Text("App blocking") } footer: { Text("One app name per line, as shown in the Dock.") }
            Section {
                Toggle("Block websites during focus", isOn: s.blockWebsites)
                Picker("Method", selection: s.siteBlockMethod) {
                    Text("Browser tabs — no password").tag("browser")
                    Text("System-wide — asks for password").tag("hosts")
                }
                LinesEditor(lines: s.blockedSites)
                if app.settings.siteBlockMethod == "hosts" {
                    Button("Unblock all sites now") { app.unblockSitesNow() }
                }
            } header: { Text("Website blocking") } footer: {
                Text(app.settings.siteBlockMethod == "browser"
                     ? "One domain per line. While focusing, a blocked site open in Safari, Chrome, Brave, Edge, Arc or Vivaldi is cleared from the tab. The first time, macOS asks once whether Pomodoro may control that browser. (Firefox and Opera can't be controlled this way.)"
                     : "One domain per line. Blocks every app and browser by editing /etc/hosts. macOS asks for your password when your first focus session starts; sites stay blocked through breaks and are unblocked when you quit, turn this off, or press Unblock.")
            }
        }
        .formStyle(.grouped)
    }
}

struct AppearanceSettings: View {
    @EnvironmentObject var app: AppState
    static let palettes: [(String, String, String, String)] = [
        ("Classic", "#E5484D", "#30A46C", "#0090FF"),
        ("Color-blind safe", "#D55E00", "#009E73", "#0072B2"),
        ("Blue / Orange", "#E69F00", "#56B4E9", "#0072B2"),
        ("Pastel", "#F4978E", "#8CC7A1", "#A0C4FF"),
        ("Monochrome", "#8E8E93", "#636366", "#48484A"),
    ]
    var body: some View {
        let s = $app.settings
        Form {
            Section("Theme") {
                Picker("Appearance", selection: s.theme) {
                    Text("System").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark")
                }.pickerStyle(.segmented)
                HStack {
                    Text("Palettes")
                    ForEach(Self.palettes, id: \.0) { p in
                        Button(p.0) {
                            app.settings.workColor = p.1; app.settings.shortBreakColor = p.2
                            app.settings.longBreakColor = p.3; app.settings.accentColor = p.1
                        }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
                ColorPicker("Focus color", selection: hexBinding(s.workColor), supportsOpacity: false)
                ColorPicker("Short break color", selection: hexBinding(s.shortBreakColor), supportsOpacity: false)
                ColorPicker("Long break color", selection: hexBinding(s.longBreakColor), supportsOpacity: false)
                ColorPicker("Accent color", selection: hexBinding(s.accentColor), supportsOpacity: false)
            }
            Section("Background") {
                HStack {
                    ColorPicker("Background color", selection: hexBinding(s.backgroundColor), supportsOpacity: false)
                    Button("Clear") { app.settings.backgroundColor = "" }
                }
                HStack {
                    Text("Image")
                    Text(app.settings.backgroundImagePath.isEmpty ? "None" : (app.settings.backgroundImagePath as NSString).lastPathComponent)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Choose…") { if let p = chooseFile([.image]) { app.settings.backgroundImagePath = p } }
                    Button("Clear") { app.settings.backgroundImagePath = "" }
                }
                HStack { Text("Image opacity"); Slider(value: s.backgroundOpacity, in: 0.05...1) }
                Toggle("Tint background with the session color", isOn: s.tintBackground)
            }
            Section("Timer") {
                Picker("Style", selection: s.timerStyle) {
                    Text("Ring").tag("ring"); Text("Bar").tag("bar"); Text("Digits only").tag("digits")
                }.pickerStyle(.segmented)
                HStack { Text("Ring / bar thickness"); Slider(value: s.ringWidth, in: 2...40) }
                Picker("Font", selection: s.timerFont) {
                    Text("Rounded").tag("rounded"); Text("Monospaced").tag("monospaced"); Text("Serif").tag("serif"); Text("System").tag("default")
                }
                Picker("Weight", selection: s.timerWeight) {
                    ForEach(["Ultralight", "Thin", "Light", "Regular", "Medium", "Semibold", "Bold", "Heavy"], id: \.self) { Text($0) }
                }
                HStack { Text("Digit size"); Slider(value: s.timerScale, in: 0.5...1.6) }
                Toggle("Show seconds", isOn: s.showSeconds)
                Toggle("Show session dots and daily goal", isOn: s.showSessionDots)
                Toggle("Reduce motion", isOn: s.reduceMotion)
            }
            Section {
                ColorPicker("Event color", selection: hexBinding(s.eventColor), supportsOpacity: false)
                HStack { Text("Event background strength"); Slider(value: s.eventOpacity, in: 0.05...0.6) }
                IntRow(label: "Default event length (minutes)", value: s.defaultEventMinutes, range: 5...1440)
                Toggle("Show today's events in the Today list", isOn: s.eventsInToday)
            } header: { Text("Calendar events") } footer: {
                Text("Events (errands, appointments, anything scheduled) use a light background so they sit behind focus tasks on the day timeline. Any item can also have its own color.")
            }
            Section("Focus session indicator") {
                Toggle("Tint the sidebar while a focus session is active", isOn: s.focusSidebarTint)
                ColorPicker("Tint color", selection: hexBinding(s.focusSidebarColor), supportsOpacity: false)
                HStack { Text("Tint strength"); Slider(value: s.focusSidebarOpacity, in: 0.05...0.5) }
            }
            Section("Accessibility & layout") {
                HStack { Text("Text & UI size"); Slider(value: s.uiScale, in: 0.8...1.8, step: 0.1); Text("\(Int(app.settings.uiScale * 100))%").monospacedDigit() }
                Toggle("Show in menu bar (keeps timer running when window is closed)", isOn: s.showMenuBar)
                Toggle("Show countdown in menu bar", isOn: s.menuBarShowsTime)
                Toggle("Hide Dock icon (menu bar only)", isOn: s.hideDockIcon)
            }
        }
        .formStyle(.grouped)
    }
}

struct ShortcutSettings: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        Form {
            Section {
                Picker("Hold to drag", selection: $app.settings.dragModifier) {
                    Text("Nothing (just drag)").tag("none")
                    Text("Shift ⇧").tag("shift")
                    Text("Option ⌥").tag("option")
                    Text("Command ⌘").tag("command")
                    Text("Control ⌃").tag("control")
                }
            } header: { Text("Dragging") } footer: {
                Text("Tasks, groups and sidebar views drag as soon as you move the mouse. If that gets in your way, choose a key to hold while dragging.")
            }
            Section {
                ForEach(ShortcutAction.allCases, id: \.self) { a in
                    let b = Binding(get: { app.settings.shortcuts[a.rawValue] ?? a.defaultKeys },
                                    set: { app.settings.shortcuts[a.rawValue] = $0 })
                    HStack {
                        Text(a.rawValue)
                        Spacer()
                        TextField("", text: b).frame(width: 170).labelsHidden()
                        Image.lucide(parseShortcut(b.wrappedValue) == nil && !b.wrappedValue.isEmpty ? "triangle-alert" : "check")
                            .foregroundStyle(parseShortcut(b.wrappedValue) == nil && !b.wrappedValue.isEmpty ? Color.orange : Color.secondary)
                    }
                }
                Button("Restore defaults") { app.settings.shortcuts = [:] }
            } header: { Text("Keyboard shortcuts") } footer: {
                Text("Format: modifiers + key, e.g. cmd+shift+f. Modifiers: cmd, shift, opt, ctrl. Keys: a letter/number, return, space, esc, left, right, up, down, tab, delete. Leave empty to disable. In Focus Mode, Esc exits. Every control is also reachable with Tab when Full Keyboard Access is on in macOS.")
            }
        }
        .formStyle(.grouped)
    }
}

struct DataSettings: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        let s = $app.settings
        Form {
            Section {
                HStack {
                    Text(app.dataDir.path).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Choose…") {
                        let p = NSOpenPanel()
                        p.canChooseDirectories = true
                        p.canChooseFiles = false
                        p.canCreateDirectories = true
                        if p.runModal() == .OK, let u = p.url { app.settings.dataFolder = u.path }
                    }
                    Button("Default") { app.settings.dataFolder = "" }
                    Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([app.dataURL]) }
                }
            } header: { Text("Data folder") } footer: {
                Text("Everything is stored locally and works offline. To sync across Macs, pick a folder inside iCloud Drive or Dropbox on each Mac — changes load when you switch back to the app.")
            }
            Section("Backup & export") {
                IntRow(label: "Keep daily automatic backups (days, 0 = off)", value: s.backupsToKeep, range: 0...365)
                HStack {
                    Button("Export everything (JSON)…") { app.exportJSON() }
                    Button("Import…") { app.importJSON() }
                }
                HStack {
                    Button("Export sessions (CSV)…") { app.exportCSV() }
                    Button("Send dated tasks to Calendar") { app.addToCalendar(app.data.tasks.filter { !$0.done }) }
                }
            }
            Section("Tasks") {
                IntRow(label: "Default due hour (0–23)", value: s.defaultDueHour, range: 0...23)
            }
            Section("Calendar") {
                HStack { Text("Hour height in day view"); Slider(value: s.calendarHourHeight, in: 30...140) }
                IntRow(label: "Day view scrolls to this hour when empty", value: s.calendarStartHour, range: 0...23)
            }
            Section {
                HStack {
                    Button("Edit settings.json") {
                        app.saveSettings()
                        let u = AppState.settingsURL
                        if NSWorkspace.shared.urlForApplication(toOpen: u) != nil { NSWorkspace.shared.open(u) } else {
                            NSWorkspace.shared.open([u], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                                    configuration: NSWorkspace.OpenConfiguration())
                        }
                    }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([AppState.settingsURL]) }
                }
                HStack {
                    Button("Reset all settings…") { if confirm("Reset every setting to its default?") { app.settings = Settings() } }
                    Button("Clear statistics…", role: .destructive) {
                        if confirm("Delete all session history?", info: "Tasks are kept.") { app.data.sessions = [] }
                    }
                }
            } header: { Text("Advanced") } footer: {
                Text("Every option lives in settings.json. Edit it in any text editor and switch back to Pomodoro — changes apply instantly. Deleted keys fall back to defaults.")
            }
        }
        .formStyle(.grouped)
    }
}
