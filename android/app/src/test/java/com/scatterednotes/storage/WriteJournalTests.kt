package com.scatterednotes.storage

import com.scatterednotes.core.NoteFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException
import java.nio.file.Files

class WriteJournalTests {
    /**
     * A folder written the way a picked folder is: the file is emptied and filled again. While [cut] is set
     * a write stops halfway, as when the app is stopped or the folder's provider fails.
     */
    private class CutOff(private val real: NoteFolder, private val cut: () -> Boolean) : NoteFolder {
        override val name get() = real.name
        override val writesAtomically get() = false
        override fun folders() = real.folders().map { CutOff(it, cut) }
        override fun files() = real.files()
        override fun folder(name: String, create: Boolean) = real.folder(name, create)?.let { CutOff(it, cut) }
        override fun read(name: String) = real.read(name)
        override fun delete(name: String) = real.delete(name)
        override fun write(name: String, text: String) {
            if (!cut()) return real.write(name, text)
            real.write(name, text.take(text.length / 2))
            throw IOException("cut off")
        }
    }

    private fun inFolders(test: (notes: File, journal: WriteJournal, pending: File) -> Unit) {
        val root = Files.createTempDirectory("sn-journal").toFile()
        try {
            val pending = File(root, "pending")
            test(File(root, "notes").apply { mkdirs() }, WriteJournal(pending), pending)
        } finally {
            root.deleteRecursively()
        }
    }

    private fun pendingCount(dir: File) = dir.listFiles()?.size ?: 0

    @Test
    fun aWriteThatEndedLeavesNothingBehind() = inFolders { notes, journal, pending ->
        val store = NoteStore(CutOff(LocalFolder(notes)) { false }, journal = journal)
        store.loadAll()
        val note = store.createNote("Errands", "buy tomatoes")
        assertTrue(store.save(note.copy(content = "buy tomatoes and basil")))
        assertEquals(0, pendingCount(pending))
    }

    @Test
    fun aWriteCutOffHalfwayIsFinishedOnTheNextRead() = inFolders { notes, journal, pending ->
        var cut = false
        val store = NoteStore(CutOff(LocalFolder(notes)) { cut }, journal = journal)
        store.loadAll()
        val note = store.createNote("Errands", "buy tomatoes")
        val file = File(notes, note.filePath!!)

        cut = true
        assertFalse(store.save(note.copy(content = "buy tomatoes, basil and a very long list of other things")))
        assertFalse("the file is left cut short", file.readText().contains("other things"))

        // The app starts again
        cut = false
        val again = NoteStore(CutOff(LocalFolder(notes)) { false }, journal = journal)
        again.loadAll()
        assertEquals("buy tomatoes, basil and a very long list of other things", again.notes.single().content)
        assertEquals(note.id, again.notes.single().id)
        assertEquals(0, pendingCount(pending))
    }

    @Test
    fun aFileCutShortByTheAppItselfIsNotTakenForAChangeFromElsewhere() = inFolders { notes, journal, _ ->
        var cut = false
        val store = NoteStore(CutOff(LocalFolder(notes)) { cut }, journal = journal)
        store.loadAll()
        val note = store.createNote("Errands", "buy tomatoes")
        val file = File(notes, note.filePath!!)
        cut = true
        assertFalse(store.save(note.copy(content = "buy tomatoes and basil")))

        // The folder works again and the editor tries once more
        cut = false
        assertEquals(null, store.newerOnDisk(note.id))
        assertTrue(file.readText().endsWith("buy tomatoes and basil"))
        assertTrue(store.save(store.notes.single().copy(content = "buy tomatoes, basil and bread")))
        assertTrue(file.readText().endsWith("buy tomatoes, basil and bread"))
    }

    @Test
    fun aNewNoteWhoseFirstWriteWasCutOffIsNotLost() = inFolders { notes, journal, _ ->
        val store = NoteStore(CutOff(LocalFolder(notes)) { true }, journal = journal)
        store.loadAll()
        val made = store.createNote("Idea", "a thought worth keeping")
        assertTrue(store.notes.isEmpty())

        val again = NoteStore(CutOff(LocalFolder(notes)) { false }, journal = journal)
        again.loadAll()
        assertEquals("a thought worth keeping", again.notes.single().content)
        assertEquals(made.id, again.notes.single().id)
    }

    @Test
    fun aFileChangedElsewhereAfterACutOffWriteIsKeptAndTheTextBecomesACopy() = inFolders { notes, journal, pending ->
        var cut = false
        val store = NoteStore(CutOff(LocalFolder(notes)) { cut }, journal = journal)
        store.loadAll()
        val note = store.createNote("Errands", "buy tomatoes")
        val file = File(notes, note.filePath!!)

        cut = true
        assertFalse(store.save(note.copy(content = "buy tomatoes and basil")))
        // Another device's version arrives before the app reads the folder again
        file.writeText(NoteFormat.serialize(note.copy(content = "something else entirely")))

        val again = NoteStore(CutOff(LocalFolder(notes)) { false }, journal = journal)
        again.loadAll()
        assertEquals(2, again.notes.size)
        assertEquals("something else entirely", again.notes.single { it.id == note.id }.content)
        val copy = again.notes.single { it.id != note.id }
        assertEquals("buy tomatoes and basil", copy.content)
        assertEquals("Errands (conflicting copy)", copy.title)
        assertEquals(0, pendingCount(pending))
    }

    @Test
    fun aDeletedNoteIsNotBroughtBackByAWriteThatNeverEnded() = inFolders { notes, journal, _ ->
        var cut = false
        val store = NoteStore(CutOff(LocalFolder(notes)) { cut }, journal = journal)
        store.loadAll()
        val note = store.createNote("Errands", "buy tomatoes")
        cut = true
        store.save(note.copy(content = "buy tomatoes and basil"))
        assertTrue(store.delete(store.notes.single()))

        val again = NoteStore(CutOff(LocalFolder(notes)) { false }, journal = journal)
        again.loadAll()
        assertTrue(again.notes.isEmpty())
    }

    @Test
    fun theAppsOwnFolderNeedsNoJournal() = inFolders { notes, journal, pending ->
        val store = NoteStore(LocalFolder(notes), journal = journal)
        store.loadAll()
        store.createNote("Errands", "buy tomatoes")
        assertFalse(pending.exists())
    }

    @Test
    fun anEntryKeepsItsTextExactly() = inFolders { _, journal, _ ->
        val text = "---\ntitle: \"a\"\n---\n\nline one\r\nline two\n\n"
        journal.begin("Projects/Home & Garden/2026-12-10_a.md", text, "abc")
        journal.begin("Inbox/b.md", "", null)
        val entries = journal.entries().associateBy { it.path }
        assertEquals(WriteJournal.Entry("Projects/Home & Garden/2026-12-10_a.md", text, "abc"), entries["Projects/Home & Garden/2026-12-10_a.md"])
        assertEquals(WriteJournal.Entry("Inbox/b.md", "", null), entries["Inbox/b.md"])
        journal.done("Inbox/b.md")
        assertEquals(1, journal.entries().size)
    }
}
