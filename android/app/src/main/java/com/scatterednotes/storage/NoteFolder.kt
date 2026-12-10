package com.scatterednotes.storage

import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract
import java.io.File
import java.io.IOException
import java.time.Instant

/** A file in a [NoteFolder], with what the store needs to know about it without reading it. */
data class FileEntry(val name: String, val modified: Instant?, val size: Long)

/**
 * A folder of the notes tree. Notes live either in the app's own storage ([LocalFolder]) or in a folder the
 * user picked with the system picker ([TreeFolder]), such as one a sync app keeps in step with the Mac.
 */
interface NoteFolder {
    val name: String
    /** Whether [write] leaves the old file or the new one when it is cut off, never an empty or half one */
    val writesAtomically: Boolean get() = false
    /** The folders and files here. Both throw [IOException] when the folder cannot be listed, e.g. it is gone. */
    fun folders(): List<NoteFolder>
    fun files(): List<FileEntry>
    /** The file of that name as it is now, or null when there is none. Throws [IOException] like [files]. */
    fun file(name: String): FileEntry? = files().firstOrNull { it.name == name }
    /** The folder of that name, made when [create] is set; null when there is none. Throws [IOException] when it cannot be reached or made. */
    fun folder(name: String, create: Boolean): NoteFolder?
    /** The file's text, or null when it cannot be read */
    fun read(name: String): String?
    /** Replaces or creates the file. Throws [IOException] when it cannot be written. */
    fun write(name: String, text: String)
    fun delete(name: String): Boolean
}

class LocalFolder(private val dir: File) : NoteFolder {
    override val name: String get() = dir.name
    override val writesAtomically: Boolean get() = true

    override fun folders(): List<NoteFolder> =
        dir.listFiles()?.filter { it.isDirectory && !it.name.startsWith(".") }?.map { LocalFolder(it) } ?: emptyList()

    override fun files(): List<FileEntry> =
        dir.listFiles()?.filter { it.isFile }?.map { FileEntry(it.name, Instant.ofEpochMilli(it.lastModified()), it.length()) }
            ?: emptyList()

    override fun file(name: String): FileEntry? =
        File(dir, name).takeIf { it.isFile }?.let { FileEntry(it.name, Instant.ofEpochMilli(it.lastModified()), it.length()) }

    override fun folder(name: String, create: Boolean): NoteFolder? {
        val child = File(dir, name)
        if (!child.isDirectory && !(create && child.mkdirs())) return null
        return LocalFolder(child)
    }

    override fun read(name: String): String? = try {
        File(dir, name).readText()
    } catch (_: IOException) {
        null
    }

    /** Writes to a temporary file first, so a crash leaves the old note or the new one, never half of one. */
    override fun write(name: String, text: String) {
        dir.mkdirs()
        val temp = File(dir, ".$name.${System.nanoTime()}.tmp")
        try {
            temp.outputStream().use { stream ->
                stream.write(text.toByteArray())
                stream.fd.sync()
            }
            if (!temp.renameTo(File(dir, name))) throw IOException("Could not replace $name")
        } finally {
            temp.delete()
        }
    }

    override fun delete(name: String): Boolean = File(dir, name).delete()
}

/** A picked folder the app may no longer use. Nothing can be read from it or written to it. */
class LostFolder(override val name: String) : NoteFolder {
    private fun lost(): Nothing = throw IOException("No permission for $name")
    override fun folders(): List<NoteFolder> = lost()
    override fun files(): List<FileEntry> = lost()
    override fun folder(name: String, create: Boolean): NoteFolder? = lost()
    override fun read(name: String): String? = null
    override fun write(name: String, text: String) = lost()
    override fun delete(name: String): Boolean = false
}

/** A file or folder as its provider lists it; [modified] is null and [size] -1 when the provider does not say. */
data class Doc(val id: String, val name: String, val isFolder: Boolean, val modified: Instant?, val size: Long)

