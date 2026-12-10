package com.scatterednotes.ui

import android.app.Application
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.scatterednotes.core.AgendaItem
import com.scatterednotes.core.CategoryType
import com.scatterednotes.core.Mentions
import com.scatterednotes.core.Note
import com.scatterednotes.core.ProjectArea
import com.scatterednotes.storage.AppFolder
import com.scatterednotes.storage.NoteStore
import com.scatterednotes.update.Updater
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.util.UUID

/** Everything the screens show, read from the store after each change. */
data class NotesState(
    val notes: List<Note> = emptyList(),
    val projects: List<ProjectArea> = emptyList(),
    val agenda: List<AgendaItem> = emptyList(),
    val loaded: Boolean = false,
    /** Goes up each time the store is read again, so a screen can tell an older state from a newer one */
    val revision: Long = 0,
    /** Set while the notes folder cannot be read, e.g. a picked folder that was removed; the notes shown are the last ones read */
    val folderProblem: String? = null,
)

/** A short message for the person, with something they can do about it if [action] is set. */
data class Notice(val message: String, val action: String? = null, val onAction: () -> Unit = {})

/**
 * How a save ended: the note as written, or null when it could not be written, and the first state that holds it.
 * With [changedElsewhere] nothing was written: [note] is the newer version found in the file, which was changed
 * on another device or in another app since it was read.
 */
data class SaveResult(val note: Note?, val revision: Long, val changedElsewhere: Boolean = false)

