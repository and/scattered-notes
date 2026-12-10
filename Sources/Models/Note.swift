import Foundation

public struct Note: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var content: String
    public var categoryType: CategoryType
    public var targetName: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var tags: [String]
    public var filePath: URL?
    public var isPinned: Bool
    /// Frontmatter lines the app does not use, e.g. Obsidian properties, kept as written and saved back unchanged
    public var extraFrontmatter: String
    /// How the note's file is written, which is not part of what the note says; see `FileForm`
    public var fileForm: FileForm

    /// What an editor on Windows gives a text file: line breaks of two characters (CR LF) and sometimes a
    /// byte-order mark at the start. In memory a note's text always has plain line breaks and no mark, so
    /// every line is found the same way; the file is written back in the form it was read in, so a note
    /// shared with a Windows app is not rewritten from end to end.
    public struct FileForm: Hashable, Sendable {
        public var crlf = false
        public var byteOrderMark = false
        public init(crlf: Bool = false, byteOrderMark: Bool = false) {
            self.crlf = crlf
            self.byteOrderMark = byteOrderMark
        }
    }
    
    public init(
        id: UUID = UUID(),
        title: String = "",
        content: String = "",
        categoryType: CategoryType = .inbox,
        targetName: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        tags: [String] = [],
        filePath: URL? = nil,
        isPinned: Bool = false,
        extraFrontmatter: String = "",
        fileForm: FileForm = FileForm()
    ) {
        self.id = id
        self.title = title
        self.content = content
        self.categoryType = categoryType
        self.targetName = targetName
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.tags = tags
        self.filePath = filePath
        self.isPinned = isPinned
        self.extraFrontmatter = extraFrontmatter
        self.fileForm = fileForm
    }
    
    public var displayTitle: String {
        if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Fallback to first line of content
        let lines = content.components(separatedBy: .newlines)
        for line in lines {
            // The dates the app writes into lines are for the dashboard, not for a title
            var trimmed = Self.withoutProjectMarks(AgendaExtractor.withoutMarkers(line)).trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                trimmed = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "# " ))
            }
            if !trimmed.isEmpty {
                return Self.concise(trimmed)
            }
        }
        return "Untitled Note"
    }

    /// `text` without its `+project` marks: the project is shown on its own, so it is not part of a title
    static func withoutProjectMarks(_ text: String) -> String {
        var result = text
        for mark in Mentions.marks(in: text).reversed() where mark.kind == .project {
            result.removeSubrange(mark.range)
        }
        return result.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    /// A title taken from a line of text stops at the last whole word within `maxTitleLength` characters
    static let maxTitleLength = 60

    static func concise(_ line: String) -> String {
        guard line.count > maxTitleLength else { return line }
        let cut = line.prefix(maxTitleLength)
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > maxTitleLength / 2 {
            return String(cut[..<space])
        }
        return String(cut)
    }
    
    public var previewExcerpt: String {
        let lines = content.components(separatedBy: .newlines)
        var previewLines: [String] = []
        for line in lines {
            var trimmed = AgendaExtractor.withoutMarkers(line).trimmingCharacters(in: .whitespaces)
            // A picture shows as a picture sign rather than its link
            if trimmed.contains("![") {
                trimmed = Attachments.links(in: trimmed).reversed().reduce(trimmed) { text, link in
                    (text as NSString).replacingCharacters(in: link.range, with: "🖼")
                }
            }
            // Skip heading if it matches the title
            if trimmed.hasPrefix("#") && trimmed.contains(displayTitle) {
                continue
            }
            if !trimmed.isEmpty {
                previewLines.append(trimmed)
                if previewLines.count >= 2 { break }
            }
        }
        return previewLines.joined(separator: " ")
    }
    
    /// People mentioned in the note as `@name`, in the order they first appear
    public var people: [String] { Mentions.names(.person, in: content) }

    /// The tags written in `content` as `#name`, in the order they first appear
    public static func tags(in content: String) -> [String] {
        Mentions.names(.tag, in: content)
    }

    /// The note's tags once its text is `newContent`: the `#tags` written in that text, and before them
    /// the tags the note has only in its frontmatter, as Obsidian writes them. Those are not in the text,
    /// so an edit of the text must not remove them.
    public func tags(afterEditingTo newContent: String) -> [String] {
        let inText = Set(Note.tags(in: content).map { $0.lowercased() })
        var result = tags.filter { !inText.contains($0.lowercased()) }
        var seen = Set(result.map { $0.lowercased() })
        for tag in Note.tags(in: newContent) where seen.insert(tag.lowercased()).inserted {
            result.append(tag)
        }
        return result
    }

    public var destinationDisplay: String {
        switch categoryType {
        case .inbox:
            return "Inbox"
        case .project:
            return targetName ?? "Project"
        case .area:
            return targetName ?? "Area"
        }
    }
    
    // Checklists progress helper
    public var checklistStats: (completed: Int, total: Int)? {
        let lines = content.components(separatedBy: .newlines)
        var total = 0
        var completed = 0
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("- [ ]") || trimmed.hasPrefix("* [ ]") {
                total += 1
            } else if trimmed.hasPrefix("- [x]") || trimmed.hasPrefix("- [X]") ||
                      trimmed.hasPrefix("* [x]") || trimmed.hasPrefix("* [X]") {
                total += 1
                completed += 1
            }
        }
        return total > 0 ? (completed, total) : nil
    }
}

