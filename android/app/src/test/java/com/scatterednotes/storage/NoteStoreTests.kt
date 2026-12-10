package com.scatterednotes.storage

import com.scatterednotes.core.CategoryType
import com.scatterednotes.core.Note
import com.scatterednotes.core.NoteFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException
import java.nio.file.Files

class NoteStoreTests {
    @Test
    fun notesLeftInAreasMoveToTheInboxAsTags() {
        val root = Files.createTempDirectory("sn-store").toFile()
        try {
            val area = File(root, "Areas/Home Office").apply { mkdirs() }
            val desk = Note(title = "Desk", content = "Buy a lamp\n", categoryType = CategoryType.AREA, targetName = "Home Office")
            File(area, "desk.md").writeText(NoteFormat.serialize(desk))

            val store = NoteStore(LocalFolder(root))
            store.loadAll()

            val moved = store.notes.single()
            assertEquals(desk.id, moved.id)
            assertEquals(CategoryType.INBOX, moved.categoryType)
            assertEquals("Buy a lamp\n\n#home-office", moved.content)
            assertEquals(listOf("home-office"), moved.tags)
            assertTrue(File(root, "Inbox").listFiles()!!.any { it.name.endsWith(".md") })
            assertTrue(area.listFiles()!!.none { it.name.endsWith(".md") })
            assertTrue("no new Areas folder is made", !File(root, "Areas/General").exists())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun savingWritesDaysIntoTheNotesOwnFileAndOpeningNeverRewritesIt() {
        val root = Files.createTempDirectory("sn-store").toFile()
        try {
            val store = NoteStore(LocalFolder(root))
            store.loadAll()
            val note = store.createNote("Errands", "Buy tomatoes today")
            store.save(note.copy(content = note.content + "\nCall bank tomorrow"))
            val file = File(root, store.notes.single().filePath!!)
            val saved = file.readText()
            assertTrue(saved, saved.contains("Call bank tomorrow 📅 "))
            assertTrue(saved, !saved.contains("seen:"))
            assertTrue(!File(root, ".agenda-log.json").exists())
            val items = store.agendaItems(store.notes.single())
            assertEquals(items[0].date!!.plusDays(1), items[1].date)

            // A note written elsewhere has no markers; loading leaves it alone
            val outside = "---\nid: ${note.idString}\ntitle: Errands\n---\n\nbuy tomatoes today\n- [x] call bank tomorrow\n"
            file.writeText(outside)
            val reloaded = NoteStore(LocalFolder(root)).also { it.loadAll() }
            assertEquals(2, reloaded.agendaItems(reloaded.notes.single()).size)
            assertEquals(outside, file.readText())
        } finally {
            root.deleteRecursively()
        }
    }

    /** A folder that works until [broken] is set, like a picked folder whose storage went away */
    private class Flaky(private val real: NoteFolder, private val broken: () -> Boolean) : NoteFolder {
        private fun check() {
            if (broken()) throw IOException("gone")
        }
        override val name get() = real.name
        override fun folders(): List<NoteFolder> { check(); return real.folders().map { Flaky(it, broken) } }
        override fun files(): List<FileEntry> { check(); return real.files() }
        override fun folder(name: String, create: Boolean): NoteFolder? { check(); return real.folder(name, create)?.let { Flaky(it, broken) } }
        override fun read(name: String): String? = if (broken()) null else real.read(name)
        override fun write(name: String, text: String) { check(); real.write(name, text) }
        override fun delete(name: String): Boolean { check(); return real.delete(name) }
    }

    @Test
    fun aFolderThatCannotBeReachedIsAnErrorAndLosesNothing() {
        val root = Files.createTempDirectory("sn-store").toFile()
        try {
            var broken = false
            val store = NoteStore(Flaky(LocalFolder(root)) { broken })
            store.loadAll()
            val note = store.createNote("Errands", "Buy tomatoes")

            broken = true
            assertThrows(IOException::class.java) { store.loadAll() }
            assertEquals("the notes read before are still shown", listOf(note.id), store.notes.map { it.id })
            assertFalse(store.save(note.copy(content = "Buy potatoes")))
            assertFalse(store.createNote("New", "text").let { made -> store.notes.any { it.id == made.id } })
            assertFalse(store.delete(note))
            assertEquals(listOf(note.id), store.notes.map { it.id })

            broken = false
            store.loadAll()
            assertEquals("Buy tomatoes", store.notes.single().content)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun readingAFolderMakesNoFoldersInIt() {
        val root = Files.createTempDirectory("sn-store").toFile()
        try {
            NoteStore(LocalFolder(root)).loadAll()
            assertEquals(emptyList<String>(), root.list()!!.toList())
        } finally {
            root.deleteRecursively()
        }
    }

    /** Writes [text] to the file as another app would, making sure its time differs from the store's own write */
    private fun writeElsewhere(file: File, text: String) {
        val before = file.lastModified()
        file.writeText(text)
        file.setLastModified(before + 5000)
    }

    @Test
    fun aFileChangedElsewhereIsReadBeforeItIsWrittenTo() {
        val root = Files.createTempDirectory("sn-store").toFile()
        try {
            val store = NoteStore(LocalFolder(root))
            store.loadAll()
            val note = store.createNote("Errands", "- [ ] buy tomatoes")
            val file = File(root, store.notes.single().filePath!!)
            assertEquals("the store's own write is not a change from elsewhere", null, store.newerOnDisk(note.id))

            val theirs = store.notes.single().copy(content = "- [ ] buy bread\n- [ ] buy tomatoes")
            writeElsewhere(file, NoteFormat.serialize(theirs))
            val newer = store.newerOnDisk(note.id)
            assertEquals(theirs.content, newer?.content)
            assertEquals(theirs.content, store.notes.single().content)
            assertEquals("once read, it is known", null, store.newerOnDisk(note.id))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun aTickIsNotAppliedToTextItWasNotMadeFor() {
        val root = Files.createTempDirectory("sn-store").toFile()
        try {
            val store = NoteStore(LocalFolder(root))
            store.loadAll()
            val note = store.createNote("Errands", "- [ ] buy tomatoes")
            val file = File(root, store.notes.single().filePath!!)
            val theirs = store.notes.single().copy(content = "- [ ] buy bread\n- [ ] buy tomatoes")
            writeElsewhere(file, NoteFormat.serialize(theirs))

            assertFalse(store.toggleChecklistItem(note.id, 0))
            assertEquals(theirs.content, store.notes.single().content)
            assertTrue(file.readText().contains("- [ ] buy bread"))
            assertTrue(store.toggleChecklistItem(note.id, 1))
            assertTrue(file.readText().contains("- [ ] buy bread"))
            assertTrue(file.readText().contains("- [x] buy tomatoes"))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun aFileWhoseTimeOnlyMovedIsNotAChange() {
        val root = Files.createTempDirectory("sn-store").toFile()
        try {
            val store = NoteStore(LocalFolder(root))
            store.loadAll()
            val note = store.createNote("Errands", "buy tomatoes")
            val file = File(root, store.notes.single().filePath!!)
            file.setLastModified(file.lastModified() + 5000)
            assertEquals(null, store.newerOnDisk(note.id))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun aNoteWithoutAnIdStaysTheSameNoteWhenChangedElsewhere() {
        val root = Files.createTempDirectory("sn-store").toFile()
        try {
            val file = File(File(root, "Inbox").apply { mkdirs() }, "Plain.md")
            file.writeText("just text")
            val store = NoteStore(LocalFolder(root))
            store.loadAll()
            val id = store.notes.single().id

            writeElsewhere(file, "just text, and more")
            assertEquals(id, store.newerOnDisk(id)?.id)
            writeElsewhere(file, "just text, and more again")
            store.loadAll()
            assertEquals(id, store.notes.single().id)
            assertEquals("just text, and more again", store.notes.single().content)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun aPickedFolderTheAppMayNoLongerUseIsNeverSwappedForTheAppsOwn() {
        assertEquals(AppFolder.Source.OWN, AppFolder.source(null, mayReadAndWrite = false))
        assertEquals(AppFolder.Source.PICKED, AppFolder.source("content://tree/notes", mayReadAndWrite = true))
        assertEquals(AppFolder.Source.LOST, AppFolder.source("content://tree/notes", mayReadAndWrite = false))

        val store = NoteStore(LostFolder("Notes"))
        assertThrows(IOException::class.java) { store.loadAll() }
        assertFalse(store.save(Note(title = "Errands", content = "buy tomatoes")))
        assertTrue(store.notes.isEmpty())
    }

    @Test
    fun aDeletedNoteIsPutBackAsItWas() {
        val root = Files.createTempDirectory("sn-store").toFile()
        try {
            val store = NoteStore(LocalFolder(root))
            store.loadAll()
            store.createNote("Errands", "call the bank tomorrow", CategoryType.PROJECT, "Home")
            val note = store.notes.single()
            val file = File(root, note.filePath!!)
            val text = file.readText()

            assertTrue(store.delete(note))
            assertFalse(file.exists())
            assertTrue(store.restore(note))
            assertEquals(text, file.readText())
            assertEquals(listOf(note), store.notes)
            assertEquals(null, store.newerOnDisk(note.id))

            // Its old name was taken meanwhile: it comes back under another one
            assertTrue(store.delete(note))
            file.writeText("someone else's note")
            assertTrue(store.restore(note))
            assertEquals("someone else's note", file.readText())
            assertEquals(note.content, store.notes.single { it.id == note.id }.content)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun notesAreCopiedIntoAnotherFolderOnceAndAsTheyAre() {
        val root = Files.createTempDirectory("sn-store").toFile()
        try {
            val phone = NoteStore(LocalFolder(File(root, "phone")))
            phone.loadAll()
            phone.createNote("Errands", "call the bank tomorrow")
            phone.createNote("Plan", "paint the fence", CategoryType.PROJECT, "Home")
            phone.togglePin(phone.notes.first { it.title == "Plan" })

            val pickedDir = File(root, "picked")
            val picked = NoteStore(LocalFolder(pickedDir))
            picked.loadAll()
            // A different note that happens to have the same file name as one being copied
            val clash = File(pickedDir, phone.notes.first { it.title == "Errands" }.filePath!!)
            clash.parentFile!!.mkdirs()
            clash.writeText("someone else's errands")
            picked.loadAll()

            assertEquals(2, picked.copyIn(phone.notes))
            assertEquals("someone else's errands", clash.readText())
            for (note in phone.notes) {
                val copy = picked.notes.single { it.id == note.id }
                assertEquals(note.copy(filePath = copy.filePath), copy)
                assertEquals(File(root, "phone/" + note.filePath).readText(), File(pickedDir, copy.filePath!!).readText())
            }
            assertTrue(picked.notes.single { it.title == "Plan" }.filePath!!.startsWith("Projects/Home/"))

            assertEquals("copying again copies nothing", 0, picked.copyIn(phone.notes))
            assertEquals(3, NoteStore(LocalFolder(pickedDir)).also { it.loadAll() }.notes.size)
            assertEquals("the notes are still on the phone", 2, NoteStore(LocalFolder(File(root, "phone"))).also { it.loadAll() }.notes.size)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun readingInTheBackgroundChangesNothingInTheFolder() {
        val root = Files.createTempDirectory("sn-store").toFile()
        try {
            val area = File(root, "Areas/Home Office").apply { mkdirs() }
            val file = File(area, "desk.md")
            file.writeText(NoteFormat.serialize(Note(title = "Desk", content = "- [ ] order a lamp", categoryType = CategoryType.AREA, targetName = "Home Office")))
            val before = file.readText()

            val store = NoteStore(LocalFolder(root))
            store.loadAll(moveAreaNotes = false)
            assertEquals(before, file.readText())
            assertEquals(listOf("Areas"), root.list()!!.toList())
            assertEquals("its to-do is still found", 1, store.agendaItems().size)

            // The app itself moves it the next time it is open
            store.loadAll()
            assertTrue(!file.exists() && File(root, "Inbox").list()!!.size == 1)
        } finally {
            root.deleteRecursively()
        }
    }
}
