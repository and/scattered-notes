package com.scatterednotes.core

import java.nio.ByteBuffer
import java.security.MessageDigest
import java.text.Normalizer
import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeParseException
import java.util.UUID

/** Reads and writes the note file format shared with the Mac and Windows apps. The body is kept exactly as it is. */
object NoteFormat {
    private val writeFormat = DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'").withZone(ZoneOffset.UTC)
    private val uuidPattern = Regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")

    fun formatDate(date: Instant): String = writeFormat.format(date)

    /** ISO 8601 with or without fractional seconds, any offset. */
    fun parseDate(value: String): Instant? = try {
        OffsetDateTime.parse(value, DateTimeFormatter.ISO_OFFSET_DATE_TIME).toInstant()
    } catch (_: DateTimeParseException) {
        null
    }

    private val appKeys = setOf("id", "title", "type", "target", "created_at", "updated_at", "pinned", "tags")

    /** Whether a frontmatter line begins a property: a key at the start of the line followed by ":". */
    private fun startsProperty(line: String): Boolean {
        val colon = line.indexOf(':')
        return colon > 0 && (line[0].isLetter() || line[0] == '_') &&
            line.substring(0, colon).all { it.isLetterOrDigit() || it == '_' || it == '-' || it == ' ' }
    }

    fun serialize(note: Note): String {
        val fm = StringBuilder("---\n")
        fm.append("id: ").append(note.idString).append('\n')
        fm.append("title: \"").append(escapeYaml(note.title)).append("\"\n")
        fm.append("type: ").append(note.categoryType.rawValue).append('\n')
        if (!note.targetName.isNullOrEmpty()) fm.append("target: \"").append(escapeYaml(note.targetName)).append("\"\n")
        fm.append("created_at: ").append(formatDate(note.createdAt)).append('\n')
        fm.append("updated_at: ").append(formatDate(note.updatedAt)).append('\n')
        if (note.isPinned) fm.append("pinned: true\n")
        if (note.tags.isNotEmpty()) fm.append("tags: [").append(note.tags.joinToString(", ") { "\"$it\"" }).append("]\n")
        if (note.extraFrontmatter.isNotEmpty()) fm.append(note.extraFrontmatter).append('\n')
        fm.append("---\n\n")
        var text = fm.toString() + note.content
        // Through plain breaks first, so a CR LF typed or pasted into the text is not doubled
        if (note.fileForm.crlf) text = text.replace("\r\n", "\n").replace("\n", "\r\n")
        return if (note.fileForm.byteOrderMark) "\uFEFF" + text else text
    }

    /**
     * Splits `---` delimited frontmatter from the body without altering the body. Delimiters must be lines
     * of their own, so "---" in a title or the body is never mistaken for one. null without a complete block.
     */
    fun splitFrontmatter(raw: String): Pair<String, String>? {
        if (!raw.startsWith("---")) return null
        fun isDelimiter(line: String) = line.trimEnd('\r').trim(' ', '\t') == "---"

        var cursor = 0
        fun nextLine(): Pair<String, Int>? {
            if (cursor >= raw.length) return null
            val newline = raw.indexOf('\n', cursor)
            return if (newline < 0) raw.substring(cursor) to raw.length else raw.substring(cursor, newline) to newline + 1
        }

        val opening = nextLine() ?: return null
        if (!isDelimiter(opening.first)) return null
        cursor = opening.second
        val yamlStart = cursor
        while (true) {
            val line = nextLine() ?: return null
            if (isDelimiter(line.first)) {
                val yaml = raw.substring(yamlStart, cursor)
                var bodyStart = line.second
                // Serialize writes one blank line between the frontmatter and the body
                if (raw.startsWith("\r\n", bodyStart)) bodyStart += 2
                else if (bodyStart < raw.length && raw[bodyStart] == '\n') bodyStart += 1
                return yaml to raw.substring(bodyStart)
            }
            cursor = line.second
        }
    }

    fun escapeYaml(value: String): String = value
        .replace("\\", "\\\\")
        .replace("\"", "\\\"")
        .replace("\n", "\\n")
        .replace("\r", "\\r")

    fun unescapeYaml(value: String): String {
        val result = StringBuilder(value.length)
        var i = 0
        while (i < value.length) {
            val ch = value[i]
            if (ch != '\\' || i + 1 >= value.length) {
                result.append(ch)
                i++
                continue
            }
            when (val escaped = value[i + 1]) {
                'n' -> result.append('\n')
                'r' -> result.append('\r')
                '"', '\\' -> result.append(escaped)
                // Not an escape the apps write: keep it, e.g. files edited by hand
                else -> result.append(ch).append(escaped)
            }
            i += 2
        }
        return result.toString()
    }

