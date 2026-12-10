package com.scatterednotes.ui

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Notes
import androidx.compose.material.icons.outlined.Dashboard
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.scatterednotes.notify.MorningReminder
import com.scatterednotes.update.Updater
import java.util.UUID

class MainActivity : ComponentActivity() {
    private val model: AppViewModel by viewModels()
    /** Text shared from another app, shown in Quick Capture */
    private val sharedText = mutableStateOf<String?>(null)
    /** Goes up each time a tapped morning summary asks for the Dashboard */
    private val dashboardRequests = mutableStateOf(0)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (savedInstanceState == null) {
            // Opened again from Recents, Android hands over the intent of the first time; it was acted on then
            if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0) handle(intent)
        } else {
            // Android rebuilt the screen (the phone was turned, the theme changed) or brought the app back.
            // The intent that first opened it is still there and was acted on then: sharing the text again
            // would offer the same note twice, and "open the Dashboard" would close the note being written
            sharedText.value = savedInstanceState.getString(STATE_SHARED_TEXT)
        }
        model.updater.checkIfDue()
        // Sets the morning summary's alarm again, in case Android dropped it
        MorningReminder.schedule(this)
        setContent {
            AppTheme {
                ScatteredNotesApp(
                    model, sharedText.value, onSharedTextUsed = { sharedText.value = null },
                    dashboardRequests = dashboardRequests.value,
                )
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handle(intent)
    }

    /** Acts on what the app was opened for: text shared from another app, or a tapped morning summary */
    private fun handle(intent: Intent) {
        if (intent.opensDashboard()) dashboardRequests.value++
        // Something else arriving meanwhile does not take away shared text still waiting in Quick Capture
        intent.sharedText()?.let { sharedText.value = it }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        // Shared text still open in Quick Capture comes back with the rebuilt screen
        outState.putString(STATE_SHARED_TEXT, sharedText.value)
    }

    private fun Intent.opensDashboard() = getBooleanExtra(MorningReminder.EXTRA_OPEN_DASHBOARD, false)

    private companion object {
        const val STATE_SHARED_TEXT = "sharedText"
    }

    private fun Intent.sharedText(): String? =
        if (action == Intent.ACTION_SEND) getStringExtra(Intent.EXTRA_TEXT)?.takeIf { it.isNotBlank() } else null
}

@Composable
private fun AppTheme(content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    val context = LocalContext.current
    val colors = when {
        android.os.Build.VERSION.SDK_INT >= 31 -> if (dark) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
        dark -> darkColorScheme(primary = Color(0xFFB4A8FF))
        else -> lightColorScheme(primary = Color(0xFF4B3DB8))
    }
    MaterialTheme(colorScheme = colors, content = content)
}

private enum class Tab(val title: String) { DASHBOARD("Dashboard"), NOTES("Notes"), SETTINGS("Settings") }

/** Stands for the editor of a note not yet created, in place of a note ID */
private const val NEW_NOTE = "new"

@Composable
fun ScatteredNotesApp(model: AppViewModel, sharedText: String?, onSharedTextUsed: () -> Unit, dashboardRequests: Int = 0) {
    val state by model.state.collectAsState()
    val folderName by model.folderName.collectAsState()
    var tab by rememberSaveable { mutableStateOf(Tab.DASHBOARD) }
    var openNote by rememberSaveable { mutableStateOf<String?>(null) }
    var capturing by rememberSaveable { mutableStateOf(false) }

    // A tapped morning summary shows the Dashboard
    LaunchedEffect(dashboardRequests) {
        if (dashboardRequests > 0) {
            openNote = null
            tab = Tab.DASHBOARD
        }
    }

    // No folder watcher on Android: pick up edits made on other devices whenever the app comes back
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        var first = true
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) {
                if (!first) model.reload()
                first = false
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }

    if (openNote != null) {
        // A new note has no ID until something is typed in it
        EditorScreen(model, state, openNote.takeIf { it != NEW_NOTE }?.let(UUID::fromString), onClose = { openNote = null })
        return
    }

    val open: (UUID) -> Unit = { openNote = it.toString() }
    val problems = problemSnackbar(model)
    Scaffold(
        snackbarHost = { SnackbarHost(problems) },
        bottomBar = {
            NavigationBar {
                Tab.entries.forEach { item ->
                    NavigationBarItem(
                        selected = tab == item,
                        onClick = { tab = item },
                        icon = {
                            Icon(
                                when (item) {
                                    Tab.DASHBOARD -> Icons.Outlined.Dashboard
                                    Tab.NOTES -> Icons.AutoMirrored.Outlined.Notes
                                    Tab.SETTINGS -> Icons.Outlined.Settings
                                },
                                contentDescription = null,
                            )
                        },
                        label = { Text(item.title) },
                    )
                }
            }
        },
    ) { padding ->
        Column(Modifier.padding(padding)) {
            state.folderProblem?.let { problem ->
                FolderProblem(problem, onOpenSettings = if (tab == Tab.SETTINGS) null else ({ tab = Tab.SETTINGS }))
            }
            when (tab) {
                Tab.DASHBOARD -> DashboardScreen(model, state, onOpenNote = open, onCapture = { capturing = true })
                Tab.NOTES -> NotesScreen(model, state, onOpenNote = open, onNewNote = { openNote = NEW_NOTE })
                Tab.SETTINGS -> SettingsScreen(model, folderName)
            }
        }
    }

    UpdateDialog(model.updater)

    if (capturing || sharedText != null) {
        CaptureSheet(
            model = model,
            state = state,
            initialText = sharedText ?: "",
            onDismiss = {
                capturing = false
                onSharedTextUsed()
            },
        )
    }
}

/** Says that the notes folder cannot be read, above every tab, with the way to Settings where another is chosen. */
@Composable
private fun FolderProblem(problem: String, onOpenSettings: (() -> Unit)?) {
    Surface(color = MaterialTheme.colorScheme.errorContainer, modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(horizontal = 16.dp, vertical = 12.dp)) {
            Text(problem, color = MaterialTheme.colorScheme.onErrorContainer, style = MaterialTheme.typography.bodyMedium)
            if (onOpenSettings != null) TextButton(onClick = onOpenSettings) { Text("Open Settings") }
        }
    }
}

/** Offers a newer GitHub release, with what changed, like the desktop apps' update window. */
@Composable
private fun UpdateDialog(updater: Updater) {
    val state by updater.state.collectAsState()
    val available = state as? Updater.State.Available ?: return
    val release = available.release
    AlertDialog(
        onDismissRequest = updater::remindLater,
        title = { Text("Scattered Notes ${release.tag.removePrefix("v")} is available") },
        text = { Text(release.notes.ifBlank { "A new version is out." }, modifier = Modifier.verticalScroll(rememberScrollState())) },
        confirmButton = { TextButton(onClick = { updater.install(release) }) { Text("Install") } },
        dismissButton = {
            TextButton(onClick = { updater.skip(release) }) { Text("Skip This Version") }
            TextButton(onClick = updater::remindLater) { Text("Later") }
        },
    )
}
