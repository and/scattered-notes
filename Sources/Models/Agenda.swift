import Foundation

/// A single line pulled out of a note for the dashboard: a checklist item, a dated plan, or both.
public struct AgendaItem: Identifiable, Hashable, Sendable {
    /// A repeating to-do has one item for each day, so its id holds the day
    public var id: String {
        if recurrence != nil, !isDone, let date { return "\(noteID.uuidString)-\(lineIndex)-\(Int(date.timeIntervalSince1970))" }
        return "\(noteID.uuidString)-\(lineIndex)"
    }
    public let noteID: UUID
    public let lineIndex: Int
    public let text: String
    public let isTodo: Bool
    public let isDone: Bool
    /// Start of the day the line refers to, if it mentions one
    public let date: Date?
    /// Start of the day relative words in the line are measured from: when the line was written
    public let writtenOn: Date
    /// Start of the day a checked line was ticked, from its ✅ marker
    public let doneOn: Date?
    /// The rule of a repeating to-do ("every day"), on each of its days and on the record of a ticked day
    public let recurrence: String?

    public init(noteID: UUID, lineIndex: Int, text: String, isTodo: Bool, isDone: Bool, date: Date?,
                writtenOn: Date, doneOn: Date?, recurrence: String? = nil) {
        self.noteID = noteID
        self.lineIndex = lineIndex
        self.text = text
        self.isTodo = isTodo
        self.isDone = isDone
        self.date = date
        self.writtenOn = writtenOn
        self.doneOn = doneOn
        self.recurrence = recurrence
    }
}

