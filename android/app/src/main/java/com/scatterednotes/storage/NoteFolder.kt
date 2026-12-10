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

/** A folder reached through the Storage Access Framework, identified by its document ID within a granted tree. */
class TreeFolder(
    private val resolver: ContentResolver,
    private val treeUri: Uri,
    private val documentId: String,
    override val name: String,
) : NoteFolder {
    private data class Child(val id: String, val name: String, val isFolder: Boolean, val modified: Instant?, val size: Long)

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

    private fun children(): List<Child> = provider("list $name") {
        val uri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, documentId)
        val columns = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
            DocumentsContract.Document.COLUMN_SIZE,
        )
        val result = mutableListOf<Child>()
        // No cursor means the provider could not list the folder, which is not the same as an empty one
        val rows = resolver.query(uri, columns, null, null, null) ?: throw IOException("Could not list $name")
        rows.use { cursor ->
            while (cursor.moveToNext()) {
                val name = cursor.getString(1) ?: ""
                if (name.isEmpty()) continue
                result.add(
                    Child(
                        id = cursor.getString(0),
                        name = name,
                        isFolder = cursor.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR,
                        modified = if (cursor.isNull(3)) null else Instant.ofEpochMilli(cursor.getLong(3)),
                        size = if (cursor.isNull(4)) -1 else cursor.getLong(4),
                    )
                )
            }
        }
        result
    }

    private fun child(name: String) = children().firstOrNull { it.name == name }

    private fun uriOf(id: String) = DocumentsContract.buildDocumentUriUsingTree(treeUri, id)

    override fun folders(): List<NoteFolder> =
        children().filter { it.isFolder && !it.name.startsWith(".") }.map { TreeFolder(resolver, treeUri, it.id, it.name) }

    override fun files(): List<FileEntry> =
        children().filter { !it.isFolder }.map { FileEntry(it.name, it.modified, it.size) }

    override fun folder(name: String, create: Boolean): NoteFolder? {
        child(name)?.let { return if (it.isFolder) TreeFolder(resolver, treeUri, it.id, it.name) else null }
        if (!create) return null
        val created = provider("make $name") {
            DocumentsContract.createDocument(resolver, uriOf(documentId), DocumentsContract.Document.MIME_TYPE_DIR, name)
        } ?: throw IOException("Could not make $name")
        return TreeFolder(resolver, treeUri, DocumentsContract.getDocumentId(created), name)
    }

    override fun read(name: String): String? = try {
        child(name)?.let { file ->
            provider("read $name") { resolver.openInputStream(uriOf(file.id))?.use { it.readBytes().decodeToString() } }
        }
    } catch (_: IOException) {
        null
    }

    override fun write(name: String, text: String) {
        provider("write $name") {
            val uri = child(name)?.let { uriOf(it.id) }
                // octet-stream keeps the name exactly as given; a text type could make the provider add an extension
                ?: DocumentsContract.createDocument(resolver, uriOf(documentId), "application/octet-stream", name)
                ?: throw IOException("Could not create $name")
            // "wt" truncates, so a shorter note leaves no tail of the old one
            resolver.openOutputStream(uri, "wt")?.use { it.write(text.toByteArray()) } ?: throw IOException("Could not open $name")
        }
    }

    override fun delete(name: String): Boolean = try {
        child(name)?.let { file -> provider("delete $name") { DocumentsContract.deleteDocument(resolver, uriOf(file.id)) } } ?: false
    } catch (_: IOException) {
        false
    }

    companion object {
        fun root(resolver: ContentResolver, treeUri: Uri): TreeFolder =
            TreeFolder(resolver, treeUri, DocumentsContract.getTreeDocumentId(treeUri), "Notes")
    }
}
