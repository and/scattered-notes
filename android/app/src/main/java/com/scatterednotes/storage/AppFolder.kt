package com.scatterednotes.storage

import android.content.Context
import android.net.Uri
import java.io.File

/**
 * The notes folder the app uses: the folder picked in Settings, otherwise the app's own folder. Used by the
 * screens and by the morning notification, which reads the notes without the app open.
 *
 * A picked folder the app may no longer read and write is never swapped for the app's own folder without a
 * word: the notes would seem gone, and new ones would be written where no sync app looks. It is opened as a
 * folder that cannot be reached ([LostFolder]), with [Opened.problem] saying so, until it is picked again or
 * the app's own folder is chosen.
 */
object AppFolder {
    const val PREFS = "settings"
    const val KEY_TREE = "notesFolderTree"

    /**
     * The folder, the name to show for it (null for the app's own folder), where writes to it are kept
     * until they have ended (null for the app's own folder, which is written in one step), and what is
     * wrong with it, if anything
     */
    data class Opened(val folder: NoteFolder, val name: String?, val journal: WriteJournal?, val problem: String? = null)

    enum class Source { OWN, PICKED, LOST }

    /** Which folder to use, given whether one was picked and whether the app may still read and write it */
    fun source(pickedTree: String?, mayReadAndWrite: Boolean): Source = when {
        pickedTree == null -> Source.OWN
        mayReadAndWrite -> Source.PICKED
        else -> Source.LOST
    }

    /** "content://…/tree/primary%3ADocuments%2FNotes" is shown as "Notes" */
    fun displayName(lastPathSegment: String?): String =
        Uri.decode(lastPathSegment ?: "").substringAfterLast(':').substringAfterLast('/')

    /** The app's own folder, which only the app can see */
    fun own(context: Context): NoteFolder = LocalFolder(File(context.applicationContext.filesDir, "ScatteredNotes"))

    fun open(context: Context): Opened {
        val app = context.applicationContext
        val prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val tree = prefs.getString(KEY_TREE, null)?.let(Uri::parse)
        // The permission is gone if the user revoked it, the folder's app was removed, or the app's
        // settings were restored on another phone
        val granted = tree != null && app.contentResolver.persistedUriPermissions.any { it.uri == tree && it.isWritePermission }
        if (tree == null) return Opened(own(app), null, null)
        val name = displayName(tree.lastPathSegment)
        // One journal per picked folder, so a write left over for one is never finished in another
        val journal = WriteJournal(File(app.filesDir, "pending-writes/" + WriteJournal.digest(tree.toString()).take(16)))
        return when (source(tree.toString(), granted)) {
            Source.PICKED -> Opened(TreeFolder.root(app.contentResolver, tree), name, journal)
            else -> Opened(
                LostFolder(name), name, journal,
                "Scattered Notes may no longer use the notes folder \"$name\". Choose it again in Settings to see your notes.",
            )
        }
    }
}