// MARK: - Checklist Toggling
extension Note {
    /// Flips the checklist box on `lineIndex` of `content`; other lines are left untouched.
    ///
    /// A repeating to-do (see `Recurrence`) is ticked one day at a time: `occurrence` is the day, or nil for today
    /// (or else the oldest open day).
    public static func togglingChecklistLine(
        _ lineIndex: Int, in content: String, occurrence: Date? = nil, now: Date = Date(), calendar: Calendar = .current
    ) -> String {
        // A log note's times are not part of what a line says: "- [x]" goes before the words, after the time
        if LogLines.hasStamps(content) {
            return LogLines.changing(content, around: lineIndex, now: now, calendar: calendar) {
                togglingPlainChecklistLine(lineIndex, in: $0, occurrence: occurrence, now: now, calendar: calendar)
            }
        }
        return togglingPlainChecklistLine(lineIndex, in: content, occurrence: occurrence, now: now, calendar: calendar)
    }

    private static func togglingPlainChecklistLine(
        _ lineIndex: Int, in content: String, occurrence: Date?, now: Date, calendar: Calendar
    ) -> String {
        if let repeating = AgendaExtractor.togglingRepeating(lineIndex, in: content, occurrence: occurrence, now: now, calendar: calendar) {
            return repeating
        }
        var lines = content.components(separatedBy: .newlines)
        guard lineIndex < lines.count else { return content }
        let line = lines[lineIndex]
        
        if line.contains("- [ ]") {
            lines[lineIndex] = line.replacingOccurrences(of: "- [ ]", with: "- [x]")
        } else if line.contains("- [x]") {
            lines[lineIndex] = line.replacingOccurrences(of: "- [x]", with: "- [ ]")
        } else if line.contains("- [X]") {
            lines[lineIndex] = line.replacingOccurrences(of: "- [X]", with: "- [ ]")
        } else if line.contains("* [ ]") {
            lines[lineIndex] = line.replacingOccurrences(of: "* [ ]", with: "* [x]")
        } else if line.contains("* [x]") {
            lines[lineIndex] = line.replacingOccurrences(of: "* [x]", with: "* [ ]")
        } else if line.contains("* [X]") {
            lines[lineIndex] = line.replacingOccurrences(of: "* [X]", with: "* [ ]")
        } else if let done = completingPlainLine(line) {
            lines[lineIndex] = done
        }
        return lines.joined(separator: "\n")
    }
}

extension Note {
    /// Turns a plain line such as "call the bank tomorrow" into the checked item "- [x] call the bank tomorrow",
    /// keeping its indentation and replacing an existing bullet. Returns nil for blank lines and headings.
    private static func completingPlainLine(_ line: String) -> String? {
        let indent = String(line.prefix { $0 == " " || $0 == "\t" })
        var body = String(line.dropFirst(indent.count))
        guard !body.trimmingCharacters(in: .whitespaces).isEmpty, !AgendaExtractor.isHeading(body) else { return nil }
        for bullet in ["- ", "* ", "+ "] where body.hasPrefix(bullet) {
            body = String(body.dropFirst(bullet.count))
            break
        }
        return "\(indent)- [x] \(body)"
    }
}