/**
 * Owns the note store and runs every file operation on one background thread, in order, so the UI never
 * waits on storage and two writes never overlap.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class AppViewModel(application: Application) : AndroidViewModel(application) {
    private val prefs = application.getSharedPreferences(AppFolder.PREFS, Context.MODE_PRIVATE)
    private val io = Dispatchers.IO.limitedParallelism(1)
    private lateinit var store: NoteStore

    private val _state = MutableStateFlow(NotesState())
    val state: StateFlow<NotesState> = _state.asStateFlow()

    /** Updates from GitHub; does nothing in the Google Play build */
    val updater = Updater(application, viewModelScope)

    private val _folderName = MutableStateFlow<String?>(null)
    /** Name of the picked folder, or null when notes are kept in the app's own storage. */
    val folderName: StateFlow<String?> = _folderName.asStateFlow()

    private val _notice = MutableStateFlow<Notice?>(null)
    /** Something the person should know about, such as a note that could not be saved, until [noticeShown] */
    val notice: StateFlow<Notice?> = _notice.asStateFlow()

    fun noticeShown() {
        _notice.value = null
    }

    private fun tell(message: String) {
        _notice.value = Notice(message)
    }

    /** Only read and written on the storage thread */
    private var revision = 0L
    private var folderProblem: String? = null
    /** What to say while the picked folder's permission is gone; see [AppFolder] */
    @Volatile
    private var lostFolder: String? = null

    private val _leftOnPhone = MutableStateFlow(0)
    /**
     * How many notes are in the app's own folder and not in the picked one. Picking a folder does not move
     * the notes written before; without a word about them they would simply seem gone.
     */
    val leftOnPhone: StateFlow<Int> = _leftOnPhone.asStateFlow()

    init {
        openFolder()
    }

    private fun pickedTree(): Uri? = prefs.getString(KEY_TREE, null)?.let(Uri::parse)

    private fun openFolder() {
        val (root, name, journal, problem) = AppFolder.open(getApplication())
        _folderName.value = name
        lostFolder = problem
        store = NoteStore(root, journal = journal)
        reload()
        findNotesLeftOnPhone()
    }

    /** The notes of the app's own folder that the picked folder does not have; none while the own folder is in use */
    private fun NoteStore.notesLeftOnPhone(): List<Note> {
        if (_folderName.value == null || folderProblem != null) return emptyList()
        val own = NoteStore(AppFolder.own(getApplication()))
        try {
            // Only counted here; nothing in the app's own folder is touched
            own.loadAll(moveAreaNotes = false)
        } catch (_: Exception) {
            return emptyList()
        }
        val here = notes.map { it.id }.toSet()
        return own.notes.filter { it.id !in here }
    }

    private fun findNotesLeftOnPhone() = onStore { _leftOnPhone.value = notesLeftOnPhone().size }

    /** Copies the notes still only on the phone into the picked folder. They also stay on the phone. */
    fun copyNotesFromPhone() = onStore {
        val left = notesLeftOnPhone()
        val copied = copyIn(left)
        _leftOnPhone.value = left.size - copied
        tell(
            when {
                copied == left.size -> if (copied == 1) "1 note copied." else "$copied notes copied."
                else -> "$copied of ${left.size} notes copied. Check the notes folder and try again."
            },
        )
    }

    private fun publish() {
        revision++
        _state.value = NotesState(
            store.notes, store.projects, store.agendaItems(), loaded = true, revision = revision, folderProblem = folderProblem,
        )
    }

    /**
     * Runs [action] on the store. A folder that fails in a way the store did not expect is reported, not
     * left to stop the app: the app has to stay usable so another folder can be chosen.
     */
    private fun onStore(action: NoteStore.() -> Unit) {
        viewModelScope.launch(io) {
            try {
                store.action()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                tell("That couldn't be done. Check the notes folder in Settings.")
            }
            publish()
        }
    }

    /** Re-reads the folder, picking up notes changed on other devices. */
    fun reload() = onStore { read() }

    private val _refreshing = MutableStateFlow(false)
    /** True from a pull to refresh until the folder has been read, so the pulled-down circle stays that long */
    val refreshing: StateFlow<Boolean> = _refreshing.asStateFlow()

    /** Reads the folder again because the person asked for it */
    fun refresh() {
        _refreshing.value = true
        onStore {
            try {
                read()
            } finally {
                _refreshing.value = false
            }
        }
    }

    private fun NoteStore.read() {
        folderProblem = try {
            loadAll()
            null
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // IOException from a folder that is gone; anything else a provider throws means the same to the person
            lostFolder ?: "The notes folder can't be reached. It may have been moved, renamed or deleted, or its storage or app " +
                "is missing. Choose the folder again in Settings."
        }
    }

    /**
     * Saves what was typed in a note's editor. The text goes onto the note as the store has it at that
     * moment, not onto the copy a screen was showing, so a pin or a tick made just before is kept.
     * [onDone] hears how it ended, on the main thread. With [create] a note not in the store yet is made;
     * otherwise a note that is gone, deleted on another device for one, is not put back.
     *
     * A file changed elsewhere since it was read is not written over: the newer version is read and handed
     * to [onDone], which decides what becomes of the typing (see [keepCopy]).
     */
    fun saveText(id: UUID, title: String, content: String, create: Boolean, onDone: (SaveResult) -> Unit = {}) {
        viewModelScope.launch(io) {
            val newer = try {
                store.newerOnDisk(id)
            } catch (_: Exception) {
                null
            }
            val saved = newer == null && run {
                val base = store.notes.firstOrNull { it.id == id } ?: if (create) Note(id = id) else null
                base != null && store.save(base.copy(title = title, content = content, tags = Mentions.names(Mentions.Kind.TAG, content)))
            }
            publish()
            if (newer == null && !saved) tell("The note couldn't be saved. Check the notes folder in Settings.")
            val result = SaveResult(newer ?: if (saved) store.notes.firstOrNull { it.id == id } else null, revision, newer != null)
            launch(Dispatchers.Main) { onDone(result) }
        }
    }

    /**
     * Keeps what was typed in a note as a note of its own beside it, named "<title> (conflicting copy)" as on
     * the Mac and Windows, when the note itself was changed elsewhere meanwhile. Neither version is lost.
     */
    fun keepCopy(id: UUID, title: String, content: String) = onStore {
        val beside = notes.firstOrNull { it.id == id }
        val name = (title.trim().ifEmpty { Note(content = content).displayTitle }) + " (conflicting copy)"
        createNote(name, content, beside?.categoryType ?: CategoryType.INBOX, beside?.targetName, Mentions.names(Mentions.Kind.TAG, content))
        tell("This note was changed on another device. What you typed here is kept as \"$name\".")
    }

    /** Deletes the note with this ID as the store has it, so one saved a moment ago is found too. */
    fun delete(id: UUID) = onStore { remove(id, "Note deleted") }

    /** Removes a note emptied in its editor, unless its file was changed elsewhere meanwhile and so is not empty. */
    fun deleteEmptied(id: UUID) = onStore { if (newerOnDisk(id) == null) remove(id, "The emptied note was deleted") }

    /** Deletes the note and offers to put it back, with the text it had in its file. */
    private fun NoteStore.remove(id: UUID, message: String) {
        val note = notes.firstOrNull { it.id == id } ?: return
        if (!delete(note)) return tell("The note couldn't be deleted. Check the notes folder in Settings.")
        _notice.value = Notice(message, "Undo") {
            onStore { if (!restore(note)) tell("The note couldn't be put back. Check the notes folder in Settings.") }
        }
    }

    fun togglePin(id: UUID) = onStore {
        // The pin goes onto the newest version of the note
        newerOnDisk(id)
        notes.firstOrNull { it.id == id }?.let { togglePin(it) }
    }

    fun toggle(item: AgendaItem) = onStore {
        // A repeating to-do is ticked for the day the item shows
        if (!toggleChecklistItem(item.noteId, item.lineIndex, if (item.recurrence != null && !item.isDone) item.date else null)) {
            tell("That note has changed since it was read. Check the list and tick it again.")
        }
    }

    /** Saves a captured thought as a note. [onDone] hears whether it is in the folder, on the main thread. */
    fun capture(text: String, category: CategoryType, targetName: String?, tags: List<String>, onDone: (saved: Boolean) -> Unit) {
        viewModelScope.launch(io) {
            val saved = try {
                val note = store.createNote(content = text, category = category, targetName = targetName, tags = tags)
                store.notes.any { it.id == note.id }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                false
            }
            publish()
            launch(Dispatchers.Main) { onDone(saved) }
        }
    }

    fun useFolder(tree: Uri) {
        val resolver = getApplication<Application>().contentResolver
        val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        try {
            resolver.takePersistableUriPermission(tree, flags)
        } catch (_: SecurityException) {
            // Some folders, such as ones of a cloud app, cannot be kept after the picker closes
            tell("Android doesn't let apps keep using that folder. Choose another one.")
            return
        }
        pickedTree()?.takeIf { it != tree }?.let { old ->
            runCatching { resolver.releasePersistableUriPermission(old, flags) }
        }
        prefs.edit().putString(KEY_TREE, tree.toString()).apply()
        viewModelScope.launch(io) { openFolder() }
    }

    fun useAppFolder() {
        prefs.edit().remove(KEY_TREE).apply()
        viewModelScope.launch(io) { openFolder() }
    }

    override fun onCleared() {
        updater.close()
    }

    private companion object {
        const val KEY_TREE = AppFolder.KEY_TREE
    }
}
