package com.scatterednotes.ui

import androidx.compose.runtime.saveable.SaverScope
import com.scatterednotes.core.Note
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class EditorDraftTests {
    private val stored = Note(title = "Errands", content = "buy milk")

    private fun opened() = EditorDraft.start(isNew = false).following(stored, revision = 1)

    @Test
    fun anExistingNoteFillsTheFieldsOnce() {
        val draft = opened()
        assertEquals("Errands", draft.title)
        assertEquals("buy milk", draft.content)
        assertFalse(draft.isEdited)
    }

    @Test
    fun theOldTextNeverComesBackWhileASaveIsUnderWay() {
        val sending = opened().typed(content = "buy milk and eggs").sending()
        // The list of notes still holds the text from before the save
        assertEquals("buy milk and eggs", sending.following(stored, revision = 1).content)
    }

    @Test
    fun aStateOlderThanTheSaveIsIgnoredAfterIt() {
        val written = stored.copy(content = "buy milk and eggs")
        val saved = opened().typed(content = "buy milk and eggs").sending().saved(written, revision = 2)
        assertFalse(saved.isEdited)
        assertEquals("buy milk and eggs", saved.following(stored, revision = 1).content)
        assertEquals("buy milk and eggs", saved.following(written, revision = 2).content)
    }

    @Test
    fun aFailedSaveKeepsTheTextAndStaysUnsaved() {
        val failed = opened().typed(content = "buy milk and eggs").sending().failed()
        assertTrue(failed.saveFailed)
        assertTrue(failed.isEdited)
        assertFalse(failed.isSaving)
        assertEquals("buy milk and eggs", failed.following(stored, revision = 5).content)
        assertFalse("typing again lets the save be tried again", failed.typed(content = "buy milk, eggs").saveFailed)
    }

    @Test
    fun untouchedFieldsTakeTheDaysTheStoreWrote() {
        val written = stored.copy(content = "call the bank tomorrow 📅 2026-12-11")
        val saved = opened().typed(content = "call the bank tomorrow").sending().saved(written, revision = 2)
        assertEquals(written.content, saved.content)
        assertFalse(saved.isEdited)
    }

    @Test
    fun textTypedDuringASaveIsKeptAndStillToBeSaved() {
        val written = stored.copy(content = "call the bank tomorrow 📅 2026-12-11")
        val saved = opened().typed(content = "call the bank tomorrow").sending()
            .typed(content = "call the bank tomorrow at 5")
            .saved(written, revision = 2)
        assertEquals("call the bank tomorrow at 5", saved.content)
        assertTrue(saved.isEdited)
        assertEquals("call the bank tomorrow at 5", saved.following(written, revision = 2).content)
    }

    @Test
    fun aChangeFromAnotherDeviceShowsWhenNothingWasTyped() {
        val elsewhere = stored.copy(content = "buy milk\nbuy bread")
        assertEquals(elsewhere.content, opened().following(elsewhere, revision = 2).content)
        val typing = opened().typed(content = "buy milk!")
        assertEquals("buy milk!", typing.following(elsewhere, revision = 2).content)
    }

    @Test
    fun aNewNoteStartsEmptyAndUnedited() {
        val draft = EditorDraft.start(isNew = true)
        assertTrue(draft.isLoaded)
        assertTrue(draft.isBlank)
        assertFalse(draft.isEdited)
    }

    @Test
    fun aNewerVersionFromElsewhereTakesTheFields() {
        val elsewhere = stored.copy(content = "buy milk\nbuy bread")
        val draft = opened().typed(content = "buy milk and eggs").sending().typed(content = "buy milk and eggs!")
            .replaced(elsewhere, revision = 3)
        assertEquals(elsewhere.content, draft.content)
        assertFalse(draft.isEdited)
        assertFalse(draft.isSaving)
        assertEquals("an older state does not bring the old text back", elsewhere.content, draft.following(stored, revision = 2).content)
    }

    private fun kept(draft: EditorDraft): Any? = with(EditorDraft.Saver) { SaverScope { true }.save(draft) }

    private fun throughTheBackground(draft: EditorDraft): EditorDraft? = kept(draft)?.let { EditorDraft.Saver.restore(it) }

    @Test
    fun aDraftComesBackFromTheBackgroundAsItWas() {
        val unedited = opened()
        assertEquals(unedited, throughTheBackground(unedited))
        val edited = opened().typed(title = "Errands today", content = "buy milk and eggs")
        assertEquals(edited, throughTheBackground(edited))
        assertTrue(throughTheBackground(edited)!!.isEdited)
        assertEquals(EditorDraft.start(isNew = false), throughTheBackground(EditorDraft.start(isNew = false)))
        // A save under way is sent again after a restart
        val sending = edited.sending()
        assertEquals(edited, throughTheBackground(sending))
    }

    @Test
    fun aLongNoteIsKeptOnceAndAVeryLongOneNotAtAll() {
        val long = "x".repeat(EditorDraft.MOST_KEPT_CHARACTERS - 10)
        val draft = EditorDraft.start(isNew = false).following(Note(title = "Log", content = long), revision = 1)
        val list = kept(draft) as List<*>
        assertEquals("the text is there once, not also as the text in the file", 1, list.count { it == long })
        assertEquals(draft, throughTheBackground(draft))

        val veryLong = EditorDraft.start(isNew = false).following(Note(title = "Log", content = long + long), revision = 1)
        assertEquals("none of its text is kept", emptyList<Any?>(), kept(veryLong))
        assertEquals("it is read from its file again", EditorDraft.start(isNew = false), throughTheBackground(veryLong))
    }
}
