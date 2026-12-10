package com.scatterednotes.storage

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.time.Instant

class TreeFolderTests {
    /** A provider kept in memory that counts how often folders are listed, the slow call of a real one */
    private class Fake : Documents {
        class Entry(var name: String, val parent: String, val isFolder: Boolean, var text: String = "", var modified: Long = 1000)
        val entries = LinkedHashMap<String, Entry>()
        var lists = 0
        var next = 1

        fun add(parent: String, name: String, text: String? = null): String {
            val id = "doc${next++}"
            entries[id] = Entry(name, parent, isFolder = text == null, text = text ?: "")
            return id
        }

        private fun doc(id: String, e: Entry) = Doc(id, e.name, e.isFolder, Instant.ofEpochMilli(e.modified), e.text.length.toLong())

        override fun list(parentId: String): List<Doc> {
            lists++
            if (parentId != "root" && parentId !in entries) throw IOException("gone")
            return entries.filter { it.value.parent == parentId }.map { doc(it.key, it.value) }
        }
        override fun stat(id: String): Doc? = entries[id]?.let { doc(id, it) }
        override fun read(id: String): String = entries[id]?.text ?: throw IOException("gone")
        override fun write(id: String, text: String) {
            val entry = entries[id] ?: throw IOException("gone")
            entry.text = text
            entry.modified += 1000
        }
        override fun create(parentId: String, name: String, folder: Boolean): String = add(parentId, name, if (folder) null else "")
        override fun delete(id: String): Boolean = entries.remove(id) != null
    }

    private fun tree(fake: Fake) = TreeFolder(fake, mutableMapOf(), "root", "Notes")

    @Test
    fun readingAFolderListsItOnceHoweverManyNotesItHolds() {
        val fake = Fake()
        val inbox = fake.add("root", "Inbox")
        repeat(200) { fake.add(inbox, "note$it.md", "text $it") }

        val store = NoteStore(tree(fake))
        store.loadAll()
        assertEquals(200, store.notes.size)
        // The root for Inbox, for Projects and for Areas at most, and Inbox itself: not once per note
        assertTrue("listed ${fake.lists} times", fake.lists <= 5)
    }

    @Test
    fun savingAnOpenNoteAgainListsNothing() {
        val fake = Fake()
        val store = NoteStore(tree(fake))
        store.loadAll()
        val note = store.createNote("Errands", "buy tomatoes")
        fake.lists = 0
        assertNull(store.newerOnDisk(note.id))
        assertTrue(store.save(store.notes.single().copy(content = "buy tomatoes and basil")))
        assertEquals(0, fake.lists)
        assertTrue(fake.entries.values.single { !it.isFolder }.text.endsWith("buy tomatoes and basil"))
    }

    @Test
    fun aFileIsReachedByNameAfterOneListing() {
        val fake = Fake()
        fake.add("root", "a.md", "one")
        fake.add("root", "b.md", "two")
        val folder = tree(fake)
        assertEquals(listOf("a.md", "b.md"), folder.files().map { it.name })
        assertEquals("one", folder.read("a.md"))
        assertEquals("two", folder.read("b.md"))
        assertEquals(3L, folder.file("a.md")?.size)
        folder.write("a.md", "one more")
        assertEquals(8L, folder.file("a.md")?.size)
        assertEquals(1, fake.lists)
    }

    @Test
    fun aFileMadeElsewhereSinceTheListingIsFound() {
        val fake = Fake()
        val folder = tree(fake)
        assertTrue(folder.files().isEmpty())
        fake.add("root", "new.md", "from the computer")
        assertEquals("from the computer", folder.read("new.md"))
        // Writing to it must not make a second file of the same name
        folder.write("new.md", "changed here")
        assertEquals(1, fake.entries.size)
    }

    @Test
    fun aFolderMadeElsewhereSinceTheListingIsUsedNotMadeAgain() {
        val fake = Fake()
        val folder = tree(fake)
        assertNull(folder.folder("Inbox", create = false))
        val theirs = fake.add("root", "Inbox")
        folder.folder("Inbox", create = true)!!.write("a.md", "text")
        assertEquals(1, fake.entries.values.count { it.isFolder })
        assertEquals(theirs, fake.entries.values.single { !it.isFolder }.parent)
    }

    @Test
    fun aFileReplacedElsewhereUnderANewIdIsStillReadAndWritten() {
        val fake = Fake()
        val old = fake.add("root", "a.md", "old")
        val folder = tree(fake)
        folder.files()
        // A sync app deletes the file and makes it again
        fake.entries.remove(old)
        fake.add("root", "a.md", "new from the computer")
        assertEquals("new from the computer", folder.read("a.md"))

        fake.entries.clear()
        val again = fake.add("root", "a.md", "again")
        folder.write("a.md", "written here")
        assertEquals("written here", fake.entries[again]?.text)
        assertEquals(1, fake.entries.size)
    }

    @Test
    fun aFileDeletedElsewhereIsGone() {
        val fake = Fake()
        val id = fake.add("root", "a.md", "text")
        val folder = tree(fake)
        folder.files()
        fake.entries.remove(id)
        assertNull(folder.read("a.md"))
        assertNull(folder.file("a.md"))
        assertFalse(folder.delete("a.md"))
        // Saving it again makes the file again
        folder.write("a.md", "back")
        assertEquals("back", folder.read("a.md"))
    }

    @Test
    fun aFolderThatCannotBeListedIsAnError() {
        val fake = Fake()
        val inbox = fake.add("root", "Inbox")
        val folder = tree(fake).folder("Inbox", create = false)!!
        fake.entries.remove(inbox)
        try {
            folder.files()
            throw AssertionError("listing a folder that is gone must fail")
        } catch (_: IOException) {
        }
    }
}
