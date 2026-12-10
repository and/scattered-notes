package com.scatterednotes.core

import java.text.Normalizer
import java.util.UUID

/** [snippet] is a short stretch of the body around the first match; null when only the title or tags matched. */
data class SearchResult(val note: Note, val score: Int, val snippet: String?)

/**
 * Global note search. Every whitespace separated term must match somewhere in the note (title, body, tags
 * or destination), ignoring case and accents. A term starting with `#` matches tags only.
 *
 * Text is "folded" for matching: lowercased, accents taken off. Folding a long note costs far more than
 * looking through it, so an [Index] keeps each note's folded text between searches and a search only folds
 * the notes that changed and the words typed.
 */
object NoteSearch {
    fun terms(query: String): List<String> = query.split(Regex("\\s+")).filter { it.isNotEmpty() && it != "#" }

    /** A search of [notes] that keeps nothing afterwards. Screens that search as the person types use an [Index]. */
    fun search(query: String, notes: List<Note>, limit: Int = 50): List<SearchResult> = Index().search(query, notes, limit)

    /** Text folded for matching, and for each folded character the index it came from in the original. */
    class Folded(text: String) {
        val chars: String
        /** null when every folded character is at the index it had in the original, as nearly always */
        private val origin: IntArray?

        init {
            val builder = StringBuilder(text.length)
            var map: ArrayList<Int>? = null
            for ((index, ch) in text.withIndex()) {
                val before = builder.length
                if (ch.code < 0x80) {
                    // Plain letters, digits and signs have no accents to take off
                    builder.append(ch.lowercaseChar())
                } else {
                    for (part in Normalizer.normalize(ch.toString(), Normalizer.Form.NFD)) {
                        if (Character.getType(part) == Character.NON_SPACING_MARK.toInt()) continue
                        builder.append(part.lowercaseChar())
                    }
                }
                val added = builder.length - before
                if (map == null && (added != 1 || before != index)) {
                    // From here on the two texts no longer line up; note where each character came from
                    map = ArrayList<Int>(text.length).also { list -> repeat(before) { list.add(it) } }
                }
                map?.let { list -> repeat(added) { list.add(index) } }
            }
            chars = builder.toString()
            origin = map?.toIntArray()
        }

        private fun originOf(folded: Int): Int = origin?.get(folded) ?: folded

        /** The first folded index that came from the original index [original] or later; -1 when there is none */
        private fun from(original: Int): Int {
            val map = origin ?: return if (original < chars.length) original else -1
            return map.indexOfFirst { it >= original }
        }

        /** Index and length in the original text of the first match of the folded [needle] at or after [startIndex] */
        fun find(needle: String, startIndex: Int = 0): Pair<Int, Int>? {
            if (needle.isEmpty()) return null
            val from = from(startIndex).takeIf { it >= 0 } ?: return null
            val at = chars.indexOf(needle, from)
            if (at < 0) return null
            val start = originOf(at)
            return start to originOf(at + needle.length - 1) + 1 - start
        }

        /** How many times the folded [needle] is in the text, counting no further than [most] */
        fun count(needle: String, most: Int): Int {
            if (needle.isEmpty()) return 0
            var count = 0
            var from = 0
            while (count < most) {
                val at = chars.indexOf(needle, from)
                if (at < 0) break
                count++
                from = at + needle.length
            }
            return count
        }
    }

    private fun fold(term: String) = Folded(term).chars

    /** Index and length in [text] of the first match of [term], ignoring case and accents. */
    fun find(text: String, term: String, startIndex: Int = 0): Pair<Int, Int>? {
        if (startIndex >= text.length) return null
        return Folded(text).find(fold(term), startIndex)
    }

    /**
     * Searches notes, keeping each note's folded text for the next search. A note is folded again only when
     * it changed. May be used from any thread; one search runs at a time.
     */
    class Index {
        private class Entry(val note: Note) {
            val title = note.displayTitle
            val foldedTitle = Folded(title)
            val tags = note.tags.map { Folded(it) }
            val destination = Folded(note.destinationDisplay)
            val content = Folded(note.content)
        }

        private var entries = HashMap<UUID, Entry>()

        @Synchronized
        fun search(query: String, notes: List<Note>, limit: Int = 50): List<SearchResult> {
            val terms = terms(query).map { if (it.startsWith("#")) "#" + fold(it.substring(1)) else fold(it) }
            if (terms.isEmpty()) return emptyList()
            // Notes that are gone drop out of the index here
            val current = HashMap<UUID, Entry>(notes.size * 2)
            for (note in notes) current[note.id] = entries[note.id]?.takeIf { it.note == note } ?: Entry(note)
            entries = current
            return notes.mapNotNull { match(current.getValue(it.id), terms) }
                .sortedWith(compareByDescending<SearchResult> { it.score }.thenByDescending { it.note.updatedAt })
                .take(limit)
        }

        /** [terms] are folded already; one for tags only still starts with `#` */
        private fun match(entry: Entry, terms: List<String>): SearchResult? {
            val note = entry.note
            var score = 0
            var snippet: String? = null

            for (term in terms) {
                if (term.startsWith("#")) {
                    val tag = term.substring(1)
                    val hit = entry.tags.firstOrNull { it.find(tag) != null } ?: return null
                    score += if (hit.chars == tag) 12 else 8
                    continue
                }
                var matched = false
                entry.foldedTitle.find(term)?.let { (index, _) ->
                    matched = true
                    score += if (index == 0) 14 else 10
                }
                if (entry.tags.any { it.find(term) != null }) {
                    matched = true
                    score += 6
                }
                if (entry.destination.find(term) != null) {
                    matched = true
                    score += 3
                }
                entry.content.find(term)?.let { (index, length) ->
                    matched = true
                    score += 1 + entry.content.count(term, most = 5)
                    if (snippet == null) snippet = makeSnippet(note.content, index, length)
                }
                if (!matched) return null
            }
            if (note.isPinned) score += 1
            return SearchResult(note, score, snippet)
        }
    }

    /** About 90 characters of one line around the match, with ellipses where it was cut. */
    fun makeSnippet(text: String, index: Int, length: Int): String {
        val lineStart = if (index == 0) 0 else text.lastIndexOfAny(charArrayOf('\n', '\r'), index - 1) + 1
        val lineEndIndex = text.indexOfAny(charArrayOf('\n', '\r'), index + length)
        val lineEnd = if (lineEndIndex < 0) text.length else lineEndIndex
        val start = safeBoundary(text, maxOf(index - 30, lineStart))
        val end = safeBoundary(text, minOf(index + length + 60, lineEnd))
        var snippet = text.substring(start, end).trim(' ', '\t')
        if (start > lineStart) snippet = "…$snippet"
        if (end < lineEnd) snippet += "…"
        return snippet
    }

    /** Moves a cut point off the middle of a surrogate pair. */
    private fun safeBoundary(text: String, position: Int): Int =
        if (position > 0 && position < text.length && text[position].isLowSurrogate()) position - 1 else position
}