    /**
     * The id of a note whose file has no `id:` line, as a file made in another app has none until this app
     * saves it. It comes from where the file is in the notes folder ([relativePath], such as
     * "Inbox/Meeting notes.md"), so it is the same at every launch and the same one the Mac and iPhone apps
     * give the file: SHA-256 of "note-file", a line break and the path, first 16 bytes.
     */
    fun stableId(relativePath: String): UUID {
        // One spelling of accented letters, whichever one the disk or the sync service uses
        val path = Normalizer.normalize(relativePath, Normalizer.Form.NFC)
        val digest = MessageDigest.getInstance("SHA-256").digest("note-file\n$path".toByteArray(Charsets.UTF_8))
        val buffer = ByteBuffer.wrap(digest, 0, 16)
        return UUID(buffer.long, buffer.long)
    }

    /**
     * Parses a note file. Dates missing from the frontmatter fall back to [fileModified], then to now.
     * A file with no ID of its own, such as an Obsidian note, gets [knownId] when the file was read before,
     * so it stays the same note when another app changes it.
     */
    fun parse(fileText: String, filePath: String? = null, fileModified: Instant? = null, knownId: UUID? = null): Note {
        // See FileForm: the mark is taken off here and put back on saving. With the mark left on, the file
        // would not start with "---" and its frontmatter would be read as text
        val byteOrderMark = fileText.startsWith('\uFEFF')
        var raw = if (byteOrderMark) fileText.substring(1) else fileText
        // The file's own form is that of its first line break; a few CR LF pasted into a plain file stay plain
        var crlf = false
        if (raw.contains("\r\n")) {
            val first = raw.indexOf('\n')
            crlf = first > 0 && raw[first - 1] == '\r'
            raw = raw.replace("\r\n", "\n")
        }
        var id = knownId ?: filePath?.let(::stableId) ?: UUID.randomUUID()
        var title = ""
        var hasTitle = false
        var category = CategoryType.INBOX
        var target: String? = null
        var created: Instant? = null
        var updated: Instant? = null
        var tags = emptyList<String>()
        var pinned = false
        val extra = mutableListOf<String>()
        var body = raw

        splitFrontmatter(raw)?.let { (yaml, rest) ->
            body = rest
            // Split on "\n" only: titles may hold other Unicode line separators
            val lines = yaml.split('\n').toMutableList()
            if (lines.isNotEmpty() && lines.last().isEmpty()) lines.removeAt(lines.lastIndex)
            var i = 0
            while (i < lines.size) {
                val line = lines[i++]
                // A property is its "key:" line plus the indented or "- item" lines under it
                val block = mutableListOf<String>()
                while (i < lines.size && !startsProperty(lines[i])) block.add(lines[i++])
                val colon = line.indexOf(':')
                val key = if (colon > 0 && startsProperty(line)) line.substring(0, colon).trim() else ""
                if (key !in appKeys) {
                    extra.add(line)
                    extra.addAll(block)
                    continue
                }
                var value = line.substring(colon + 1).trim()
                if (key == "tags" && value.isEmpty()) {
                    // Obsidian writes tags as a block list
                    tags = block.map { it.trim() }.filter { it.startsWith("-") }
                        .map { it.substring(1).trim().trim('"', '\'', '#') }
                        .filter { it.isNotEmpty() }
                    continue
                }
                if (value.length >= 2 && value.startsWith("\"") && value.endsWith("\"")) {
                    value = unescapeYaml(value.substring(1, value.length - 1))
                }
                when (key) {
                    "id" -> if (uuidPattern.matches(value)) id = UUID.fromString(value)
                    "title" -> {
                        title = value
                        // As on the Mac: `title: ""` is a title, a bare `title:` is none
                        hasTitle = line.length > colon + 1
                    }
                    "type" -> CategoryType.fromRawValue(value)?.let { category = it }
                    "target" -> target = value
                    "pinned" -> pinned = value.equals("true", ignoreCase = true)
                    "created_at" -> created = parseDate(value) ?: created
                    "updated_at" -> updated = parseDate(value) ?: updated
                    "tags" -> tags = value.trim('[', ']').split(',')
                        .map { it.trim(' ', '\t').trim('"') }
                        .filter { it.isNotEmpty() }
                }
            }
        }

        // Tags written in the body count even when the frontmatter is older than the body
        val seenTags = tags.map { it.lowercase() }.toMutableSet()
        tags = tags + Mentions.names(Mentions.Kind.TAG, body).filter { seenTags.add(it.lowercase()) }

        val now = Instant.now()
        val note = Note(
            id = id,
            title = title,
            content = body,
            categoryType = category,
            targetName = target,
            createdAt = created ?: fileModified ?: now,
            updatedAt = updated ?: fileModified ?: now,
            tags = tags,
            filePath = filePath,
            isPinned = pinned,
            extraFrontmatter = extra.joinToString("\n"),
            fileForm = FileForm(crlf, byteOrderMark),
        )
        // A note without a title of its own, as Obsidian writes them, is named by its file, as in Obsidian
        // and in the Mac app. Saving it then writes that name as its title, not its first line
        val stem = if (hasTitle) "" else filePath.orEmpty().substringAfterLast('/').substringBeforeLast('.').trim()
        val named = if (stem.isNotEmpty()) note.copy(title = stem) else note
        return if (named.title.isEmpty()) named.copy(title = named.displayTitle) else named
    }
}
