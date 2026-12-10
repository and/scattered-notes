import Foundation

public struct SearchResult: Identifiable, Sendable {
    public var id: UUID { note.id }
    public let note: Note
    public let score: Int
    /// A short stretch of the body around the first match; nil when only the title or tags matched
    public let snippet: String?
}

/// Global note search. Every whitespace separated term must match somewhere in the note
/// (title, body, tags or destination), ignoring case and accents. A term starting with `#`
/// matches tags only.
public enum NoteSearch {
    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    public static func terms(in query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0 != "#" }
    }

    public static func search(_ query: String, in notes: [Note], limit: Int = 50) -> [SearchResult] {
        let terms = terms(in: query)
        guard !terms.isEmpty else { return [] }
        let needles = terms.map { term -> (tagOnly: Bool, bytes: [UInt8]) in
            term.hasPrefix("#") ? (true, folded(String(term.dropFirst()))) : (false, folded(term))
        }

        var scored: [(note: Note, score: Int, inBody: String?)] = []
        lock.lock()
        if texts.count > notes.count * 2 + 100 {
            // Notes that are gone must not stay in memory
            let live = Set(notes.map(\.id))
            texts = texts.filter { live.contains($0.key) }
        }
        for note in notes {
            if let hit = match(note, text: text(of: note), terms: terms, needles: needles) {
                scored.append((note, hit.score, hit.inBody))
            }
        }
        lock.unlock()
        scored.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.note.updatedAt > $1.note.updatedAt
        }
        // Only the notes that are shown get a snippet: finding the place in the text as written is the slow part
        return scored.prefix(limit).map { hit in
            let snippet = hit.inBody.flatMap { term in
                hit.note.content.range(of: term, options: options).map { makeSnippet(in: hit.note.content, around: $0) }
            }
            return SearchResult(note: hit.note, score: hit.score, snippet: snippet)
        }
    }

    // MARK: - Folded text

    /// A note's words without case and accents, as bytes, so a search is a plain byte search. Comparing
    /// without case and accents on the text as written took about a second per keystroke at 5,000 notes.
    private struct FoldedText {
        /// What the bytes were made from; a note that changed is folded again
        let title: String
        let content: String
        let tags: [String]
        let target: String?

        let foldedTitle: [UInt8]
        let foldedTags: [[UInt8]]
        let foldedDestination: [UInt8]
        let foldedContent: [UInt8]
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var texts: [UUID: FoldedText] = [:]

    private static func folded(_ text: String) -> [UInt8] {
        Array(text.folding(options: options, locale: nil).utf8)
    }

    /// Call with `lock` held
    private static func text(of note: Note) -> FoldedText {
        if let known = texts[note.id], known.content == note.content, known.title == note.title,
           known.tags == note.tags, known.target == note.targetName {
            return known
        }
        let made = FoldedText(
            title: note.title, content: note.content, tags: note.tags, target: note.targetName,
            foldedTitle: folded(note.displayTitle), foldedTags: note.tags.map(folded),
            foldedDestination: folded(note.destinationDisplay), foldedContent: folded(note.content))
        texts[note.id] = made
        return made
    }

    /// Where `needle` first is in `text` at or after `start`
    private static func find(_ needle: [UInt8], in text: [UInt8], from start: Int = 0) -> Int? {
        guard !needle.isEmpty, text.count - start >= needle.count else { return nil }
        return text.withUnsafeBytes { hay in
            needle.withUnsafeBytes { pin in
                guard let found = memmem(hay.baseAddress! + start, hay.count - start, pin.baseAddress!, pin.count) else { return nil }
                return hay.baseAddress!.distance(to: UnsafeRawPointer(found))
            }
        }
    }

    /// The score of a note that matches every term, and the first term found in its body, for the snippet
    private static func match(_ note: Note, text: FoldedText, terms: [String], needles: [(tagOnly: Bool, bytes: [UInt8])]) -> (score: Int, inBody: String?)? {
        var score = 0
        var inBody: String?

        for (index, needle) in needles.enumerated() {
            let term = needle.bytes
            if needle.tagOnly {
                guard let hit = text.foldedTags.first(where: { find(term, in: $0) != nil }) else { return nil }
                score += hit == term ? 12 : 8
                continue
            }

            var matched = false
            if let at = find(term, in: text.foldedTitle) {
                matched = true
                score += at == 0 ? 14 : 10
            }
            if text.foldedTags.contains(where: { find(term, in: $0) != nil }) {
                matched = true
                score += 6
            }
            if find(term, in: text.foldedDestination) != nil {
                matched = true
                score += 3
            }
            var count = 0
            var from = 0
            while count < 6, let at = find(term, in: text.foldedContent, from: from) {
                count += 1
                from = at + term.count
            }
            if count > 0 {
                matched = true
                score += 1 + min(count, 5)
                if inBody == nil { inBody = terms[index] }
            }
            if !matched { return nil }
        }
        if note.isPinned { score += 1 }
        return (score, inBody)
    }

    /// About 90 characters of one line around the match, with ellipses where it was cut.
    static func makeSnippet(in text: String, around range: Range<String.Index>) -> String {
        let lineStart = text[..<range.lowerBound].lastIndex(where: \.isNewline).map { text.index(after: $0) } ?? text.startIndex
        let lineEnd = text[range.upperBound...].firstIndex(where: \.isNewline) ?? text.endIndex

        let start = text.index(range.lowerBound, offsetBy: -30, limitedBy: lineStart) ?? lineStart
        let end = text.index(range.upperBound, offsetBy: 60, limitedBy: lineEnd) ?? lineEnd

        var snippet = text[start..<end].trimmingCharacters(in: .whitespaces)
        if start > lineStart { snippet = "…" + snippet }
        if end < lineEnd { snippet += "…" }
        return snippet
    }
}