// MARK: - Markdown & YAML Serialization
extension Note {
    private nonisolated(unsafe) static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    
    private nonisolated(unsafe) static let fallbackIsoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
    
    public func serializeToMarkdown() -> String {
        var fm = "---\n"
        fm += "id: \(id.uuidString)\n"
        fm += "title: \"\(Self.escapeYAML(title))\"\n"
        fm += "type: \(categoryType.rawValue)\n"
        if let target = targetName, !target.isEmpty {
            fm += "target: \"\(Self.escapeYAML(target))\"\n"
        }
        fm += "created_at: \(Self.isoFormatter.string(from: createdAt))\n"
        fm += "updated_at: \(Self.isoFormatter.string(from: updatedAt))\n"
        if isPinned {
            fm += "pinned: true\n"
        }
        if !tags.isEmpty {
            let tagsJoined = tags.map { "\"\($0)\"" }.joined(separator: ", ")
            fm += "tags: [\(tagsJoined)]\n"
        }
        if !extraFrontmatter.isEmpty {
            fm += extraFrontmatter + "\n"
        }
        fm += "---\n\n"
        var text = fm + content
        if fileForm.crlf {
            // Through plain breaks first, so a CR LF typed or pasted into the text is not doubled
            text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
        }
        return fileForm.byteOrderMark ? "\u{FEFF}" + text : text
    }
    
    /// Splits `---` delimited frontmatter from the body without altering the body. The closing
    /// delimiter must be a line of its own, so "---" inside a title or the body is never mistaken for it.
    /// Returns nil when the text has no complete frontmatter block.
    static func splitFrontmatter(_ raw: String) -> (yaml: String, body: String)? {
        guard raw.hasPrefix("---") else { return nil }
        var cursor = raw.startIndex
        func nextLine() -> (text: Substring, next: String.Index)? {
            guard cursor < raw.endIndex else { return nil }
            if let newline = raw[cursor...].firstIndex(of: "\n") {
                return (raw[cursor..<newline], raw.index(after: newline))
            }
            return (raw[cursor...], raw.endIndex)
        }
        func isDelimiter(_ line: Substring) -> Bool {
            line.trimmingCharacters(in: .whitespaces) == "---"
        }
        
        guard let opening = nextLine(), isDelimiter(opening.text) else { return nil }
        cursor = opening.next
        let yamlStart = cursor
        while let line = nextLine() {
            if isDelimiter(line.text) {
                let yaml = String(raw[yamlStart..<cursor])
                var body = raw[line.next...]
                // serializeToMarkdown writes one blank line between the frontmatter and the body
                if body.hasPrefix("\r\n") { body = body.dropFirst(2) }
                else if body.hasPrefix("\n") { body = body.dropFirst() }
                return (yaml, String(body))
            }
            cursor = line.next
        }
        return nil
    }
    
    private static let appKeys: Set<String> = ["id", "title", "type", "target", "created_at", "updated_at", "pinned", "tags"]

