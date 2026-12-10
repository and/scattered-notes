package com.scatterednotes.storage

import com.scatterednotes.core.AgendaExtractor
import com.scatterednotes.core.AgendaItem
import com.scatterednotes.core.CategoryType
import com.scatterednotes.core.Checklist
import com.scatterednotes.core.FileNames
import com.scatterednotes.core.Mentions
import com.scatterednotes.core.Note
import com.scatterednotes.core.NoteFormat
import com.scatterednotes.core.ProjectArea
import java.io.IOException
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.UUID

/**
 * Reads and writes the notes folder, in the layout the Mac and Windows apps use: Inbox and Projects/<name>,
 * plus the agenda log. Call it from one thread at a time.
 *
 * Areas (Areas/<name>) were replaced by tags: a note still in an area, written by an older version, moves to
 * the Inbox tagged with the area's name. The Mac app removes the emptied area folders.
 *
 * Data safety rules: a moved note's new file is written before the old one is removed; loading never writes a
 * note file, but for moving notes out of areas, and not even that when the folder is only read in the
 * background (`loadAll(moveAreaNotes = false)`); files that cannot be read are left alone; a file changed elsewhere since it was read is read again
 * before anything is written to it (see [newerOnDisk]); a write to a folder that cannot replace a file in one
 * step is kept in [journal] until it has ended, and finished on the next read if it was cut off (see [recover]); a folder that cannot be reached is an error, never an
 * empty list of notes.
 */