/**
 * The calls a [TreeFolder] makes to the provider of a picked folder. Each is one round trip to another app,
 * far slower than a call to the file system. All throw [IOException] when the provider fails, unless said.
 */
interface Documents {
    /** Everything in the folder. An error when it cannot be listed, never an empty list. */
    fun list(parentId: String): List<Doc>
    /** One file or folder as it is now; null when it is gone or the provider cannot say */
    fun stat(id: String): Doc?
    fun read(id: String): String
    /** Empties the file and fills it with [text] */
    fun write(id: String, text: String)
    /** Makes a file or folder named [name] and returns its ID */
    fun create(parentId: String, name: String, folder: Boolean): String
    /** false when it could not be deleted; does not throw */
    fun delete(id: String): Boolean
}

/**
 * A folder reached through the Storage Access Framework, identified by its document ID within a granted tree.
 *
 * A provider has no "the file named X in this folder": the only way from a name to a file is to list the whole
 * folder. So each listing is remembered in [listings], shared by every folder of the tree, and reading, writing
 * or deleting a file goes straight to its ID. Without that, reading a folder of n notes listed it n times.
 * [folders] and [files] always list afresh; a name that is not in the remembered listing, or an ID the provider
 * no longer knows, makes the folder be listed again before anything is concluded or created.
 * Like [NoteStore], use it from one thread at a time.
 */
class TreeFolder(
    private val docs: Documents,
    private val listings: MutableMap<String, MutableMap<String, Doc>>,
    private val documentId: String,
    override val name: String,
) : NoteFolder {
    private fun list(): MutableMap<String, Doc> {
        val byName = LinkedHashMap<String, Doc>()
        // Two files can show the same name in some providers; the first one listed is the one used
        for (doc in docs.list(documentId)) if (doc.name.isNotEmpty()) byName.putIfAbsent(doc.name, doc)
        listings[documentId] = byName
        return byName
    }

    private fun child(name: String): Doc? = listings[documentId]?.get(name) ?: list()[name]

    private fun remember(doc: Doc) {
        listings.getOrPut(documentId) { LinkedHashMap() }[doc.name] = doc
    }

    private fun sub(doc: Doc) = TreeFolder(docs, listings, doc.id, doc.name)

    override fun folders(): List<NoteFolder> = list().values.filter { it.isFolder && !it.name.startsWith(".") }.map { sub(it) }

    override fun files(): List<FileEntry> = list().values.filter { !it.isFolder }.map { FileEntry(it.name, it.modified, it.size) }

    override fun file(name: String): FileEntry? {
        val known = child(name) ?: return null
        val now = try { docs.stat(known.id) } catch (_: IOException) { null }
            // Gone, or moved to another ID: the listing says which
            ?: list()[name]
            ?: return null
        if (now.isFolder) return null
        remember(now.copy(name = name))
        return FileEntry(name, now.modified, now.size)
    }

    override fun folder(name: String, create: Boolean): NoteFolder? {
        child(name)?.let { return if (it.isFolder) sub(it) else null }
        if (!create) return null
        val made = Doc(docs.create(documentId, name, folder = true), name, isFolder = true, modified = null, size = -1)
        remember(made)
        return sub(made)
    }

    override fun read(name: String): String? = try {
        child(name)?.let { known ->
            try {
                docs.read(known.id)
            } catch (e: IOException) {
                // The ID may be an old one: a sync app replaced the file. The listing has the new one
                val now = list()[name]
                if (now == null || now.id == known.id) throw e
                docs.read(now.id)
            }
        }
    } catch (_: IOException) {
        null
    }

    override fun write(name: String, text: String) {
        val known = child(name)
        if (known != null) {
            try {
                return docs.write(known.id, text)
            } catch (e: IOException) {
                val now = list()[name]
                if (now != null && now.id == known.id) throw e
                if (now != null) return docs.write(now.id, text)
                // Gone meanwhile: made again below
            }
        }
        val made = Doc(docs.create(documentId, name, folder = false), name, isFolder = false, modified = null, size = -1)
        remember(made)
        docs.write(made.id, text)
    }

    override fun delete(name: String): Boolean = try {
        child(name)?.let { known ->
            docs.delete(known.id).also { deleted -> if (deleted) listings[documentId]?.remove(name) }
        } ?: false
    } catch (_: IOException) {
        false
    }

    companion object {
        fun root(resolver: ContentResolver, treeUri: Uri): TreeFolder =
            TreeFolder(ProviderDocuments(resolver, treeUri), mutableMapOf(), DocumentsContract.getTreeDocumentId(treeUri), "Notes")
    }
}