    /// Whether a frontmatter line begins a property: a key at the start of the line followed by ":".
    private static func startsProperty(_ line: String) -> Bool {
        guard let first = line.first, first.isLetter || first == "_", let colon = line.firstIndex(of: ":") else { return false }
        return line[..<colon].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == " " }
    }

    static func escapeYAML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }
    
    static func unescapeYAML(_ value: String) -> String {
        var result = ""
        var iterator = value.makeIterator()
        while let ch = iterator.next() {
            guard ch == "\\", let escaped = iterator.next() else {
                result.append(ch)
                continue
            }
            switch escaped {
            case "n": result.append("\n")
            case "r": result.append("\r")
            case "\"", "\\": result.append(escaped)
            default:
                // Not an escape we wrote: keep as is, e.g. files edited by hand
                result.append(ch)
                result.append(escaped)
            }
        }
        return result
    }
    
    /// `idWhenMissing` is the id of a note whose file has no `id:` line, as a file made in another app.
    /// Given the same one for the same file each time, the note stays the same note between reads.
    public static func parse(from fileText: String, fileURL: URL? = nil, idWhenMissing: UUID? = nil) -> Note {
        // See `FileForm`: the mark and the two-character line breaks are taken off here and put back on saving
        var rawContent = fileText
        var fileForm = FileForm()
        if rawContent.unicodeScalars.first == "\u{FEFF}" {
            fileForm.byteOrderMark = true
            rawContent.unicodeScalars.removeFirst()
        }
        if rawContent.contains("\r\n") {
            // The file's own form is that of its first line break; a few CR LF pasted into a plain file stay plain
            if let first = rawContent.unicodeScalars.firstIndex(of: "\n"), first > rawContent.unicodeScalars.startIndex {
                fileForm.crlf = rawContent.unicodeScalars[rawContent.unicodeScalars.index(before: first)] == "\r"
            }
            rawContent = rawContent.replacingOccurrences(of: "\r\n", with: "\n")
        }
        var id = idWhenMissing ?? UUID()
        var title = ""
        var hasTitle = false
        var categoryType = CategoryType.inbox
        var targetName: String? = nil
        var writtenCreatedAt: Date?
        var writtenUpdatedAt: Date?
        var tags: [String] = []
        var isPinned = false
        var extraFrontmatter = ""
        var markdownBody = rawContent
        
        if let (yaml, body) = Self.splitFrontmatter(rawContent) {
            markdownBody = body
            
            // Split on "\n" only: titles may hold other Unicode line separators that `.newlines` would cut at
            var lines = yaml.components(separatedBy: "\n")
            if lines.last == "" { lines.removeLast() }
            var extra: [String] = []
            var index = 0
            while index < lines.count {
                let line = lines[index]
                index += 1
                // A property is its "key:" line plus the indented or "- item" lines under it
                var block: [String] = []
                while index < lines.count, !Self.startsProperty(lines[index]) {
                    block.append(lines[index])
                    index += 1
                }
                let parts = line.split(separator: ":", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                guard Self.startsProperty(line), parts.count >= 1, Self.appKeys.contains(parts[0]) else {
                    extra.append(line)
                    extra.append(contentsOf: block)
                    continue
                }
                let key = parts[0]
                var val = parts.count == 2 ? parts[1] : ""
                if key == "tags", val.isEmpty {
                    // Obsidian writes tags as a block list
                    tags = block.compactMap { item -> String? in
                        let trimmed = item.trimmingCharacters(in: .whitespaces)
                        guard trimmed.hasPrefix("-") else { return nil }
                        let tag = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'#"))
                        return tag.isEmpty ? nil : tag
                    }
                    continue
                }
                guard parts.count == 2 else { continue }
                if val.hasPrefix("\"") && val.hasSuffix("\"") && val.count >= 2 {
                    val = Self.unescapeYAML(String(val.dropFirst().dropLast()))
                }
                
                switch key {
                case "id":
                    if let parsedUUID = UUID(uuidString: val) { id = parsedUUID }
                case "title":
                    title = val
                    hasTitle = true
                case "type":
                    if let type = CategoryType(rawValue: val) { categoryType = type }
                case "target":
                    targetName = val
                case "pinned":
                    isPinned = (val.lowercased() == "true")
                case "created_at":
                    if let date = isoFormatter.date(from: val) ?? fallbackIsoFormatter.date(from: val) {
                        writtenCreatedAt = date
                    }
                case "updated_at":
                    if let date = isoFormatter.date(from: val) ?? fallbackIsoFormatter.date(from: val) {
                        writtenUpdatedAt = date
                    }
                case "tags":
                    let cleaned = val.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                    tags = cleaned.split(separator: ",").map {
                        $0.trimmingCharacters(in: .whitespaces)
                          .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    }.filter { !$0.isEmpty }
                default:
                    break
                }
            }
            extraFrontmatter = extra.joined(separator: "\n")
        }
        
        // A date the file does not give is the file's own: when it was last changed, when it was made.
        // (Two calls of `Date()` were compared here before to tell "not given"; they are never equal,
        // so a file without dates got the moment it was read, a new one at each launch.)
        var fileChanged: Date?
        var fileMade: Date?
        if let url = fileURL, writtenCreatedAt == nil || writtenUpdatedAt == nil,
           let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) {
            fileChanged = attrs[.modificationDate] as? Date
            fileMade = attrs[.creationDate] as? Date
        }
        let now = Date()
        let updatedAt = writtenUpdatedAt ?? fileChanged ?? writtenCreatedAt ?? now
        let createdAt = writtenCreatedAt ?? fileMade ?? updatedAt

        // Tags written in the body count even when the frontmatter is older than the body, e.g.
        // after editing the file in another app
        var seenTags = Set(tags.map { $0.lowercased() })
        for tag in Self.tags(in: markdownBody) where seenTags.insert(tag.lowercased()).inserted {
            tags.append(tag)
        }

        var note = Note(
            id: id,
            title: title,
            content: markdownBody,
            categoryType: categoryType,
            targetName: targetName,
            createdAt: createdAt,
            updatedAt: updatedAt,
            tags: tags,
            filePath: fileURL,
            isPinned: isPinned,
            extraFrontmatter: extraFrontmatter,
            fileForm: fileForm
        )
        
        // A note without a title of its own, as Obsidian writes them, is named by its file, as in Obsidian
        if !hasTitle, let stem = fileURL?.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines), !stem.isEmpty {
            note.title = stem
        }
        // Ensure note title is populated if blank
        if note.title.isEmpty {
            note.title = note.displayTitle
        }
        
        return note
    }
}