/// Scans note content for checklist lines, plain lines that read as plans (see `isPlannedAction(_:)`),
/// and lines that mention a day.
///
/// Recognised day formats (case-insensitive):
/// - `2026-10-28` (optionally prefixed with `@`)
/// - `today`, `tonight`, `tomorrow`
/// - weekday names, e.g. `friday`, `next friday`
/// - `next week` (seven days after the line was written)
/// - `day after tomorrow`, `in 3 days`, `in 2 weeks`
/// - `the day after`, one day after the closest dated line above it
/// - month and day, e.g. `oct 28`, `28 october`, `Oct 28th`
///
/// Relative words resolve against the day the line was written. The app writes that day into the line
/// when the note is saved (see `resolvingDates`), as `📅 2026-10-28` for the day a line refers to and
/// `✅ 2026-10-28` for the day it was ticked, the markers the Obsidian Tasks plugin uses. So "tomorrow"
/// written on Monday means Tuesday even when read or edited later. A line without a `📅` marker,
/// e.g. one written in another editor, resolves against the note's last update.
public enum AgendaExtractor {
    public static func items(from note: Note, calendar: Calendar = .current, now: Date = Date()) -> [AgendaItem] {
        let fallback = calendar.startOfDay(for: note.updatedAt)
        let today = calendar.startOfDay(for: now)
        var result: [AgendaItem] = []
        var previousDate: Date?
        // A log note's time markers are not part of what its lines say
        let content = LogLines.hasStamps(note.content) ? LogLines.parse(note.content, calendar: calendar).text : note.content
        let lines = content.components(separatedBy: .newlines)
        let ticked = tickedDays(in: lines, calendar: calendar)
        let code = codeLines(in: lines)

        for (index, rawLine) in lines.enumerated() where !code.contains(index) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !isHeading(trimmed) else { continue }

            let checklist = checklistState(of: trimmed)
            let marks = markers(in: trimmed, calendar: calendar)
            let reference = fallback

            // A repeating to-do is one item for each of its days not yet ticked
            if let rule = seriesRule(of: trimmed), checklist != true {
                let text = displayText(for: trimmed)
                guard !text.isEmpty else { continue }
                let start = marks.due ?? rule.firstDay(onOrAfter: reference, calendar: calendar)
                let done = ticked[text] ?? []
                let monthDay = rule.monthDay(start: start, ticked: done, calendar: calendar)
                var days = rule.days(from: start, through: today, calendar: calendar, monthDay: monthDay).filter { !done.contains($0) }
                if let upcoming = rule.next(after: today, from: start, calendar: calendar, monthDay: monthDay), !done.contains(upcoming) {
                    days.append(upcoming)
                }
                for day in days {
                    result.append(AgendaItem(
                        noteID: note.id, lineIndex: index, text: text, isTodo: true, isDone: false,
                        date: day, writtenOn: reference, doneOn: nil, recurrence: rule.text))
                }
                previousDate = days.first ?? previousDate
                continue
            }

            // A line that is only a picture is not something to do or a plan
            let words = withoutLinks(withoutMarkers(trimmed))
            if words.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            let date = marks.due ?? parseDate(in: words, reference: reference, previous: previousDate, calendar: calendar)
            if let date { previousDate = date }

            let text = displayText(for: trimmed)
            guard !text.isEmpty else { continue }
            let isTodo = checklist != nil || isPlannedAction(text)
            guard isTodo || date != nil else { continue }

            result.append(AgendaItem(
                noteID: note.id,
                lineIndex: index,
                text: text,
                isTodo: isTodo,
                isDone: checklist ?? false,
                date: date,
                writtenOn: reference,
                doneOn: (checklist ?? false) ? marks.done : nil,
                recurrence: checklist == true ? repeatText(in: trimmed) : nil
            ))
        }
        return result
    }

    // MARK: - Date markers
    private static let dueMarkerRegex = try! NSRegularExpression(pattern: "\\s*📅\\s*(\\d{4})-(\\d{2})-(\\d{2})")
    private static let doneMarkerRegex = try! NSRegularExpression(pattern: "\\s*✅\\s*(\\d{4})-(\\d{2})-(\\d{2})")
    /// `🔁 every day`: the rule of a repeating to-do, up to the next marker or the end of the line
    private static let repeatMarkerRegex = try! NSRegularExpression(
        pattern: "\\s*🔁\\s*((?:(?!📅|✅|\u{23F1}).)*?)\\s*(?=📅|✅|\u{23F1}|$)")
    /// The time marker of a log line (see `LogLines`), taken off wherever a line is read for what it says
    private static let logMarkerRegex = try! NSRegularExpression(pattern: "\\s*\u{23F1}\u{FE0F}?\\s*" + LogLines.stampPattern)

    /// The days written into a line by `📅` and `✅`, as start of day.
    static func markers(in line: String, calendar: Calendar) -> (due: Date?, done: Date?) {
        guard hasMarker(line) else { return (nil, nil) }
        func day(_ regex: NSRegularExpression) -> Date? {
            let ns = line as NSString
            guard let m = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
            let parts = (1...3).map { Int(ns.substring(with: m.range(at: $0))) }
            return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        }
        return (day(dueMarkerRegex), day(doneMarkerRegex))
    }

    /// Whether a text can hold a marker at all; most lines cannot, and this is far cheaper than the patterns.
    private static func hasMarker(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value == 0x1F4C5 || $0.value == 0x2705 || $0.value == 0x23F1 || $0.value == 0x1F501 }
            || (LogLines.mayStartWithStamp(text) && LogLines.withoutStamp(text) != text)
    }

    /// The UTF-16 ranges of the `📅` and `✅` markers in a text, sorted.
    static func markerRanges(in text: String) -> [NSRange] {
        let whole = NSRange(text.startIndex..., in: text)
        return [dueMarkerRegex, doneMarkerRegex, repeatMarkerRegex]
            .flatMap { $0.matches(in: text, range: whole).map(\.range) }
            .sorted { $0.location < $1.location }
    }

    /// Whether two texts are the same apart from the markers the app writes into lines.
    public static func sameIgnoringMarkers(_ a: String, _ b: String) -> Bool {
        a == b || withoutMarkers(a) == withoutMarkers(b)
    }

    /// The line without its `📅` and `✅` markers.
    private static let pictureLinkRegex = try! NSRegularExpression(pattern: "!\\[[^\\]\\n]*\\]\\([^)\\n]*\\)")
    private static let linkRegex = try! NSRegularExpression(pattern: "\\[([^\\]\\n]*)\\]\\([^)\\n]*\\)")

    /// A line as read for dates: pictures taken out and links reduced to their words, so a date in a file
    /// name (`![](attachments/2026-12-03-101500-a1b2.jpg)`) or a web address is never read as a plan
    static func withoutLinks(_ line: String) -> String {
        guard line.contains("](") else { return line }
        var text = pictureLinkRegex.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "")
        text = linkRegex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1")
        return text
    }

    static func withoutMarkers(_ line: String) -> String {
        guard hasMarker(line) else { return line }
        var text = LogLines.withoutStamp(line)
        for regex in [dueMarkerRegex, doneMarkerRegex, repeatMarkerRegex, logMarkerRegex] {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }
        return text
    }

    /// The words of the `🔁` marker of a line, as written
    static func repeatText(in line: String) -> String? {
        guard hasMarker(line) else { return nil }
        let ns = line as NSString
        guard let m = repeatMarkerRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let words = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? nil : words
    }

    /// The rule of a repeating to-do: the one in its `🔁` marker, or else one written in plain words on a
    /// to-do line (an open checklist item, or a line that reads as something to do). nil for any other line.
    static func seriesRule(of line: String) -> Recurrence? {
        if let words = repeatText(in: line), let rule = Recurrence.find(in: words) { return rule }
        let text = displayText(for: line)
        guard checklistState(of: line) == false || (checklistState(of: line) == nil && isPlannedAction(text)) else { return nil }
        // "cancel monthly subscription" is done once: the verb ends the thing that repeats
        if let verb = text.split(whereSeparator: { !$0.isLetter }).first, endingVerbs.contains(verb.lowercased()) { return nil }
        return Recurrence.find(in: text)
    }

    /// Verbs that act once on something that repeats, so the words "monthly" or "every week" after them
    /// describe that thing and are not how often the to-do comes back
    private static let endingVerbs: Set<String> = ["cancel", "stop", "end", "delete", "remove", "unsubscribe", "pause", "quit"]

    /// The days already ticked for each repeating to-do: ticked lines that carry a `🔁` marker and a `📅`
    /// day, by the words of the line
    static func tickedDays(in lines: [String], calendar: Calendar) -> [String: Set<Date>] {
        var result: [String: Set<Date>] = [:]
        for raw in lines where raw.unicodeScalars.contains(where: { $0.value == 0x1F501 }) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard checklistState(of: line) == true, let day = markers(in: line, calendar: calendar).due else { continue }
            result[displayText(for: line), default: []].insert(day)
        }
        return result
    }

    private static func marker(_ symbol: String, _ day: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: " %@ %04d-%02d-%02d", symbol, c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// The note text with line `lineIndex` set to refer to `day`: its `📅` marker is replaced, or added to a
    /// line that had none. A `✅` marker stays. Other lines are left untouched. The marker beats any
    /// date words in the line, so "call the bank tomorrow" with `📅` on Friday means Friday.
    public static func settingDate(_ day: Date, onLine lineIndex: Int, in content: String, calendar: Calendar = .current) -> String {
        if LogLines.hasStamps(content) {
            let log = LogLines.parse(content, calendar: calendar)
            return LogLines.serialize(text: settingDatePlain(day, onLine: lineIndex, in: log.text, calendar: calendar), stamps: log.stamps, calendar: calendar)
        }
        return settingDatePlain(day, onLine: lineIndex, in: content, calendar: calendar)
    }

    private static func settingDatePlain(_ day: Date, onLine lineIndex: Int, in content: String, calendar: Calendar) -> String {
        var lines = content.components(separatedBy: .newlines)
        guard lines.indices.contains(lineIndex) else { return content }
        let marks = markers(in: lines[lineIndex], calendar: calendar)
        let rule = repeatText(in: lines[lineIndex])
        var text = withoutMarkers(lines[lineIndex])
        while let last = text.last, last.isWhitespace { text.removeLast() }
        if let rule { text += " 🔁 " + rule }
        text += marker("📅", calendar.startOfDay(for: day), calendar: calendar)
        if let done = marks.done { text += marker("✅", done, calendar: calendar) }
        lines[lineIndex] = text
        return lines.joined(separator: "\n")
    }

    /// The words of line `lineIndex` without markers, bullets or checkboxes: how a line is recognised
    /// again after it moves, the key `resolvingDates` and the date-change log both use.
    public static func lineKey(onLine lineIndex: Int, in content: String) -> String? {
        let lines = content.components(separatedBy: .newlines)
        guard lines.indices.contains(lineIndex) else { return nil }
        return displayText(for: lines[lineIndex].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The note text with the days written into it. A line whose date comes from a relative word, such as
    /// "call the bank tomorrow", gets `📅` and the day it resolves to; a ticked checklist line gets `✅` and
    /// the day it was ticked; an unticked one loses its `✅`. Lines are matched with `previous`, the text as
    /// last saved, by their words, so a line keeps its days when the editor's copy lacks the markers or the
    /// line is moved. A line already in `previous` without markers counts as written at `previousUpdatedAt`;
    /// any other line was written `now`. Only lines that need a marker change.
    public static func resolvingDates(
        in content: String, previous: String?, previousUpdatedAt: Date?, now: Date, calendar: Calendar = .current
    ) -> String {
        if LogLines.hasStamps(content) {
            // The lines are matched without their time markers, which are put back unchanged afterwards
            let log = LogLines.parse(content, calendar: calendar)
            let resolved = resolvingDatesPlain(in: log.text, previous: previous.map { LogLines.parse($0, calendar: calendar).text },
                                               previousUpdatedAt: previousUpdatedAt, now: now, calendar: calendar)
            return LogLines.serialize(text: resolved, stamps: log.stamps, calendar: calendar)
        }
        return resolvingDatesPlain(in: content, previous: previous, previousUpdatedAt: previousUpdatedAt, now: now, calendar: calendar)
    }

    private static func resolvingDatesPlain(
        in content: String, previous: String?, previousUpdatedAt: Date?, now: Date, calendar: Calendar
    ) -> String {
        let today = calendar.startOfDay(for: now)
        let before = previousUpdatedAt.map { calendar.startOfDay(for: $0) } ?? today
        var known: [String: [(due: Date?, done: Date?, ticked: Bool?)]] = [:]
        for raw in (previous ?? "").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !isHeading(line) else { continue }
            let marks = markers(in: line, calendar: calendar)
            known[displayText(for: line), default: []].append((marks.due, marks.done, checklistState(of: line)))
        }

        var lines = content.components(separatedBy: "\n")
        var previousDate: Date?
        let code = codeLines(in: lines)
        for index in lines.indices where !code.contains(index) {
            let line = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !isHeading(line) else { continue }
            let key = displayText(for: line)
            guard !key.isEmpty else { continue }
            let old = known[key]?.isEmpty == false ? known[key]?.removeFirst() : nil
            let marks = markers(in: line, calendar: calendar)

            // A repeating to-do keeps its rule and its first day in markers; its words are not read as a day
            if let rule = seriesRule(of: line), checklistState(of: line) != true {
                let start = marks.due ?? old?.due ?? rule.firstDay(onOrAfter: old == nil ? today : before, calendar: calendar)
                if repeatText(in: line) != rule.text || marks.due != start || marks.done != nil {
                    var text = withoutMarkers(lines[index])
                    while let last = text.last, last.isWhitespace { text.removeLast() }
                    text += " 🔁 " + rule.text + marker("📅", start, calendar: calendar)
                    lines[index] = text
                }
                previousDate = start
                continue
            }

            var due = marks.due ?? old?.due
            let found = due == nil
                ? parseDay(in: withoutLinks(withoutMarkers(line)), reference: old == nil ? today : before, previous: previousDate, calendar: calendar)
                : nil
            if let found, found.isRelative { due = found.date }
            if let day = due ?? found?.date { previousDate = day }

            var done = marks.done
            switch checklistState(of: line) {
            // A line that was saved unticked is ticked now, so today is its day. Only a line that was
            // already ticked when last saved, without its day, counts as ticked back then.
            case true?: done = marks.done ?? old?.done ?? (old?.ticked == true ? before : today)
            case false?: done = nil
            case nil: break
            }

            guard due != marks.due || done != marks.done else { continue }
            var text = withoutMarkers(lines[index])
            while let last = text.last, last.isWhitespace { text.removeLast() }
            if let rule = repeatText(in: lines[index]) { text += " 🔁 " + rule }
            if let due { text += marker("📅", due, calendar: calendar) }
            if let done { text += marker("✅", done, calendar: calendar) }
            lines[index] = text
        }
        return lines.joined(separator: "\n")
    }

    /// Ticks or unticks a repeating to-do, or nil when line `lineIndex` is not one (the caller then flips the
    /// box as for any line).
    ///
    /// Ticking a day writes a ticked copy of the line under it: `- [x] log food 🔁 every day 📅 <that day> ✅ <today>`.
    /// That is the shape the Obsidian Tasks plugin writes. When the day is the oldest one still open, the
    /// first day on the open line moves to the next day, as that plugin does. `occurrence` is the day to tick;
    /// without it, today is ticked, or else the oldest open day. Unticking a ticked copy removes the copy, so the
    /// day is open again.
    static func togglingRepeating(
        _ lineIndex: Int, in content: String, occurrence: Date?, now: Date, calendar: Calendar
    ) -> String? {
        var lines = content.components(separatedBy: .newlines)
        guard lines.indices.contains(lineIndex) else { return nil }
        let line = lines[lineIndex]
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if checklistState(of: trimmed) == true {
            guard repeatText(in: trimmed) != nil else { return nil }
            lines.remove(at: lineIndex)
            return lines.joined(separator: "\n")
        }
        guard let rule = seriesRule(of: trimmed) else { return nil }

        let today = calendar.startOfDay(for: now)
        let key = displayText(for: trimmed)
        let start = markers(in: trimmed, calendar: calendar).due ?? rule.firstDay(onOrAfter: today, calendar: calendar)
        let done = tickedDays(in: lines, calendar: calendar)[key] ?? []
        let monthDay = rule.monthDay(start: start, ticked: done, calendar: calendar)
        let open = rule.days(from: start, through: today, calendar: calendar, monthDay: monthDay).filter { !done.contains($0) }
        let day: Date
        if let occurrence { day = calendar.startOfDay(for: occurrence) }
        else if open.contains(today) { day = today }
        else if let oldest = open.first { day = oldest }
        else { return content }
        guard !done.contains(day) else { return content }

        let indent = String(line.prefix { $0 == " " || $0 == "\t" })
        let record = indent + "- [x] " + key + " 🔁 " + rule.text + marker("📅", day, calendar: calendar) + marker("✅", today, calendar: calendar)
        let newStart = (open.first == day || (open.isEmpty && day == start)) ? (rule.next(after: day, from: start, calendar: calendar, monthDay: monthDay ?? rule.monthDay(start: start, ticked: done.union([day]), calendar: calendar)) ?? start) : start
        var series = withoutMarkers(line)
        while let last = series.last, last.isWhitespace { series.removeLast() }
        lines[lineIndex] = series + " 🔁 " + rule.text + marker("📅", newStart, calendar: calendar)
        lines.insert(record, at: lineIndex + 1)
        return lines.joined(separator: "\n")
    }

    /// The lines of a fenced code block, with its fences: from a line that starts with three or more
    /// backticks or tildes to the next line of only such marks, or to the end when none follows.
    /// Code is not something to do: `- [ ] item` in an example stays an example, and no day is written into it.
    static func codeLines(in lines: [String]) -> Set<Int> {
        var result: Set<Int> = []
        var fence: (mark: Character, count: Int)?
        for (index, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let mark = line.first
            let count = mark == "`" || mark == "~" ? line.prefix { $0 == mark }.count : 0
            if let open = fence {
                result.insert(index)
                if mark == open.mark, count >= open.count, line.count == count { fence = nil }
            } else if count >= 3, let mark {
                result.insert(index)
                fence = (mark, count)
            }
        }
        return result
    }

    /// Whether a line, without the spaces before it, is a Markdown heading: one to six `#` and then a
    /// space, or nothing more. `#home fix the chair` starts with a tag and is a line like any other.
    static func isHeading(_ line: String) -> Bool {
        let marks = line.prefix { $0 == "#" }
        guard (1...6).contains(marks.count) else { return false }
        let rest = line.dropFirst(marks.count)
        return rest.isEmpty || rest.first == " " || rest.first == "\t"
    }

    /// nil when the line is not a checklist item, otherwise whether it is checked.
    static func checklistState(of line: String) -> Bool? {
        for prefix in ["- [ ]", "* [ ]"] where line.hasPrefix(prefix) { return false }
        for prefix in ["- [x]", "- [X]", "* [x]", "* [X]"] where line.hasPrefix(prefix) { return true }
        return nil
    }

    /// Verbs that start a line written as an instruction to oneself, e.g. "fix the login bug"
    private static let actionVerbs = [
        "add", "ask", "book", "build", "buy", "call", "cancel", "check", "clean", "confirm", "contact",
        "create", "debug", "delete", "deploy", "draft", "email", "figure", "finish", "fix", "follow",
        "get", "install", "investigate", "look", "make", "move", "pay", "pick", "ping", "prepare",
        "print", "publish", "read", "refactor", "remind", "renew", "reply", "research", "review",
        "schedule", "send", "share", "ship", "sign", "study", "submit", "try", "update", "upload", "visit", "write",
        "find", "learn", "practice"
    ]
    private static let plannedActionRegex = try! NSRegularExpression(
        pattern: "^(?:to-?\\s?do\\b"
            + "|(?:(?:i|we)\\s+(?:am\\s+|are\\s+)?|(?:i|we)['’](?:m|re)\\s+)?"
            + "(?:needs?\\s+to|ha(?:ve|s)\\s+to|must|should|remember\\s+to|don['’]?t\\s+forget"
            + "|plan(?:ning)?\\s+to|going\\s+to|gonna|want\\s+to)\\s"
            + "|(?:i|we)(?:\\s+will|['’]ll)\\s"
            + "|(?:" + actionVerbs.joined(separator: "|") + ")\\s)",
        options: .caseInsensitive)

    /// Whether a plain line reads like something the writer plans to do, so it counts as a to-do without
    /// checklist syntax: it starts with an action verb ("fix the login bug"), an intent ("need to renew
    /// passport", "I'll call Sam") or "todo". Questions and lines ending in ":" are left out.
    static func isPlannedAction(_ text: String) -> Bool {
        guard !text.hasSuffix("?"), !text.hasSuffix(":") else { return false }
        return plannedActionRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static let isoDateTokenRegex = try! NSRegularExpression(pattern: "\\s*@?\\b\\d{4}-\\d{2}-\\d{2}\\b")

    static func displayText(for line: String) -> String {
        var text = withoutMarkers(line)
        for prefix in ["- [ ]", "* [ ]", "- [x]", "- [X]", "* [x]", "* [X]", "- ", "* ", "+ "] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
            break
        }
        // An explicit @2026-10-28 marker is metadata; the dashboard shows the date separately
        guard text.contains("@") else { return text.trimmingCharacters(in: .whitespaces) }
        let range = NSRange(text.startIndex..., in: text)
        if let match = isoDateTokenRegex.firstMatch(in: text, range: range),
           let swiftRange = Range(match.range, in: text),
           text[swiftRange].contains("@") {
            text.removeSubrange(swiftRange)
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Date Parsing
    private static let months = [
        "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"
    ]
    private static let monthPattern =
        "(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)"
    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    /// A year written after a day and month: "oct 28 2027", "28 October, 2027"
    private static let yearPattern = "(?:,?\\s+((?:19|20)\\d{2})\\b)?"
    /// Web addresses and file names. A day in one of them ("report-2026-10-28.pdf", ".../friday-notes")
    /// names the address or the file, not a plan.
    private static let addressRegex = try! NSRegularExpression(
        pattern: "\\b(?:https?://|www\\.)\\S+|\\b[\\w-]+(?:\\.[\\w-]+)*\\.(?:md|txt|pdf|docx?|xlsx?|pptx?|csv|json|png|jpe?g|gif|heic|zip|html?)\\b",
        options: .caseInsensitive)
    private static let isoRegex = try! NSRegularExpression(pattern: "(?<![\\w/.-])(\\d{4})-(\\d{2})-(\\d{2})(?![\\w/-]|\\.\\w)")
    private static let monthDayRegex = try! NSRegularExpression(
        pattern: "\\b" + monthPattern + "\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?\\b" + yearPattern, options: .caseInsensitive)
    private static let dayMonthRegex = try! NSRegularExpression(
        pattern: "\\b(\\d{1,2})(?:st|nd|rd|th)?\\s+(?:of\\s+)?" + monthPattern + "\\b" + yearPattern, options: .caseInsensitive)
    private static let relativeRegex = try! NSRegularExpression(
        pattern: "\\b(today|tonight|tomorrow)\\b", options: .caseInsensitive)
    private static let weekdayRegex = try! NSRegularExpression(
        pattern: "(?<!\\blast\\s)(?<!\\bpast\\s)(?<!\\bprevious\\s)\\b(next\\s+)?(sunday|monday|tuesday|wednesday|thursday|friday|saturday)\\b",
        options: .caseInsensitive)

    private static let dayOfMonthRegex = try! NSRegularExpression(
        pattern: "\\b(\\d{1,2})(?:st|nd|rd|th)?\\s+of\\s+(?:the\\s+)?(next|this)\\s+month\\b", options: .caseInsensitive)
    private static let endOfMonthRegex = try! NSRegularExpression(
        pattern: "\\bend\\s+of\\s+(?:the\\s+)?(next\\s+|this\\s+)?month\\b", options: .caseInsensitive)
    private static let theOrdinalRegex = try! NSRegularExpression(
        pattern: "\\bthe\\s+(\\d{1,2})(?:st|nd|rd|th)\\b(?!\\s+(?!(?:at|in|by|for|with|to|and|or|before|after|morning|afternoon|evening|night|if|when|so|but)\\b)[a-z])",
        options: .caseInsensitive)
    private static let dayAfterTomorrowRegex = try! NSRegularExpression(
        pattern: "\\bday\\s+after\\s+tomorrow\\b", options: .caseInsensitive)
    private static let dayAfterRegex = try! NSRegularExpression(
        pattern: "\\bday\\s+after\\b", options: .caseInsensitive)
    private static let inIntervalRegex = try! NSRegularExpression(
        pattern: "\\bin\\s+(\\d{1,3})\\s+(day|week)s?\\b", options: .caseInsensitive)
    private static let nextWeekRegex = try! NSRegularExpression(
        pattern: "\\bnext\\s+week\\b", options: .caseInsensitive)

    static func parseDate(in line: String, reference: Date, previous: Date? = nil, calendar: Calendar) -> Date? {
        parseDay(in: line, reference: reference, previous: previous, calendar: calendar)?.date
    }

    /// The day a line refers to, and whether it is relative to when the line was written ("tomorrow",
    /// "friday") rather than a fixed date ("2026-10-28", "oct 28").
    static func parseDay(in line: String, reference: Date, previous: Date? = nil, calendar: Calendar) -> (date: Date, isRelative: Bool)? {
        guard mayMentionADay(line) else { return nil }
        var line = line
        if line.contains(".") {
            line = addressRegex.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: " ")
        }
        let ns = line as NSString
        let range = NSRange(location: 0, length: ns.length)
        func group(_ match: NSTextCheckingResult, _ index: Int) -> String {
            ns.substring(with: match.range(at: index)).lowercased()
        }

        func year(_ match: NSTextCheckingResult, _ index: Int) -> Int? {
            match.range(at: index).location == NSNotFound ? nil : Int(group(match, index))
        }

        if let m = isoRegex.firstMatch(in: line, range: range) {
            let comps = DateComponents(year: Int(group(m, 1)), month: Int(group(m, 2)), day: Int(group(m, 3)))
            if let date = calendar.date(from: comps) { return (date, false) }
        }

        if let m = monthDayRegex.firstMatch(in: line, range: range) {
            if let date = resolveMonthDay(month: group(m, 1), day: Int(group(m, 2)), year: year(m, 3), reference: reference, calendar: calendar) {
                return (date, false)
            }
        }

        if let m = dayMonthRegex.firstMatch(in: line, range: range) {
            if let date = resolveMonthDay(month: group(m, 2), day: Int(group(m, 1)), year: year(m, 3), reference: reference, calendar: calendar) {
                return (date, false)
            }
        }

        // "22nd of the next month", "22 of this month"
        if let m = dayOfMonthRegex.firstMatch(in: line, range: range), let day = Int(group(m, 1)),
           let date = dayOfMonth(day, monthsAhead: group(m, 2) == "next" ? 1 : 0, of: reference, calendar: calendar) {
            return relative(date)
        }

        // "end of the month", "end of next month"
        if let m = endOfMonthRegex.firstMatch(in: line, range: range) {
            let ahead = m.range(at: 1).location != NSNotFound && group(m, 1).hasPrefix("next") ? 1 : 0
            if let first = dayOfMonth(1, monthsAhead: ahead, of: reference, calendar: calendar),
               let days = calendar.range(of: .day, in: .month, for: first),
               let date = dayOfMonth(days.count, monthsAhead: ahead, of: reference, calendar: calendar) {
                return relative(date)
            }
        }

        // "on the 22nd": the next such day of a month, today included
        if let m = theOrdinalRegex.firstMatch(in: line, range: range), let day = Int(group(m, 1)) {
            for ahead in 0...2 {
                if let date = dayOfMonth(day, monthsAhead: ahead, of: reference, calendar: calendar), date >= reference {
                    return relative(date)
                }
            }
        }

        if dayAfterTomorrowRegex.firstMatch(in: line, range: range) != nil {
            return relative(calendar.date(byAdding: .day, value: 2, to: reference))
        }

        // "the day after" continues from the dated line above, e.g. "buy milk today" then "bake the day after"
        if dayAfterRegex.firstMatch(in: line, range: range) != nil {
            return relative(calendar.date(byAdding: .day, value: 1, to: previous ?? reference))
        }

        if let m = inIntervalRegex.firstMatch(in: line, range: range), let count = Int(group(m, 1)) {
            return relative(calendar.date(byAdding: .day, value: group(m, 2) == "week" ? count * 7 : count, to: reference))
        }

        if let m = relativeRegex.firstMatch(in: line, range: range) {
            let offset = group(m, 1) == "tomorrow" ? 1 : 0
            return relative(calendar.date(byAdding: .day, value: offset, to: reference))
        }

        if let m = weekdayRegex.firstMatch(in: line, range: range),
           let target = weekdays.firstIndex(of: group(m, 2)) {
            let current = calendar.component(.weekday, from: reference) - 1
            var offset = (target - current + 7) % 7
            if m.range(at: 1).location != NSNotFound {
                offset += 7
            }
            return relative(calendar.date(byAdding: .day, value: offset, to: reference))
        }

        if nextWeekRegex.firstMatch(in: line, range: range) != nil {
            return relative(calendar.date(byAdding: .day, value: 7, to: reference))
        }

        return nil
    }

    /// The `day` of the month `monthsAhead` months after the one `reference` is in; nil when the month has no such day.
    private static func dayOfMonth(_ day: Int, monthsAhead: Int, of reference: Date, calendar: Calendar) -> Date? {
        guard (1...31).contains(day),
              let thisMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: reference)),
              let month = calendar.date(byAdding: .month, value: monthsAhead, to: thisMonth) else { return nil }
        var parts = calendar.dateComponents([.year, .month], from: month)
        parts.day = day
        guard let date = calendar.date(from: parts),
              calendar.component(.month, from: date) == calendar.component(.month, from: month) else { return nil }
        return date
    }

    /// Words a day can hang on besides digits: weekdays and "today" hold "day", then "tomorrow",
    /// "tonight", "week" and "month", and month names, which are told apart by their first three letters.
    private static let dayHints: [[UInt8]] = [
        "day", "tomorrow", "tonight", "week", "month",
        "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec",
    ].map { Array($0.utf8) }

    /// A cheap test that skips the date patterns on lines that cannot hold a day: one pass over the
    /// bytes looking for a digit, a non-ASCII character or the start of a hint. It may say yes to a
    /// line with none ("market"); it never says no to one that has one.
    private static func mayMentionADay(_ line: String) -> Bool {
        var text = Array(line.utf8)
        for index in text.indices {
            let byte = text[index]
            if byte >= 0x80 || (0x30...0x39).contains(byte) { return true }
            if (0x41...0x5A).contains(byte) { text[index] = byte + 0x20 }
        }
        let count = text.count
        for start in 0..<count {
            let first = text[start]
            for hint in dayHints where hint[0] == first && start + hint.count <= count {
                var matches = true
                for offset in 1..<hint.count where text[start + offset] != hint[offset] {
                    matches = false
                    break
                }
                if matches { return true }
            }
        }
        return false
    }

    private static func relative(_ date: Date?) -> (date: Date, isRelative: Bool)? {
        date.map { ($0, true) }
    }

    private static func resolveMonthDay(month: String, day: Int?, year written: Int? = nil, reference: Date, calendar: Calendar) -> Date? {
        guard let day, (1...31).contains(day),
              let monthIndex = months.firstIndex(of: String(month.prefix(3))) else { return nil }
        let year = written ?? calendar.component(.year, from: reference)
        guard let date = calendar.date(from: DateComponents(year: year, month: monthIndex + 1, day: day)),
              calendar.component(.day, from: date) == day else { return nil }
        // A year that is written is the year
        if written != nil { return date }
        // A date more than six months before the note was written most likely means next year
        if let cutoff = calendar.date(byAdding: .month, value: -6, to: reference), date < cutoff {
            return calendar.date(byAdding: .year, value: 1, to: date)
        }
        return date
    }
}

extension AgendaItem {
    /// The items with the ones still to do first and the done ones after them, each group in the order of the note
    public static func pendingFirst(_ items: [AgendaItem]) -> [AgendaItem] {
        items.filter { !$0.isDone } + items.filter { $0.isDone }
    }
}
