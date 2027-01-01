// Assistant.swift — the AI assistant that organises your tasks and calendar.
//
// ┌──────────────────────────────────────────────────────────────────────────────────────────────┐
// │ How a request flows (cheapest first)                                                         │
// │                                                                                              │
// │  1. AssistantQuickCommands  Plain commands are handled on this Mac, free and instant:        │
// │                             "rename essay to essay draft", "move essay to tomorrow 3pm",     │
// │                             "make essay 45m", "essay 3 pomodoros", "split essay into 3",     │
// │                             "duplicate essay", "done essay", "delete essay", "add …".        │
// │  2. AssistantClient         Anything else goes to Claude (default Claude Haiku 5.5, low      │
// │                             effort) with a compact list of your open tasks. Claude replies    │
// │                             only with AssistantActions through one strict tool.              │
// │  3. AssistantActions.apply  Every change, from either path, goes through the same small set  │
// │                             of edits, as ONE undoable step (⌘Z takes it all back).           │
// │                                                                                              │
// │ Names to look for                                                                            │
// │  AssistantAction         what can change: add_task, rename, schedule, set_length,            │
// │                          set_pomodoros, set_group, duplicate, split, complete, delete,       │
// │                          add_subtask, set_kind, set_notes                                    │
// │  AssistantTaskIndex      the "T1, T2…" list sent to Claude, and how T-numbers map back       │
// │  AssistantQuickCommands  the free local parser                                               │
// │  AssistantClient         the one network call (Anthropic Messages API, raw HTTPS)            │
// │  AssistantKeychain       where the API key lives (macOS Keychain, never in settings.json)    │
// │  AssistantModel          chat state: messages, busy flag, token use                          │
// │  AssistantView           the chat page (sidebar ▸ Assistant; drag it to the side)            │
// │  AssistantSettings       Settings ▸ Assistant                                                │
// │  Settings.aiModel / .aiEffort / .aiQuickCommandsFirst   (in Pomodoro.swift)                  │
// └──────────────────────────────────────────────────────────────────────────────────────────────┘

import SwiftUI
import AppKit
import Security

// MARK: - What the assistant can change

/// One edit. Claude sends a list of these (and the local parser makes them too).
/// Every field but `type` is optional; which ones matter depends on the type.
struct AssistantAction: Codable, Equatable {
    var type: String          // see AssistantAction.Kind
    var task: String?         // "T3" from the task list (or, for add_task, unused)
    var title: String?        // add_task, rename, add_subtask
    var date: String?         // "yyyy-MM-dd" (schedule, add_task, duplicate)
    var time: String?         // "HH:mm", 24-hour (schedule, add_task, duplicate)
    var minutes: Int?         // set_length, add_task
    var pomodoros: Int?       // set_pomodoros, add_task
    var count: Int?           // split: how many sessions in total
    var group: String?        // set_group, add_task: a group's name (created if new); "" = no group
    var is_event: Bool?       // set_kind, add_task: true = calendar event, false = focus task
    var is_study: Bool?       // set_kind, add_task: true = planned study session (green), false = due date
    var notes: String?        // set_notes

    enum Kind: String, CaseIterable {
        case add_task, rename, schedule, set_length, set_pomodoros, set_group, duplicate, split,
             complete, delete, add_subtask, set_kind, set_notes
    }

    init(_ type: Kind, task: String? = nil) { self.type = type.rawValue; self.task = task }
}

// MARK: - The task list Claude sees

/// Open tasks numbered T1, T2… in a compact one-line-per-task form (few tokens), and the way back from a number to a task.
struct AssistantTaskIndex {
    let ids: [UUID]

    init(ids: [UUID]) { self.ids = ids }

    init(_ app: AppState) {
        ids = app.data.tasks
            .filter { !$0.done }
            .sorted { ($0.dueDate ?? .distantFuture, $0.order) < ($1.dueDate ?? .distantFuture, $1.order) }
            .prefix(120)
            .map(\.id)
    }

    func id(for ref: String?) -> UUID? {
        guard let ref, ref.uppercased().hasPrefix("T"), let n = Int(ref.dropFirst()), ids.indices.contains(n - 1) else { return nil }
        return ids[n - 1]
    }

    /// e.g. `T3 | Essay | 2027-01-02 15:00 | 50m | 2 pomodoros | group School | event`
    func lines(_ app: AppState) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return ids.enumerated().compactMap { i, id -> String? in
            guard let t = app.data.tasks.first(where: { $0.id == id }) else { return nil }
            var parts = ["T\(i + 1)", t.title]
            parts.append(t.dueDate.map { f.string(from: $0) } ?? "no date")
            parts.append("\(app.minutes(t))m")
            if !t.isEvent { parts.append("\(t.plannedPomodoros) pomodoros") }
            if let g = app.group(t.group) { parts.append("group \(g.name)") }
            if t.isEvent { parts.append("event") } else if t.isStudy { parts.append("study session") }
            if !t.subtasks.isEmpty { parts.append("\(t.subtasks.count) subtasks") }
            return parts.joined(separator: " | ")
        }.joined(separator: "\n")
    }
}

