package com.scatterednotes.storage

import java.io.File
import java.io.IOException
import java.net.URLDecoder
import java.net.URLEncoder
import java.security.MessageDigest

/**
 * Keeps the text of each note being written, in the app's own storage, until the write has ended.
 *
 * A picked folder can only be written by emptying the file and filling it again. If the app is stopped in
 * between, or the folder's provider fails, the file is left empty or cut short. The text is put here first
 * and taken out after the write, so [NoteStore] can finish the write the next time it reads the folder.
 * One file per note path; a newer write of the same note replaces the older entry.
 */
class WriteJournal(private val dir: File) {
    /** [baseDigest] is the digest of the file as the store knew it before the write; null for a new file */
    data class Entry(val path: String, val text: String, val baseDigest: String?)

    private fun fileFor(path: String) = File(dir, digest(path).take(40) + ".pending")

    /** Records the write. It is on disk when this returns. Throws [IOException] when it cannot be kept. */
    fun begin(path: String, text: String, baseDigest: String?) {
        if (!dir.isDirectory && !dir.mkdirs()) throw IOException("Could not make ${dir.name}")
        val target = fileFor(path)
        val temp = File(dir, target.name + ".tmp")
        try {
            temp.outputStream().use { stream ->
                stream.write((URLEncoder.encode(path, "UTF-8") + "\n" + (baseDigest ?: "") + "\n" + text).toByteArray())
                stream.fd.sync()
            }
            if (!temp.renameTo(target)) throw IOException("Could not keep the write of $path")
        } finally {
            temp.delete()
        }
    }

    /** The write of [path] has ended, or is not wanted any more */
    fun done(path: String) {
        fileFor(path).delete()
    }

    /** The writes that have not ended, oldest first */
    fun entries(): List<Entry> =
        (dir.listFiles() ?: emptyArray()).filter { it.name.endsWith(".pending") }.sortedBy { it.lastModified() }.mapNotNull { file ->
            try {
                val parts = file.readText().split("\n", limit = 3)
                if (parts.size < 3) null else Entry(URLDecoder.decode(parts[0], "UTF-8"), parts[2], parts[1].ifEmpty { null })
            } catch (_: IOException) {
                null
            }
        }

    companion object {
        fun digest(text: String): String =
            MessageDigest.getInstance("SHA-256").digest(text.toByteArray()).joinToString("") { "%02x".format(it) }
    }
}
