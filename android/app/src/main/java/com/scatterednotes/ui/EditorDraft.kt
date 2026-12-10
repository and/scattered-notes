package com.scatterednotes.ui

import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.listSaver
import com.scatterednotes.core.Note

/**
 * What a note's editor holds: the text in its fields, and the text known to be in the note's file.
 *
 * The fields only count as saved once the store says the file was written. Until then a save is "sent",
 * and the fields are never filled from the list of notes, which still holds the text from before the save.
 * [minRevision] is the first state that holds the last save, so an older state arriving late is ignored too.
 */
data class EditorDraft(
    /** null until the note is read */
    val title: String?,
    val content: String?,
    /** The title and text last read from or written to the file */
    val syncedTitle: String?,
    val syncedContent: String?,
    /** The title and text of the save that has not ended yet */
    val sentTitle: String? = null,
    val sentContent: String? = null,
    /** The last save could not be written, and nothing was typed since */
    val saveFailed: Boolean = false,
    val minRevision: Long = 0,
) {
    val isLoaded: Boolean get() = title != null && content != null
    val isEdited: Boolean get() = title != syncedTitle || content != syncedContent
    val isSaving: Boolean get() = sentTitle != null && sentContent != null
    val isBlank: Boolean get() = title.isNullOrBlank() && content.isNullOrBlank()

    fun typed(title: String? = this.title, content: String? = this.content): EditorDraft =
        if (title == this.title && content == this.content) this else copy(title = title, content = content, saveFailed = false)

    /**
     * The draft after the list of notes showed [note] in state [revision]: the fields take the note's text
     * when it is first there, and again when it changed on another device while nothing was typed here.
     */
    fun following(note: Note?, revision: Long): EditorDraft = when {
        note == null -> this
        !isLoaded -> copy(title = note.title, content = note.content, syncedTitle = note.title, syncedContent = note.content)
        isEdited || isSaving || revision < minRevision -> this
        note.title == title && note.content == content -> this
        else -> copy(title = note.title, content = note.content, syncedTitle = note.title, syncedContent = note.content)
    }

    /** The draft while its fields are being written */
    fun sending(): EditorDraft = copy(sentTitle = title, sentContent = content, saveFailed = false)

    /**
     * The draft after the sent text was written as [note], first held by state [revision]. Fields not
     * touched since take the note's text, which has the days the store writes into lines.
     */
    fun saved(note: Note, revision: Long): EditorDraft {
        val untouched = title == sentTitle && content == sentContent
        return copy(
            title = if (untouched) note.title else title,
            content = if (untouched) note.content else content,
            syncedTitle = if (untouched) note.title else sentTitle,
            syncedContent = if (untouched) note.content else sentContent,
            sentTitle = null, sentContent = null, saveFailed = false, minRevision = revision,
        )
    }

    /**
     * The draft after the file turned out to be changed elsewhere: the fields show that newer [note]. What
     * was in them is kept by the caller as a note of its own.
     */
    fun replaced(note: Note, revision: Long): EditorDraft =
        EditorDraft(note.title, note.content, note.title, note.content, minRevision = revision)

    /** The draft after the sent text could not be written: the fields keep it and still count as not saved */
    fun failed(): EditorDraft = copy(sentTitle = null, sentContent = null, saveFailed = true)

    companion object {
        /** A new note starts empty; an existing one waits for its text */
        fun start(isNew: Boolean): EditorDraft =
            if (isNew) EditorDraft("", "", "", "") else EditorDraft(null, null, null, null)

        /** A save under way is not kept: after a restart nobody would hear how it ended, so the text is sent again */
        val Saver: Saver<EditorDraft, Any> = listSaver(
            save = { listOf(it.title, it.content, it.syncedTitle, it.syncedContent) },
            restore = { EditorDraft(it[0], it[1], it[2], it[3]) },
        )
    }
}