// MARK: - Applying edits

enum AssistantActions {
    /// Applies the edits as one undoable step. Returns a short line per change, for the chat ("Moved Essay to Tomorrow 3:00 PM").
    @discardableResult
    static func apply(_ actions: [AssistantAction], index: AssistantTaskIndex, app: AppState) -> [String] {
        var done: [String] = []
        app.undoable("Assistant Changes") {
            for a in actions {
                if let line = applyOne(a, index: index, app: app) { done.append(line) }
            }
        }
        return done
    }

    private static func title(_ id: UUID, _ app: AppState) -> String { app.data.tasks.first { $0.id == id }?.title ?? "task" }

    private static func applyOne(_ a: AssistantAction, index: AssistantTaskIndex, app: AppState) -> String? {
        guard let kind = AssistantAction.Kind(rawValue: a.type) else { return nil }
        if kind == .add_task { return addTask(a, app) }
        guard let id = index.id(for: a.task), let i = app.data.tasks.firstIndex(where: { $0.id == id }) else { return nil }
        let name = app.data.tasks[i].title
        switch kind {
        case .add_task:
            return nil
        case .rename:
            guard let new = clean(a.title) else { return nil }
            app.data.tasks[i].title = new
            return "Renamed \(name) to \(new)"
        case .schedule:
            let when = date(a.date, a.time, keeping: app.data.tasks[i].dueDate, app)
            app.move(id, to: when)
            return when.map { "Moved \(name) to \(fmtDue($0))" } ?? "Took the date off \(name)"
        case .set_length:
            guard let m = a.minutes, m > 0 else { return nil }
            app.data.tasks[i].durationMinutes = m
            return "\(name) now takes \(fmtDuration(m))"
        case .set_pomodoros:
            guard let n = a.pomodoros, n >= 0 else { return nil }
            app.data.tasks[i].plannedPomodoros = n
            return "\(name): \(n) pomodoro\(n == 1 ? "" : "s") planned"
        case .set_group:
            let g = groupID(a.group, app)
            app.data.tasks[i].group = g
            return g.map { "Moved \(name) to \(app.group($0)?.name ?? "group")" } ?? "Took \(name) out of its group"
        case .duplicate:
            let due: Date?? = (a.date != nil || a.time != nil) ? .some(date(a.date, a.time, keeping: app.data.tasks[i].dueDate, app)) : nil
            guard let c = app.duplicateTask(id, due: due) else { return nil }
            return "Added \(title(c, app))" + (app.data.tasks.first { $0.id == c }?.dueDate.map { " at \(fmtDue($0))" } ?? "")
        case .split:
            return split(id, into: a.count ?? 2, app)
        case .complete:
            if !app.data.tasks[i].done { app.toggleDone(id) }
            return "Checked off \(name)"
        case .delete:
            app.deleteTask(id)
            return "Deleted \(name)"
        case .add_subtask:
            guard let t = clean(a.title) else { return nil }
            app.addSubtask(t, due: nil, to: id)
            return "Added “\(t)” under \(name)"
        case .set_kind:
            guard a.is_event != nil || a.is_study != nil else { return nil }
            var t = app.data.tasks[i]
            if let ev = a.is_event { t.isEvent = ev; if ev { t.isStudy = false } }
            if let st = a.is_study, !t.isEvent { t.isStudy = st }
            app.data.tasks[i] = t
            return "\(name) is now \(t.kind == .event ? "an event" : t.kind == .study ? "a study session" : "a due date")"
        case .set_notes:
            app.data.tasks[i].notes = a.notes ?? ""
            return "Updated notes on \(name)"
        }
    }

    private static func addTask(_ a: AssistantAction, _ app: AppState) -> String? {
        guard let t = clean(a.title) else { return nil }
        var item = TaskItem(title: t)
        item.dueDate = (a.date != nil || a.time != nil) ? date(a.date, a.time, keeping: nil, app) : nil
        if let m = a.minutes, m > 0 { item.durationMinutes = m }
        if let p = a.pomodoros, p >= 0 { item.plannedPomodoros = p }
        item.isEvent = a.is_event ?? false
        item.isStudy = !item.isEvent && (a.is_study ?? false)
        item.group = groupID(a.group, app)
        item.order = (app.data.tasks.map(\.order).min() ?? 1) - 1
        app.data.tasks.append(item)
        app.flash(item.id)
        return "Added \(t)" + (item.dueDate.map { " at \(fmtDue($0))" } ?? "")
    }

