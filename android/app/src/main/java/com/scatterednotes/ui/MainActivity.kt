package com.scatterednotes.ui

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.foundation.isSystemInDarkTheme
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
        sharedText.value = intent.sharedText()
        if (intent.opensDashboard()) dashboardRequests.value++
        if (intent.action == Updater.ACTION_INSTALL_STATUS) model.updater.onInstallStatus(intent)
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
        if (intent.action == Updater.ACTION_INSTALL_STATUS) {
            model.updater.onInstallStatus(intent)
            return
        }
        if (intent.opensDashboard()) dashboardRequests.value++
        sharedText.value = intent.sharedText()
    }

    private fun Intent.opensDashboard() = getBooleanExtra(MorningReminder.EXTRA_OPEN_DASHBOARD, false)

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
        BackHandler { openNote = null }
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
        val modifier = Modifier.padding(padding)
        when (tab) {
            Tab.DASHBOARD -> DashboardScreen(model, state, onOpenNote = open, onCapture = { capturing = true }, modifier = modifier)
            Tab.NOTES -> NotesScreen(model, state, onOpenNote = open, onNewNote = { openNote = NEW_NOTE }, modifier = modifier)
            Tab.SETTINGS -> SettingsScreen(model, folderName, modifier = modifier)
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
