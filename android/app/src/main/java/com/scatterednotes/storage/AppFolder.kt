package com.scatterednotes.storage

import android.content.Context
import android.net.Uri
import java.io.File

/**
 * The notes folder the app uses: the folder picked in Settings while the app may still read and write it,
 * otherwise the app's own folder. Used by the screens and by the morning notification, which reads the
 * notes without the app open.
 */
object AppFolder {
    const val PREFS = "settings"
    const val KEY_TREE = "notesFolderTree"

    /**
     * The folder, the name to show for it (null for the app's own folder), and where writes to it are kept
     * until they have ended (null for the app's own folder, which is written in one step)
     */
    data class Opened(val folder: NoteFolder, val name: String?, val journal: WriteJournal?)

    fun open(context: Context): Opened {
        val app = context.applicationContext
        val prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val tree = prefs.getString(KEY_TREE, null)?.let(Uri::parse)?.takeIf { uri ->
            // The permission is gone if the user revoked it or the folder's app was removed
            app.contentResolver.persistedUriPermissions.any { it.uri == uri && it.isWritePermission }
        }
        return if (tree != null) {
            val name = Uri.decode(tree.lastPathSegment ?: "").substringAfterLast(':').substringAfterLast('/')
            // One journal per picked folder, so a write left over for one is never finished in another
            val journal = WriteJournal(File(app.filesDir, "pending-writes/" + WriteJournal.digest(tree.toString()).take(16)))
            Opened(TreeFolder.root(app.contentResolver, tree), name, journal)
        } else {
            Opened(LocalFolder(File(app.filesDir, "ScatteredNotes")), null, null)
        }
    }
}