    /// One task becomes `n` sessions in a row: the original plus copies "(2)", "(3)"…, each after the last.
    /// Planned pomodoros and any set length are shared out between them.
    static func split(_ id: UUID, into n: Int, _ app: AppState) -> String? {
        let n = min(max(n, 2), 12)
        guard let i = app.data.tasks.firstIndex(where: { $0.id == id }) else { return nil }
        let t = app.data.tasks[i]
        let per = max(1, Int((Double(t.plannedPomodoros) / Double(n)).rounded(.up)))
        app.data.tasks[i].plannedPomodoros = per
        if let m = t.durationMinutes { app.data.tasks[i].durationMinutes = max(5, m / n) }
        var last = id
        for _ in 1..<n { if let c = app.duplicateTask(last) { last = c } }
        return "Split \(t.title) into \(n) sessions"
    }

    private static func clean(_ s: String?) -> String? {
        let t = (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// A group by name (made if it doesn't exist). Empty or nil = no group.
    private static func groupID(_ name: String?, _ app: AppState) -> UUID? {
        guard let n = clean(name) else { return nil }
        return app.data.groups.first { $0.name.localizedCaseInsensitiveCompare(n) == .orderedSame }?.id ?? app.addGroup(n)
    }

    /// "2027-01-02" + "15:30" → a date. A missing part keeps the task's current day / time (or today / the default hour).
    static func date(_ day: String?, _ time: String?, keeping current: Date?, _ app: AppState) -> Date? {
        if day == nil && time == nil { return nil }
        let cal = Calendar.current
        var dayDate = current.map { cal.startOfDay(for: $0) } ?? cal.startOfDay(for: Date())
        if let day {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            dayDate = f.date(from: day) ?? parseDay(day) ?? dayDate
        }
        var hm = current.map { (cal.component(.hour, from: $0), cal.component(.minute, from: $0)) } ?? (app.settings.defaultDueHour, 0)
        if let time, let t = parseTime(time) { hm = t }
        return cal.date(bySettingHour: hm.0, minute: hm.1, second: 0, of: dayDate)
    }
}

// MARK: - Free, local commands

/// Handles plain commands without any AI. Returns nil when the message isn't one of them (then Claude takes it).
/// Several commands can be joined with ";" or new lines; if any part isn't understood, the whole message goes to Claude.
enum AssistantQuickCommands {
    /// Runs the message's commands one after another, each seeing what the one before did ("add X; duplicate X"),
    /// as one undoable step. If any part isn't a plain command, nothing is kept and it returns nil (Claude takes it).
    @MainActor
    static func run(_ text: String, app: AppState) -> [String]? {
        let parts = text.split(whereSeparator: { $0 == ";" || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        // Fast check first: if the first part isn't a command, don't touch anything.
        guard parse(parts[0], index: AssistantTaskIndex(app), app: app) != nil else { return nil }
        let before = app.snapshot()
        var done: [String] = [], ok = true
        app.undoable("Assistant Changes") {
            for p in parts {
                let index = AssistantTaskIndex(app)
                guard let actions = parse(p, index: index, app: app) else { ok = false; break }
                done += AssistantActions.apply(actions, index: index, app: app)
            }
        }
        if !ok { app.revert(from: app.snapshot(), to: before); return nil }
        return done
    }

    static func parse(_ text: String, index: AssistantTaskIndex, app: AppState) -> [AssistantAction]? {
        let parts = text.split(whereSeparator: { $0 == ";" || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        var all: [AssistantAction] = []
        for p in parts {
            guard let a = parseOne(p, index: index, app: app) else { return nil }
            all += a
        }
        return all
    }

    private static func match(_ s: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            Range(m.range(at: i), in: s).map { String(s[$0]) } ?? ""
        }
    }

    private static func parseOne(_ raw: String, index: AssistantTaskIndex, app: AppState) -> [AssistantAction]? {
        let s = raw.trimmingCharacters(in: CharacterSet(charactersIn: " .!"))
        func ref(_ name: String) -> String? { find(name, index: index, app: app) }

        if let m = match(s, #"^(?:rename|call)\s+(.+?)\s+to\s+(.+)$"#), let r = ref(m[1]) {
            var a = AssistantAction(.rename, task: r); a.title = m[2]; return [a]
        }
        if let m = match(s, #"^split\s+(.+?)\s+into\s+(\d+)(?:\s+(?:sessions?|parts?|blocks?))?$"#), let r = ref(m[1]) {
            var a = AssistantAction(.split, task: r); a.count = Int(m[2]); return [a]
        }
        if let m = match(s, #"^(?:duplicate|copy)\s+(.+?)(?:\s+(\d+)\s*(?:times|x))?$"#), let r = ref(m[1]) {
            return Array(repeating: AssistantAction(.duplicate, task: r), count: min(max(Int(m[2]) ?? 1, 1), 10))
        }
        if let m = match(s, #"^(?:make|mark|set)\s+(.+?)\s+(?:as\s+)?(?:a|an)?\s*(study session|study|due date|deadline|event|task)$"#), let r = ref(m[1]) {
            var a = AssistantAction(.set_kind, task: r)
            switch m[2].lowercased() {
            case "event": a.is_event = true
            case "study session", "study": a.is_event = false; a.is_study = true
            default: a.is_event = false; a.is_study = false
            }
            return [a]
        }
        if let m = match(s, #"^(?:done|complete|finish|check off)\s+(.+)$"#), let r = ref(m[1]) {
            return [AssistantAction(.complete, task: r)]
        }
        if let m = match(s, #"^(?:delete|remove)\s+(.+)$"#), let r = ref(m[1]) {
            return [AssistantAction(.delete, task: r)]
        }
        if let m = match(s, #"^(?:set|make|give)?\s*(.+?)\s+(?:to\s+)?(\d+)\s+pomodoros?$"#), let r = ref(m[1]) {
            var a = AssistantAction(.set_pomodoros, task: r); a.pomodoros = Int(m[2]); return [a]
        }
        if let m = match(s, #"^(?:make|set)\s+(.+?)\s+(?:to\s+|last\s+|take\s+)?(\d+(?:\.\d+)?\s*(?:m|min|mins|minutes|h|hr|hrs|hours?)(?:\s*\d+\s*(?:m|min|mins|minutes))?)(?:\s+long)?$"#),
           let r = ref(m[1]), let mins = minutes(m[2]) {
            var a = AssistantAction(.set_length, task: r); a.minutes = mins; return [a]
        }
        if let m = match(s, #"^(?:move|schedule|put|reschedule)\s+(.+?)\s+(?:to|at|on|for)\s+(.+)$"#), let r = ref(m[1]),
           let when = when(m[2], app) {
            var a = AssistantAction(.schedule, task: r); a.date = when.date; a.time = when.time; return [a]
        }
        if let m = match(s, #"^add\s+(.+?)(?:\s+(?:at|on|for)\s+(.+))?$"#) {
            var a = AssistantAction(.add_task)
            a.title = m[1]
            if !m[2].isEmpty {
                guard let w = when(m[2], app) else { return nil }
                a.date = w.date; a.time = w.time
            }
            return [a]
        }
        return nil
    }

    /// "45m", "45 minutes", "1.5h", "2 hours", "1h 30m" → minutes
    static func minutes(_ raw: String) -> Int? {
        let s = raw.lowercased().replacingOccurrences(of: " ", with: "")
        if let m = match(s, #"^(\d+(?:\.\d+)?)(?:h|hr|hrs|hour|hours)$"#), let h = Double(m[1]) { return Int((h * 60).rounded()) }
        let short = s.replacingOccurrences(of: "minutes", with: "m").replacingOccurrences(of: "mins", with: "m")
            .replacingOccurrences(of: "min", with: "m").replacingOccurrences(of: "hours", with: "h")
            .replacingOccurrences(of: "hour", with: "h").replacingOccurrences(of: "hrs", with: "h").replacingOccurrences(of: "hr", with: "h")
        return parseDuration(short)
    }

    /// "tomorrow 3pm", "3pm tomorrow", "friday", "4:30", "tomorrow at 9" → day and/or time, in the action's text form.
    static func when(_ raw: String, _ app: AppState) -> (date: String?, time: String?)? {
        let words = raw.replacingOccurrences(of: " at ", with: " ").split(separator: " ").map(String.init)
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        func out(_ d: Date?, _ t: (Int, Int)?) -> (String?, String?) {
            (d.map { df.string(from: $0) }, t.map { String(format: "%02d:%02d", $0.0, $0.1) })
        }
        if let t = parseTime(raw) { return out(nil, t) }
        // Day and time together first ("tomorrow 3pm"), so the date reader doesn't swallow the time.
        for k in 1..<max(words.count, 1) {
            let a = words[..<k].joined(separator: " "), b = words[k...].joined(separator: " ")
            if let d = parseDay(a), let t = parseTime(b) { return out(d, t) }
            if let t = parseTime(a), let d = parseDay(b) { return out(d, t) }
        }
        if let d = parseDay(raw) { return out(d, nil) }
        return nil
    }

    /// The best match for a task name among the listed tasks: exact, then starts-with, then contains.
    /// Nil when nothing fits or two tasks fit equally (then Claude, which sees the whole list, takes it).
    static func find(_ name: String, index: AssistantTaskIndex, app: AppState) -> String? {
        let q = name.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return nil }
        let titles = index.ids.map { id in app.data.tasks.first { $0.id == id }?.title.lowercased() ?? "" }
        for test in [{ (t: String) in t == q }, { $0.hasPrefix(q) }, { $0.contains(q) }] {
            let hits = titles.indices.filter { test(titles[$0]) }
            if hits.count == 1 { return "T\(hits[0] + 1)" }
            if hits.count > 1 { return nil }
        }
        return nil
    }
}

// MARK: - The API key (macOS Keychain)

enum AssistantKeychain {
    private static let service = "local.pomodoro.app.assistant"
    private static let account = "anthropic-api-key"

    static func read() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        let key = String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return key?.isEmpty == false ? key : nil
    }

    @discardableResult
    static func save(_ key: String) -> Bool {
        delete()
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecValueData as String: Data(key.utf8),
                                // Stays on this Mac: readable only while it's unlocked, never synced or carried to another device.
                                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                kSecAttrSynchronizable as String: false]
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func delete() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}

// MARK: - The one network call

/// Refuses redirects, so the request (and its API key header) can only ever go to api.anthropic.com.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum AssistantClient {
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    /// No disk cache, no cookies, no redirects.
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        return URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
    }()
    static let apiVersion = "2026-10-21"

    /// Models offered in Settings. Haiku is the default: it's plenty for moving tasks around and costs the least.
    static let models: [(id: String, name: String, inPerM: Double, outPerM: Double)] = [
        ("claude-haiku-5-5", "Claude Haiku 5.5 — cheapest, fast", 0.10, 0.50),
        ("claude-sonnet-5-6", "Claude Sonnet 5.6 — smarter planning", 2.00, 10.00),
        ("claude-opus-5-6", "Claude Opus 5.6 — most capable", 4.00, 20.00),
    ]

    struct Reply {
        var actions: [AssistantAction]
        var text: String
        var inputTokens: Int
        var outputTokens: Int
    }

    enum Failure: LocalizedError {
        case noKey, http(Int, String), refused, unreadable
        var errorDescription: String? {
            switch self {
            case .noKey: "Add a Claude API key in Settings ▸ Assistant to use AI for this."
            case .http(401, _): "Claude didn't accept the API key. Check it in Settings ▸ Assistant."
            case .http(429, _): "Too many requests right now. Try again in a moment."
            case .http(_, let m): m
            case .refused: "Claude declined that request."
            case .unreadable: "Claude's answer couldn't be read. Try rephrasing."
            }
        }
    }

    static let system = """
    You organise a student's to-do list and calendar inside a Pomodoro app. You get the open tasks as lines \
    "T<n> | title | yyyy-MM-dd HH:mm or no date | length | pomodoros | group | event or study session" and a request. \
    A plain task's date is when it's due (a test, a deadline); study sessions are time blocked out to prepare for one. \
    Always answer by calling apply_changes once, with the smallest set of actions that does what was asked, \
    and a short friendly reply (one sentence) saying what you did. Refer to existing tasks only by their T-number. \
    Dates are yyyy-MM-dd and times HH:mm (24-hour), in the user's local time. To plan several study sessions for one \
    task, add_task with is_study true (titled "Study: <task>") at times before its due date, or split / duplicate. Don't invent tasks the \
    user didn't ask for. If the request is unclear or impossible, call apply_changes with no actions and ask one \
    short question in reply.
    """

    /// The apply_changes tool: strict, so the answer always matches this schema.
    static var tool: [String: Any] {
        func opt(_ type: String, _ desc: String) -> [String: Any] { ["type": [type, "null"], "description": desc] }
        let action: [String: Any] = [
            "type": "object",
            "additionalProperties": false,
            "required": ["type", "task", "title", "date", "time", "minutes", "pomodoros", "count", "group", "is_event", "is_study", "notes"],
            "properties": [
                "type": ["type": "string", "enum": AssistantAction.Kind.allCases.map(\.rawValue)],
                "task": opt("string", "T-number of an existing task (null for add_task)"),
                "title": opt("string", "add_task / rename / add_subtask: the text"),
                "date": opt("string", "yyyy-MM-dd"),
                "time": opt("string", "HH:mm 24-hour"),
                "minutes": opt("integer", "set_length / add_task: length in minutes"),
                "pomodoros": opt("integer", "set_pomodoros / add_task: planned pomodoros"),
                "count": opt("integer", "split: total number of sessions"),
                "group": opt("string", "set_group / add_task: group name, \"\" for none"),
                "is_event": opt("boolean", "set_kind / add_task: true for an event, false for a focus task"),
                "is_study": opt("boolean", "set_kind / add_task: true for a planned study session, false for a due date"),
                "notes": opt("string", "set_notes: the new notes"),
            ],
        ]
        return [
            "name": "apply_changes",
            "description": "Apply edits to the user's tasks and calendar, and say what was done.",
            "strict": true,
            "input_schema": [
                "type": "object",
                "additionalProperties": false,
                "required": ["actions", "reply"],
                "properties": [
                    "actions": ["type": "array", "items": action],
                    "reply": ["type": "string", "description": "One short sentence for the user."],
                ],
            ],
        ]
    }

    static func send(_ request: String, history: String, index: AssistantTaskIndex, app: AppState) async throws -> Reply {
        guard let key = AssistantKeychain.read() else { throw Failure.noKey }
        let now = Date()
        let stamp = now.formatted(.dateTime.weekday(.wide).year().month().day().hour().minute())
        let groups = app.data.groups.map(\.name).joined(separator: ", ")
        let user = """
        Now: \(stamp). Default event length \(app.settings.defaultEventMinutes)m, one pomodoro is \(Int(app.settings.workMinutes))m.
        Groups: \(groups.isEmpty ? "none" : groups)
        Open tasks:
        \(index.lines(app).isEmpty ? "(none)" : index.lines(app))
        \(history.isEmpty ? "" : "\nEarlier in this chat:\n\(history)\n")
        Request: \(request)
        """
        let body: [String: Any] = [
            "model": app.settings.aiModel,
            "max_tokens": 8000,
            "output_config": ["effort": app.settings.aiEffort],
            "system": system,
            "tools": [tool],
            "tool_choice": ["type": "auto"],
            "messages": [["role": "user", "content": user]],
        ]
        var req = URLRequest(url: endpoint, timeoutInterval: 90)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let message = ((json["error"] as? [String: Any])?["message"] as? String) ?? "Request failed (\(status))."
            throw Failure.http(status, message)
        }
        let usage = json["usage"] as? [String: Any] ?? [:]
        let inTok = usage["input_tokens"] as? Int ?? 0, outTok = usage["output_tokens"] as? Int ?? 0
        if json["stop_reason"] as? String == "refusal" { throw Failure.refused }

        var text = "", actions: [AssistantAction] = []
        for block in json["content"] as? [[String: Any]] ?? [] {
            switch block["type"] as? String {
            case "text": text += (block["text"] as? String) ?? ""
            case "tool_use" where block["name"] as? String == "apply_changes":
                guard let input = block["input"] as? [String: Any] else { continue }
                if let reply = input["reply"] as? String { text = reply }
                if let list = input["actions"], let d = try? JSONSerialization.data(withJSONObject: list),
                   let decoded = try? JSONDecoder().decode([AssistantAction].self, from: d) {
                    actions = decoded
                }
            default: break
            }
        }
        if text.isEmpty && actions.isEmpty { throw Failure.unreadable }
        return Reply(actions: actions, text: text, inputTokens: inTok, outputTokens: outTok)
    }

    /// Rough cost in US dollars, for the footnote under each reply.
    static func cost(model: String, input: Int, output: Int) -> Double? {
        guard let m = models.first(where: { $0.id == model }) else { return nil }
        return Double(input) / 1e6 * m.inPerM + Double(output) / 1e6 * m.outPerM
    }
}

// MARK: - Chat state

struct AssistantMessage: Identifiable, Equatable {
    let id = UUID()
    var fromUser: Bool
    var text: String
    var changes: [String] = []
    var footnote = ""          // "On this Mac · free" or "Claude Haiku 5.5 · 1,240 tokens · <$0.01"
    var isError = false
    var before: AppState.Snapshot? = nil   // for this message's Undo button
    var after: AppState.Snapshot? = nil
    var undone = false

    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.undone == b.undone && a.text == b.text }
}

@MainActor
final class AssistantModel: ObservableObject {
    static let shared = AssistantModel()
    @Published var messages: [AssistantMessage] = []
    @Published var busy = false
    /// Running token totals (kept across launches, reset in Settings).
    @AppStorage("assistantInputTokens") var inputTokens = 0
    @AppStorage("assistantOutputTokens") var outputTokens = 0

    /// Takes back one reply's changes (only the tasks it touched).
    func undo(_ id: UUID, app: AppState) {
        guard let i = messages.firstIndex(where: { $0.id == id }), !messages[i].undone,
              let before = messages[i].before, let after = messages[i].after else { return }
        withAnimation(app.motion) { app.revert(from: after, to: before) }
        messages[i].undone = true
    }

    func send(_ raw: String, app: AppState) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        messages.append(AssistantMessage(fromUser: true, text: text))
        let index = AssistantTaskIndex(app)

        // 1. Free and instant, when it's a plain command.
        let before = app.snapshot()
        if app.settings.aiQuickCommandsFirst, let done = AssistantQuickCommands.run(text, app: app) {
            messages.append(AssistantMessage(fromUser: false, text: done.isEmpty ? "Nothing to change." : "Done.",
                                             changes: done, footnote: "On this Mac · free", before: before, after: app.snapshot()))
            return
        }

        // 2. Claude, with the task list.
        busy = true
        let history = messages.dropLast().suffix(4).map { ($0.fromUser ? "User: " : "You: ") + $0.text }.joined(separator: "\n")
        Task {
            do {
                let reply = try await AssistantClient.send(text, history: history, index: index, app: app)
                let before = app.snapshot()
                let done = AssistantActions.apply(reply.actions, index: index, app: app)
                inputTokens += reply.inputTokens
                outputTokens += reply.outputTokens
                let model = AssistantClient.models.first { $0.id == app.settings.aiModel }?.name.components(separatedBy: " —").first ?? app.settings.aiModel
                let tokens = (reply.inputTokens + reply.outputTokens).formatted()
                let cost = AssistantClient.cost(model: app.settings.aiModel, input: reply.inputTokens, output: reply.outputTokens)
                let costText = cost.map { $0 < 0.01 ? " · <$0.01" : String(format: " · $%.2f", $0) } ?? ""
                messages.append(AssistantMessage(fromUser: false, text: reply.text.isEmpty ? "Done." : reply.text,
                                                 changes: done, footnote: "\(model) · \(tokens) tokens\(costText)",
                                                 before: before, after: app.snapshot()))
            } catch {
                messages.append(AssistantMessage(fromUser: false, text: error.localizedDescription, isError: true))
            }
            busy = false
        }
    }
}

// MARK: - The chat page

struct AssistantView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.inSidePane) private var inSidePane
    @ObservedObject private var model = AssistantModel.shared
    @State private var draft = ""
    @FocusState private var focused: Bool
    @State private var hasKey = AssistantKeychain.read() != nil
    @Environment(\.undoManager) private var undoManager

    static let examples = [
        "Split Essay into 3 study sessions",
        "Move chem study to tomorrow 4pm",
        "Plan 2 sessions for physics HW this weekend",
        "Make all my events 45 minutes",
    ]

    var body: some View {
        let scale = app.settings.uiScale
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if model.messages.isEmpty { intro(scale) }
                        ForEach(model.messages) { m in bubble(m, scale).id(m.id) }
                        if model.busy {
                            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Thinking…").foregroundStyle(.secondary) }
                                .id("busy")
                        }
                    }
                    .padding(.horizontal, inSidePane ? 14 : 28)
                    .padding(.vertical, 12)
                    .frame(maxWidth: 720, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: model.messages.count) {
                    withAnimation(app.motion) { proxy.scrollTo(model.messages.last?.id, anchor: .bottom) }
                }
            }
            composer(scale)
        }
        .paneTitle("Assistant")
        .paneToolbar {
            Button { model.messages = [] } label: { Label("Clear Chat", lucide: "trash-2", size: 16) }
                .help("Clear this chat (your tasks stay as they are)")
                .disabled(model.messages.isEmpty)
        }
        .onAppear {
            hasKey = AssistantKeychain.read() != nil
            DispatchQueue.main.async { focused = true }
        }
    }

    func intro(_ scale: Double) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tell me how to rearrange your tasks and calendar.")
                .font(.app(size: 15 * scale, weight: .medium))
            Text(hasKey ? "Simple commands like “move essay to 3pm” run on this Mac for free; anything else asks Claude."
                        : "Simple commands like “move essay to 3pm” work right away. Add a Claude API key in Settings ▸ Assistant for everything else.")
                .foregroundStyle(.secondary)
            FlowChips(items: Self.examples) { draft = $0; focused = true }
                .padding(.top, 4)
        }
        .padding(.top, 8)
    }

    func bubble(_ m: AssistantMessage, _ scale: Double) -> some View {
        HStack {
            if m.fromUser { Spacer(minLength: 60) }
            VStack(alignment: .leading, spacing: 6) {
                Text(m.text)
                    .foregroundStyle(m.isError ? Color.orange : Color.primary)
                    .textSelection(.enabled)
                if !m.changes.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(m.changes, id: \.self) { c in
                            Label(c, lucide: "check", size: 12).foregroundStyle(.secondary).strikethrough(m.undone)
                        }
                    }
                    .font(.app(size: 12 * scale))
                }
                if !m.footnote.isEmpty || !m.changes.isEmpty {
                    HStack(spacing: 10) {
                        if !m.footnote.isEmpty { Text(m.footnote) }
                        if m.undone {
                            Text("Undone")
                        } else if !m.changes.isEmpty && m.before != nil {
                            Button("Undo") { model.undo(m.id, app: app) }
                                .buttonStyle(.borderless)
                                .help("Take back these changes")
                        }
                    }
                    .font(.app(size: 10.5 * scale))
                    .foregroundStyle(.tertiary)
                }
                if m.isError && !hasKey {
                    SettingsLink { Text("Open Settings") }.buttonStyle(.borderless).font(.app(size: 12 * scale))
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(m.fromUser ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05)))
            if !m.fromUser { Spacer(minLength: 60) }
        }
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    func composer(_ scale: Double) -> some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Ask to move, split, rename, plan…", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .focused($focused)
                .onSubmit(send)
                .disabled(model.busy)
            Button(action: send) { Image.lucide("send-horizontal", size: 16) }
                .buttonStyle(.borderless)
                .foregroundStyle(draft.trimmingCharacters(in: .whitespaces).isEmpty ? Color.secondary : Color.accentColor)
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || model.busy)
                .keyboardShortcut(.return, modifiers: .command)
                .help("Send (Return)")
                .accessibilityLabel("Send")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        .padding(.horizontal, inSidePane ? 12 : 28)
        .padding(.bottom, 14)
        .padding(.top, 6)
    }

    func send() {
        let text = draft
        undoManager?.removeAllActions()   // the typing is about to be cleared; ⌘Z then takes back the assistant's change
        draft = ""
        model.send(text, app: app)
        focused = true
    }
}

