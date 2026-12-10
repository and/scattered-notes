package com.scatterednotes.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.PushPin
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.activity.compose.BackHandler
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import kotlinx.coroutines.delay
import java.util.UUID

/**
 * Plain Markdown editing of one note. Changes are saved a moment after typing stops and when leaving.
 * With no [noteId] it writes a new note, which is only created once something is typed.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun EditorScreen(model: AppViewModel, state: NotesState, noteId: UUID?, onClose: () -> Unit) {
    // A new note gets its ID before it has a file, so a save started a moment ago is found by the next one
    val newId = rememberSaveable { UUID.randomUUID().toString() }
    val isNew = noteId == null
    val id = noteId ?: UUID.fromString(newId)
    val note = state.notes.firstOrNull { it.id == id }
    var draft by rememberSaveable(noteId, stateSaver = EditorDraft.Saver) { mutableStateOf(EditorDraft.start(isNew)) }
    var confirmingDelete by rememberSaveable { mutableStateOf(false) }
    // Set when the note is deleted here, so nothing typed is written back
    var discarded by androidx.compose.runtime.remember { mutableStateOf(false) }
    val focus = androidx.compose.runtime.remember { FocusRequester() }

    // A new note too long to be kept through the background, and not in the list of notes: start it again
    if (isNew && note == null && !draft.isLoaded) draft = EditorDraft.start(isNew = true)

    // Fill the fields when the note is first available, and again when a version saved on another
    // device arrives while nothing was typed here
    val followed = draft.following(note, state.revision)
    if (followed != draft) draft = followed

    // Saves only what was typed, so leaving a note never puts an older version back over one saved
    // on another device. An emptied note is not written: see `close`
    val save: (Boolean) -> Unit = save@{ leaving ->
        val current = draft
        val newTitle = current.title ?: return@save
        val newContent = current.content ?: return@save
        if (discarded) return@save
        if (current.isBlank) return@save
        if (!current.isEdited) return@save
        // One save at a time while the note is open; when leaving, what was typed since goes after it
        if (!leaving && (current.isSaving || current.saveFailed)) return@save
        draft = current.sending()
        model.saveText(id, newTitle, newContent, create = isNew) { result ->
            val mine = draft
            draft = when {
                result.note == null -> mine.failed()
                result.changedElsewhere -> {
                    // Changed on another device while something typed here was not saved: the newer version
                    // stays in the note and the typing is kept beside it, so neither is lost
                    if (mine.title != result.note.title || mine.content != result.note.content) {
                        model.keepCopy(id, mine.title.orEmpty(), mine.content.orEmpty())
                    }
                    mine.replaced(result.note, result.revision)
                }
                else -> mine.saved(result.note, result.revision)
            }
        }
    }
    val latestSave by rememberUpdatedState(save)

    LaunchedEffect(draft.title, draft.content, draft.isSaving) {
        delay(800)
        latestSave(false)
    }
    // Also runs when Android rebuilds the screen (the phone is turned, the window resized, the theme
    // changed), so it only saves. Nothing is ever deleted here
    DisposableEffect(noteId) { onDispose { latestSave(true) } }

    // Leaving the app (Home, another app, the screen turning off) saves at once: Android may stop an app in
    // the background at any moment, without a word, and typing from the last moment must not go with it
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_STOP) latestSave(true) }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }

    // A note emptied here is removed rather than kept as a blank file, but only when the person leaves it
    val close = {
        if (draft.isLoaded && draft.isBlank && !discarded) {
            discarded = true
            model.deleteEmptied(id)
        }
        onClose()
    }
    BackHandler(onBack = close)
    LaunchedEffect(noteId, note != null) {
        if (isNew || (note != null && note.content.isEmpty())) focus.requestFocus()
    }
    val problems = problemSnackbar(model)

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(note?.destinationDisplay ?: "") },
                navigationIcon = {
                    IconButton(onClick = close) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, contentDescription = "Back") }
                },
                actions = {
                    if (note != null) {
                        IconButton(onClick = { model.togglePin(note.id) }) {
                            Icon(
                                Icons.Outlined.PushPin,
                                contentDescription = if (note.isPinned) "Unpin" else "Pin",
                                tint = if (note.isPinned) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        IconButton(onClick = { confirmingDelete = true }) {
                            Icon(Icons.Outlined.Delete, contentDescription = "Delete Note")
                        }
                    }
                },
            )
        },
        snackbarHost = { SnackbarHost(problems) },
    ) { padding ->
        if (note == null && !isNew && !draft.isEdited) {
            Text(
                if (state.loaded) "This note was deleted, maybe on another device." else "",
                modifier = Modifier.padding(padding).padding(16.dp),
            )
            return@Scaffold
        }
        val colors = TextFieldDefaults.colors(
            focusedContainerColor = Color.Transparent,
            unfocusedContainerColor = Color.Transparent,
            focusedIndicatorColor = Color.Transparent,
            unfocusedIndicatorColor = Color.Transparent,
        )
        Column(Modifier.padding(padding).imePadding().fillMaxSize()) {
            if (draft.saveFailed) {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(start = 16.dp)) {
                    Text(
                        "Not saved yet. The notes folder couldn't be written.",
                        color = MaterialTheme.colorScheme.error,
                        style = MaterialTheme.typography.bodyMedium,
                        modifier = Modifier.weight(1f),
                    )
                    TextButton(onClick = {
                        draft = draft.copy(saveFailed = false)
                        latestSave(false)
                    }) { Text("Try Again") }
                }
            }
            TextField(
                value = draft.title ?: "",
                onValueChange = { draft = draft.typed(title = it) },
                placeholder = { Text("Title") },
                textStyle = MaterialTheme.typography.titleLarge,
                singleLine = true,
                colors = colors,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                modifier = Modifier.fillMaxWidth(),
            )
            TextField(
                value = draft.content ?: "",
                onValueChange = { draft = draft.typed(content = it) },
                placeholder = { Text("Write anything. \"call the bank tomorrow\" shows up on the Dashboard.") },
                textStyle = MaterialTheme.typography.bodyLarge.copy(fontFamily = FontFamily.Monospace),
                colors = colors,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                modifier = Modifier.fillMaxSize().focusRequester(focus),
            )
        }
    }

    if (confirmingDelete && note != null) {
        AlertDialog(
            onDismissRequest = { confirmingDelete = false },
            title = { Text("Delete this note?") },
            confirmButton = {
                TextButton(onClick = {
                    confirmingDelete = false
                    discarded = true
                    model.delete(note.id)
                    onClose()
                }) { Text("Delete") }
            },
            dismissButton = { TextButton(onClick = { confirmingDelete = false }) { Text("Cancel") } },
        )
    }
}

/**
 * Shows what [AppViewModel.notice] reports, such as a note that could not be saved, in a screen's snackbar.
 * One with something to do about it, such as Undo after a delete, stays longer.
 */
@Composable
fun problemSnackbar(model: AppViewModel): SnackbarHostState {
    val host = androidx.compose.runtime.remember { SnackbarHostState() }
    val notice by model.notice.collectAsState()
    LaunchedEffect(notice) {
        val current = notice ?: return@LaunchedEffect
        val result = host.showSnackbar(
            current.message, current.action,
            duration = if (current.action == null) SnackbarDuration.Short else SnackbarDuration.Long,
        )
        model.noticeShown()
        if (result == SnackbarResult.ActionPerformed) current.onAction()
    }
    return host
}