/** [Documents] of a folder picked with Android's folder picker. */
class ProviderDocuments(private val resolver: ContentResolver, private val treeUri: Uri) : Documents {
    private val columns = arrayOf(
        DocumentsContract.Document.COLUMN_DOCUMENT_ID,
        DocumentsContract.Document.COLUMN_DISPLAY_NAME,
        DocumentsContract.Document.COLUMN_MIME_TYPE,
        DocumentsContract.Document.COLUMN_LAST_MODIFIED,
        DocumentsContract.Document.COLUMN_SIZE,
    )

    /**
     * Runs a call to the folder's provider. A provider that lost the folder, or the permission for it,
     * answers with all kinds of exceptions; they all mean the folder cannot be used right now.
     */
    private fun <T> provider(what: String, call: () -> T): T = try {
        call()
    } catch (e: IOException) {
        throw e
    } catch (e: RuntimeException) {
        throw IOException("Could not $what", e)
    }

    private fun uriOf(id: String) = DocumentsContract.buildDocumentUriUsingTree(treeUri, id)

    private fun rows(uri: Uri): List<Doc>? = resolver.query(uri, columns, null, null, null)?.use { cursor ->
        val result = mutableListOf<Doc>()
        while (cursor.moveToNext()) {
            result.add(
                Doc(
                    id = cursor.getString(0),
                    name = cursor.getString(1) ?: "",
                    isFolder = cursor.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR,
                    modified = if (cursor.isNull(3)) null else Instant.ofEpochMilli(cursor.getLong(3)),
                    size = if (cursor.isNull(4)) -1 else cursor.getLong(4),
                )
            )
        }
        result
    }

    override fun list(parentId: String): List<Doc> = provider("list the folder") {
        // No cursor means the provider could not list the folder, which is not the same as an empty one
        rows(DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentId)) ?: throw IOException("Could not list the folder")
    }

    override fun stat(id: String): Doc? = provider("look at the file") { rows(uriOf(id))?.firstOrNull() }

    override fun read(id: String): String = provider("read the file") {
        resolver.openInputStream(uriOf(id))?.use { it.readBytes().decodeToString() } ?: throw IOException("Could not open the file")
    }

    override fun write(id: String, text: String) = provider("write the file") {
        // "wt" truncates, so a shorter note leaves no tail of the old one
        resolver.openOutputStream(uriOf(id), "wt")?.use { it.write(text.toByteArray()) } ?: throw IOException("Could not open the file")
    }

    override fun create(parentId: String, name: String, folder: Boolean): String = provider("make $name") {
        // octet-stream keeps a file's name exactly as given; a text type could make the provider add an extension
        val type = if (folder) DocumentsContract.Document.MIME_TYPE_DIR else "application/octet-stream"
        val made = DocumentsContract.createDocument(resolver, uriOf(parentId), type, name) ?: throw IOException("Could not make $name")
        DocumentsContract.getDocumentId(made)
    }

    override fun delete(id: String): Boolean = try {
        provider("delete the file") { DocumentsContract.deleteDocument(resolver, uriOf(id)) }
    } catch (_: IOException) {
        false
    }
}