/// Example prompts as small soft chips that wrap onto new lines.
struct FlowChips: View {
    let items: [String]
    let pick: (String) -> Void
    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(items, id: \.self) { s in
                Button(s) { pick(s) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Lays children out left to right, wrapping to a new line when a row is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > width { x = 0; y += row + spacing; row = 0 }
            x += s.width + spacing
            row = max(row, s.height)
        }
        return CGSize(width: width, height: y + row)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            row = max(row, s.height)
        }
    }
}

// MARK: - Settings ▸ Assistant

struct AssistantSettings: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var model = AssistantModel.shared
    @State private var keyField = ""
    @State private var hasKey = AssistantKeychain.read() != nil
    @State private var status = ""
    @State private var testing = false

    var body: some View {
        let s = $app.settings
        Form {
            Section {
                if hasKey {
                    HStack {
                        Label("Key saved in your Mac's keychain", lucide: "check")
                        Spacer()
                        Button("Remove Key", role: .destructive) {
                            AssistantKeychain.delete()
                            hasKey = false
                            status = ""
                        }
                    }
                } else {
                    HStack {
                        SecureField("sk-ant-…", text: $keyField)
                        Button("Save") {
                            let k = keyField.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !k.isEmpty else { return }
                            hasKey = AssistantKeychain.save(k)
                            keyField = ""
                            status = hasKey ? "" : "Couldn't save the key to the keychain."
                        }
                        .disabled(keyField.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                HStack {
                    Button(testing ? "Testing…" : "Test Connection", action: test).disabled(!hasKey || testing)
                    if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
                }
            } header: { Text("Claude API key") } footer: {
                Text("Create a key in the Claude Console (platform.claude.com ▸ API keys). It's stored in the macOS Keychain, never in settings.json or your data file. Usage is billed to that Console account.")
            }
            Section {
                Picker("Model", selection: s.aiModel) {
                    ForEach(AssistantClient.models, id: \.id) { Text($0.name).tag($0.id) }
                }
                Picker("Effort", selection: s.aiEffort) {
                    Text("Low — quickest, fewest tokens").tag("low")
                    Text("Medium — more careful planning").tag("medium")
                }
                Toggle("Handle simple commands on this Mac first (free)", isOn: s.aiQuickCommandsFirst)
            } header: { Text("Cost") } footer: {
                Text("Haiku at low effort is plenty for moving, splitting and renaming. Only your open tasks (titles, times, lengths, groups) are sent — never notes, journal entries or sessions.")
            }
            Section {
                let cost = AssistantClient.cost(model: app.settings.aiModel, input: model.inputTokens, output: model.outputTokens)
                LabeledContent("Tokens used", value: "\((model.inputTokens + model.outputTokens).formatted())")
                if let cost { LabeledContent("Roughly", value: cost < 0.01 ? "under $0.01" : String(format: "$%.2f", cost)) }
                Button("Reset Count") { model.inputTokens = 0; model.outputTokens = 0 }
            } header: { Text("Usage") }
        }
        .formStyle(.grouped)
    }

    func test() {
        testing = true
        status = ""
        Task {
            do {
                let reply = try await AssistantClient.send("Say hello in three words. No actions.", history: "",
                                                           index: AssistantTaskIndex(ids: []), app: app)
                model.inputTokens += reply.inputTokens
                model.outputTokens += reply.outputTokens
                status = "Connected"
            } catch {
                status = error.localizedDescription
            }
            testing = false
        }
    }
}
