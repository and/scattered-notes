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

    private val _problem = MutableStateFlow<String?>(null)
    /** Something that went wrong and the person should know about, until [problemShown] */
    val problem: StateFlow<String?> = _problem.asStateFlow()

    fun problemShown() {
        _problem.value = null
    }

    /** Only read and written on the storage thread */
    private var revision = 0L
    private var folderProblem: String? = null
    /** What to say while the picked folder's permission is gone; see [AppFolder] */
    @Volatile
    private var lostFolder: String? = null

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
                _problem.value = "That couldn't be done. Check the notes folder in Settings."
            }
            publish()
        }
    }

    /** Re-reads the folder, picking up notes changed on other devices. */
    fun reload() = onStore { read() }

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
            if (newer == null && !saved) _problem.value = "The note couldn't be saved. Check the notes folder in Settings."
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
        _problem.value = "This note was changed on another device. What you typed here is kept as \"$name\"."
    }

    /** Deletes the note with this ID as the store has it, so one saved a moment ago is found too. */
    fun delete(id: UUID) = onStore { notes.firstOrNull { it.id == id }?.let { delete(it) } }

    /** Removes a note emptied in its editor, unless its file was changed elsewhere meanwhile and so is not empty. */
    fun deleteEmptied(id: UUID) = onStore { if (newerOnDisk(id) == null) notes.firstOrNull { it.id == id }?.let { delete(it) } }

    fun togglePin(id: UUID) = onStore {
        // The pin goes onto the newest version of the note
        newerOnDisk(id)
        notes.firstOrNull { it.id == id }?.let { togglePin(it) }
    }

    fun toggle(item: AgendaItem) = onStore {
        // A repeating to-do is ticked for the day the item shows
        if (!toggleChecklistItem(item.noteId, item.lineIndex, if (item.recurrence != null && !item.isDone) item.date else null)) {
            _problem.value = "That note has changed since it was read. Check the list and tick it again."
        }
    }

    fun capture(text: String, category: CategoryType, targetName: String?, tags: List<String>) =
        onStore { createNote(content = text, category = category, targetName = targetName, tags = tags) }

    fun useFolder(tree: Uri) {
        val resolver = getApplication<Application>().contentResolver
        val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        try {
            resolver.takePersistableUriPermission(tree, flags)
        } catch (_: SecurityException) {
            // Some folders, such as ones of a cloud app, cannot be kept after the picker closes
            _problem.value = "Android doesn't let apps keep using that folder. Choose another one."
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