// MARK: - Inline Project Tag Cleansing
extension Note {
    /// Removes inline project marks (`+project`, `p:project`, `[[project]]`)
    /// from the note content so the body text remains clean and concise.
    public static func removeProjectTag(from text: String, targetName: String?) -> String {
        guard let target = targetName?.trimmingCharacters(in: .whitespacesAndNewlines), !target.isEmpty else {
            return text
        }
        
        let escapedRaw = NSRegularExpression.escapedPattern(for: target)
        let noSpace = target.replacingOccurrences(of: " ", with: "")
        let escapedNoSpace = NSRegularExpression.escapedPattern(for: noSpace)
        let noPunct = target
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
        let escapedNoPunct = NSRegularExpression.escapedPattern(for: noPunct)
        
        var targetPatterns = [escapedRaw, escapedNoSpace, escapedNoPunct]
        targetPatterns = Array(Set(targetPatterns))
        let targetRegexPart = targetPatterns.joined(separator: "|")
        
        var lines = text.components(separatedBy: .newlines)
        
        guard let p1 = try? NSRegularExpression(pattern: "^(?:\\+|p:)(?:" + targetRegexPart + ")(?::\\s*|\\s+)", options: .caseInsensitive),
              let p2 = try? NSRegularExpression(pattern: "\\s+(?:\\+|p:)(?:" + targetRegexPart + ")([.,;:])(?=\\s|$)", options: .caseInsensitive),
              let p3 = try? NSRegularExpression(pattern: "\\s+(?:\\+|p:)(?:" + targetRegexPart + ")(?=[.,;:]?(\\s|$))", options: .caseInsensitive),
              let p4 = try? NSRegularExpression(pattern: "^(?:\\+|p:)(?:" + targetRegexPart + ")[.,;:]?$", options: .caseInsensitive),
              let pWiki = try? NSRegularExpression(pattern: "\\[\\[(?:" + targetRegexPart + ")\\]\\]", options: .caseInsensitive) else {
            return text
        }
        
        for i in 0..<lines.count {
            var line = lines[i]
            line = pWiki.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "")
            line = p4.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "")
            line = p1.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "")
            line = p2.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "$1")
            line = p3.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "")
            line = line.replacingOccurrences(of: "  +", with: " ", options: .regularExpression)
            lines[i] = line.trimmingCharacters(in: .whitespaces)
        }
        
        while lines.first?.isEmpty == true && lines.count > 1 {
            lines.removeFirst()
        }
        while lines.last?.isEmpty == true && lines.count > 1 {
            lines.removeLast()
        }
        
        return lines.joined(separator: "\n")
    }
}