class NoteStore(
    private val root: NoteFolder,
    private val zone: ZoneId = ZoneId.systemDefault(),
    journal: WriteJournal? = null,
) {
    /** Not needed where a write already leaves either the old file or the new one */
    private val journal: WriteJournal? = journal.takeIf { !root.writesAtomically }

    var notes: List<Note> = emptyList()
        private set
    var projects: List<ProjectArea> = emptyList()
        private set

    /**
     * Each file as the store last read or wrote it, by path: its parsed note, reused while the file's
     * modification time and size are unchanged, and a digest of its text, which tells a file really changed
     * elsewhere from one whose time a sync app merely touched.
     */
    private data class CachedFile(val modified: Instant?, val size: Long, val note: Note, val digest: String)

    private fun digest(text: String): String = WriteJournal.digest(text)
    private val fileCache = mutableMapOf<String, CachedFile>()

    /**
     * Agenda items per note, valid while the note's text and last update are unchanged and the day is the
     * same: a repeating to-do has a new item each day.
     */
    private data class CachedAgenda(val content: String, val updatedAt: Instant, val day: LocalDate, val items: List<AgendaItem>)
    private val agendaCache = mutableMapOf<UUID, CachedAgenda>()

    private fun folder(path: List<String>, create: Boolean): NoteFolder? =
        path.fold(root as NoteFolder?) { parent, name -> parent?.folder(name, create) }

    private fun directory(category: CategoryType, targetName: String?): List<String> {
        val name = targetName?.trim()?.takeIf { it.isNotEmpty() } ?: "General"
        return when (category) {
            CategoryType.PROJECT -> listOf("Projects", name)
            CategoryType.AREA -> listOf("Areas", name)
            CategoryType.INBOX -> listOf("Inbox")
        }
    }

    /**
     * Reads the folder again. Throws [IOException] when it cannot be reached, e.g. a picked folder that was
     * removed; [notes] then stay as they were. Folders are only made when a note is saved into them.
     */
    @Throws(IOException::class)
    fun loadAll(moveAreaNotes: Boolean = true) {
        recover()
        val inbox = folder(listOf("Inbox"), create = false)
        val projectsDir = folder(listOf("Projects"), create = false)
        val areasDir = folder(listOf("Areas"), create = false)
        projects = projectsDir?.folders()?.map { ProjectArea(it.name, CategoryType.PROJECT) }?.sortedBy { it.name.lowercase() } ?: emptyList()

        val loaded = mutableListOf<Note>()
        inbox?.let { loaded += loadNotes(it, listOf("Inbox"), CategoryType.INBOX, null) }
        projectsDir?.folders()?.forEach { loaded += loadNotes(it, listOf("Projects", it.name), CategoryType.PROJECT, it.name) }
        areasDir?.folders()?.forEach { loaded += loadNotes(it, listOf("Areas", it.name), CategoryType.AREA, it.name) }

        val loadedPaths = loaded.mapNotNull { it.filePath }.toSet()
        fileCache.keys.retainAll(loadedPaths)

        // A crash while moving a note can leave its file in two folders. Show the newest copy and leave the
        // other file on disk untouched
        val newest = mutableMapOf<UUID, Note>()
        for (note in loaded) {
            val seen = newest[note.id]
            if (seen == null || seen.updatedAt <= note.updatedAt) newest[note.id] = note
        }
        val unique = loaded.filter { newest[it.id]?.filePath == it.filePath }

        agendaCache.keys.retainAll(unique.map { it.id }.toSet())

        notes = sorted(unique)
        if (moveAreaNotes) moveAreaNotesToInbox()
    }

    /**
     * Finishes the writes that were cut off: the app was stopped while a file was being filled, or the folder
     * could not be written at the time. The kept text is written when the file is as it was before the write,
     * or is empty or the start of the text, which is what a cut-off write leaves. A file that holds something
     * else was changed elsewhere since; it is left alone and the kept text becomes a note beside it, named
     * "<title> (conflicting copy)". Throws [IOException] when the folder cannot be reached; the writes stay kept.
     */
    @Throws(IOException::class)
    private fun recover() {
        val journal = journal ?: return
        for (entry in journal.entries()) {
            val parts = entry.path.split('/')
            val name = parts.last()
            val dir = folder(parts.dropLast(1), create = true) ?: continue
            val exists = dir.file(name) != null
            // A file that is there but cannot be read now is tried again on the next read
            val current = if (exists) dir.read(name) ?: continue else null
            when {
                current == entry.text -> {}
                current == null || entry.text.startsWith(current) || digest(current) == entry.baseDigest -> {
                    dir.write(name, entry.text)
                    // It is this app's own text, so it must not look like a change from elsewhere afterwards
                    dir.file(name)?.let { file ->
                        val known = fileCache[entry.path]?.note?.id
                        fileCache[entry.path] = CachedFile(
                            file.modified, file.size, NoteFormat.parse(entry.text, entry.path, file.modified, knownId = known), digest(entry.text),
                        )
                    }
                }
                else -> {
                    val kept = NoteFormat.parse(entry.text)
                    // A write of a new note whose name was taken meanwhile is simply that note, under another name
                    val title = if (entry.baseDigest == null) kept.title else kept.displayTitle + " (conflicting copy)"
                    val category = when (parts.first()) {
                        "Projects" -> CategoryType.PROJECT
                        else -> CategoryType.INBOX
                    }
                    val copy = kept.copy(
                        id = if (entry.baseDigest == null) kept.id else UUID.randomUUID(), title = title, filePath = null,
                        categoryType = category, targetName = if (category == CategoryType.PROJECT) parts.getOrNull(1) else null,
                    )
                    val into = folder(directory(copy.categoryType, copy.targetName), create = true) ?: continue
                    val copyName = uniqueFileName(copy, into) ?: continue
                    into.write(copyName, NoteFormat.serialize(copy))
                }
            }
            journal.done(entry.path)
        }
    }

    /** Moves each note still in an area to the Inbox, tagged with the area's name; see the class comment. */
    private fun moveAreaNotesToInbox() {
        for (note in notes.filter { it.categoryType == CategoryType.AREA }) {
            val tag = Mentions.tagNameForArea(note.targetName ?: "")
            val hasTag = Mentions.names(Mentions.Kind.TAG, note.content).any { it.equals(tag, ignoreCase = true) }
            val body = note.content.trim('\n', '\r')
            val content = when {
                hasTag -> note.content
                body.isEmpty() -> "#$tag"
                else -> "$body\n\n#$tag"
            }
            save(note.copy(content = content, categoryType = CategoryType.INBOX, targetName = null,
                tags = Mentions.names(Mentions.Kind.TAG, content)))
        }
    }

    private fun loadNotes(dir: NoteFolder, path: List<String>, category: CategoryType, targetName: String?): List<Note> =
        dir.files()
            .filter { it.name.endsWith(".md", ignoreCase = true) && !it.name.startsWith(".") }
            .mapNotNull { file ->
                val filePath = (path + file.name).joinToString("/")
                val cached = fileCache[filePath]
                val note = if (cached != null && cached.modified == file.modified && cached.size == file.size) {
                    cached.note
                } else {
                    val raw = dir.read(file.name) ?: return@mapNotNull null
                    NoteFormat.parse(raw, filePath, file.modified, knownId = cached?.note?.id).also {
                        fileCache[filePath] = CachedFile(file.modified, file.size, it, digest(raw))
                    }
                }
                placed(note, category, targetName)
            }

    /** Frontmatter without a destination takes it from the folder */
    private fun placed(note: Note, category: CategoryType, targetName: String?): Note =
        if (note.categoryType == CategoryType.INBOX && category != CategoryType.INBOX) {
            note.copy(categoryType = category, targetName = targetName)
        } else {
            note
        }

    /**
     * Reads the note's file again when it was changed elsewhere (another device, another app) since the store
     * read or wrote it, and returns the note as it is now; null when the file is as the store knows it. Call
     * it before changing a note, so a newer version is never saved over unseen. A file that is gone is not a
     * newer version: saving writes the note back.
     */
    @Throws(IOException::class)
    fun newerOnDisk(id: UUID): Note? {
        // A file cut short by this app's own unfinished write is not a newer version: finish the write first
        recover()
        val note = notes.firstOrNull { it.id == id } ?: return null
        val path = note.filePath ?: return null
        val cached = fileCache[path] ?: return null
        val parts = path.split('/')
        val name = parts.last()
        val dir = folder(parts.dropLast(1), create = false) ?: return null
        val entry = dir.file(name) ?: return null
        if (entry.modified == cached.modified && entry.size == cached.size) return null
        val raw = dir.read(name) ?: return null
        val sum = digest(raw)
        if (sum == cached.digest) {
            // Only the file's time moved, as some sync apps do; the text is what the store wrote
            fileCache[path] = cached.copy(modified = entry.modified, size = entry.size)
            return null
        }
        val parsed = NoteFormat.parse(raw, path, entry.modified, knownId = note.id)
        fileCache[path] = CachedFile(entry.modified, entry.size, parsed, sum)
        val category = when (parts.first()) {
            "Projects" -> CategoryType.PROJECT
            "Areas" -> CategoryType.AREA
            else -> CategoryType.INBOX
        }
        val newer = placed(parsed, category, if (category == CategoryType.INBOX) null else parts.getOrNull(1))
        // The file's own ID may be another one now, e.g. a different note synced in under the same name
        notes = sorted(notes.filter { it.id != note.id && it.id != newer.id } + newer)
        agendaCache.remove(note.id)
        return newer
    }

    fun createNote(
        title: String = "",
        content: String = "",
        category: CategoryType = CategoryType.INBOX,
        targetName: String? = null,
        tags: List<String> = emptyList(),
    ): Note {
        val now = Instant.now()
        val note = Note(title = title, content = content, categoryType = category, targetName = targetName,
            createdAt = now, updatedAt = now, tags = tags)
        save(note)
        return notes.firstOrNull { it.id == note.id } ?: note
    }

    /** Writes the note and updates [notes]. Returns false when the file could not be written. */
    fun save(note: Note): Boolean = try {
        write(note)
    } catch (_: IOException) {
        false
    } catch (_: SecurityException) {
        // The picked folder's permission was revoked
        false
    }

    private fun write(note: Note): Boolean {
        val existing = notes.firstOrNull { it.id == note.id }
        if (existing != null && existing.hasSameContent(note) && note.filePath != null) return true

        val target = if (note.categoryType == CategoryType.INBOX || note.targetName.isNullOrBlank()) note.targetName
        else FileNames.sanitizeFolderName(note.targetName).ifEmpty { null }
        var updated = note.copy(updatedAt = Instant.now(), targetName = target)
        updated = updated.copy(
            content = AgendaExtractor.resolvingDates(updated.content, existing?.content, existing?.updatedAt, updated.updatedAt, zone),
        )
        val destination = directory(updated.categoryType, updated.targetName)
        val dir = folder(destination, create = true) ?: return false

        var stale: String? = null
        val currentDir = updated.filePath?.substringBeforeLast('/', "")
        val fileName: String
        if (updated.filePath != null && currentDir == destination.joinToString("/")) {
            fileName = updated.filePath!!.substringAfterLast('/')
        } else {
            // Moved to another folder, or new. The old file goes only after the new one is safely written,
            // so a failure in between leaves a duplicate, never a lost note
            stale = updated.filePath
            fileName = uniqueFileName(updated, dir) ?: return false
            updated = updated.copy(filePath = (destination + fileName).joinToString("/"))
        }

        val path = (destination + fileName).joinToString("/")
        writeFile(dir, path, NoteFormat.serialize(updated), if (stale == null) fileCache[path]?.digest else null)
        if (stale != null && stale != updated.filePath) {
            // The note is safely in its new place; an old file that cannot be removed now is only a duplicate
            try {
                folder(stale.split('/').dropLast(1), create = false)?.delete(stale.substringAfterLast('/'))
            } catch (_: IOException) {
            }
        }

        notes = sorted(notes.filter { it.id != updated.id } + updated)
        return true
    }

    /** Writes [text] as the file at [path] in [dir]; [base] is the digest of the file as known before, null for a new one. */
    private fun writeFile(dir: NoteFolder, path: String, text: String, base: String?) {
        val fileName = path.substringAfterLast('/')
        // Kept until the write has ended. When the write fails the text stays kept, and is written the next
        // time the folder is read
        journal?.begin(path, text, base)
        dir.write(fileName, text)
        journal?.done(path)
        // The file as written is what is known of it now, so a later change is recognised as coming from elsewhere
        val entry = try { dir.file(fileName) } catch (_: IOException) { null }
        if (entry != null) fileCache[path] = CachedFile(entry.modified, entry.size, NoteFormat.parse(text, path, entry.modified), digest(text))
        else fileCache.remove(path)
    }

    /**
     * Puts back a note that was deleted, as it was: same text, same dates, and its old file name when that is
     * still free. Returns false when it could not be written.
     */
    fun restore(note: Note): Boolean = try {
        val destination = directory(note.categoryType, note.targetName)
        val dir = folder(destination, create = true)
        val name = dir?.let { note.filePath?.substringAfterLast('/')?.takeIf { old -> dir.file(old) == null } ?: uniqueFileName(note, dir) }
        if (dir == null || name == null) {
            false
        } else {
            val restored = note.copy(filePath = (destination + name).joinToString("/"))
            writeFile(dir, restored.filePath!!, NoteFormat.serialize(restored), null)
            notes = sorted(notes.filter { it.id != restored.id } + restored)
            true
        }
    } catch (_: IOException) {
        false
    } catch (_: SecurityException) {
        false
    }

    /**
     * Copies notes from another folder into this one, each as it is: same ID, text, dates and place (Inbox or
     * its project). A note whose ID is already here is left out, so copying twice makes no duplicates.
     * Returns how many were copied; the others are still where they came from.
     */
    fun copyIn(others: List<Note>): Int = others.count { other -> notes.none { it.id == other.id } && restore(other) }

    /** Removes the note's file and the note. Returns false, keeping the note, when the folder cannot be reached. */
    fun delete(note: Note): Boolean {
        try {
            note.filePath?.let { path -> folder(path.split('/').dropLast(1), create = false)?.delete(path.substringAfterLast('/')) }
        } catch (_: IOException) {
            return false
        }
        // A write of it that never ended must not bring the note back
        note.filePath?.let { journal?.done(it) }
        notes = notes.filter { it.id != note.id }
        agendaCache.remove(note.id)
        return true
    }

    fun togglePin(note: Note): Boolean = save(note.copy(isPinned = !note.isPinned))

    /**
     * Flips the checkbox on a line of a note; for a repeating to-do, [occurrence] is the day to tick. Returns false when nothing was ticked: the note is gone, could
     * not be written, or its file was changed elsewhere since it was read. In that case the newer text is
     * read instead, since the line number was for the older one.
     */
    fun toggleChecklistItem(noteId: UUID, lineIndex: Int, occurrence: LocalDate? = null): Boolean {
        try {
            if (newerOnDisk(noteId) != null) return false
        } catch (_: IOException) {
            return false
        }
        val note = notes.firstOrNull { it.id == noteId } ?: return false
        return save(note.copy(content = Checklist.toggleLine(lineIndex, note.content, occurrence, LocalDate.now(zone))))
    }

    /** To-dos and dated lines from every note, dated from when each line was written. */
    fun agendaItems(): List<AgendaItem> = notes.flatMap { agendaItems(it) }

    /** To-dos and dated lines of one note, dated from when each line was written. */
    fun agendaItems(note: Note): List<AgendaItem> {
        val today = LocalDate.now(zone)
        agendaCache[note.id]?.let {
            if (it.content == note.content && it.updatedAt == note.updatedAt && it.day == today) return it.items
        }
        val items = AgendaExtractor.items(note, zone, today)
        agendaCache[note.id] = CachedAgenda(note.content, note.updatedAt, today, items)
        return items
    }

    /** A file name no other note uses: clashing titles get 6 characters of the ID, then the whole ID. */
    private fun uniqueFileName(note: Note, dir: NoteFolder): String? {
        val taken = dir.files().map { it.name }.toSet()
        return listOf(0, 6, 36).map { FileNames.noteFileName(note, it, zone) }.firstOrNull { it !in taken }
    }

    private fun sorted(list: List<Note>) =
        list.sortedWith(compareByDescending<Note> { it.isPinned }.thenByDescending { it.updatedAt })
}
