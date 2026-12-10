package com.scatterednotes.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.Event
import androidx.compose.material3.Card
import androidx.compose.material3.Checkbox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.ui.semantics.Role
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import com.scatterednotes.core.AgendaItem
import com.scatterednotes.core.Dashboard
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import kotlinx.coroutines.delay
import java.time.LocalDate
import java.time.LocalDateTime
import java.util.UUID

/** Overdue, today, the next 14 days and open to-dos from every note, as on the Mac and Windows Dashboard. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DashboardScreen(
    model: AppViewModel,
    state: NotesState,
    onOpenNote: (UUID) -> Unit,
    onCapture: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val today = rememberToday(onNewDay = model::reload)
    val dashboard = remember(state.notes, state.agenda, today) { Dashboard.build(state.notes, state.agenda, today) }
    // Everything ticked earlier starts folded away
    var completedExpanded by rememberSaveable { mutableStateOf(false) }

    Box(modifier.fillMaxSize()) {
        val refreshing by model.refreshing.collectAsState()
        PullToRefreshBox(isRefreshing = refreshing, onRefresh = model::refresh) {
            LazyColumn(contentPadding = PaddingValues(16.dp, 16.dp, 16.dp, 96.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                item {
                    Text("Dashboard", style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.Bold)
                }
                // A large folder takes a while to read the first time; an empty page would look like no notes
                if (!state.loaded) item { LinearProgressIndicator(Modifier.fillMaxWidth().padding(vertical = 24.dp)) }
                if (!dashboard.isEmpty) item { Counters(dashboard) }
                if (state.loaded && dashboard.isEmpty) {
                    item {
                        Text(
                            "Nothing planned. Write a to-do or a day in any note and it shows up here.",
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(vertical = 24.dp),
                        )
                    }
                }
                section("Overdue", dashboard.overdue, dashboard, model, onOpenNote, showDate = true)
                items(dashboard.earlierRepeats, key = { "earlier-${it.id}" }) { earlier ->
                    Text(
                        "${earlier.count} earlier days of \"${earlier.text}\"",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { onOpenNote(earlier.note.id) }
                            .padding(horizontal = 4.dp, vertical = 12.dp),
                    )
                }
                section("Today", dashboard.dueToday, dashboard, model, onOpenNote)
                dashboard.upcoming.forEach { (day, items) ->
                    section(Dashboard.dayLabel(day, today), items, dashboard, model, onOpenNote)
                }
                dashboard.undatedTodos.forEach { (note, items) ->
                    section(note.displayTitle, items, dashboard, model, onOpenNote, showNote = false)
                }
                if (dashboard.completed.isNotEmpty()) {
                    item(key = "completed-header") {
                        Text(
                            (if (completedExpanded) "▾ " else "▸ ") + "Completed (${dashboard.completed.size})",
                            style = MaterialTheme.typography.titleSmall,
                            color = MaterialTheme.colorScheme.primary,
                            // Tall enough for a finger: 48dp
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable(role = Role.Button) { completedExpanded = !completedExpanded }
                                .semantics { stateDescription = if (completedExpanded) "expanded" else "collapsed" }
                                .heightIn(min = 48.dp)
                                .wrapContentHeight(Alignment.CenterVertically)
                                .padding(start = 4.dp),
                        )
                    }
                    if (completedExpanded) {
                        items(dashboard.completed, key = { "completed-${it.id}" }) { item ->
                            val caption = listOfNotNull(
                                item.doneOn?.let { Dashboard.dayLabel(it, dashboard.today) } ?: "Earlier",
                                item.recurrence?.let { "Repeats $it" },
                                dashboard.notesById[item.noteId]?.displayTitle,
                            ).joinToString(" · ")
                            AgendaRow(item, caption, onToggle = { model.toggle(item) }, onOpen = { onOpenNote(item.noteId) })
                        }
                    }
                }
            }
        }
        FloatingActionButton(onClick = onCapture, modifier = Modifier.align(Alignment.BottomEnd).padding(16.dp)) {
            Icon(Icons.Outlined.Edit, contentDescription = "Quick Capture")
        }
    }
}

/**
 * Today's date, kept right while the screen is open: it is looked at again at midnight and whenever the app
 * comes back to the front, since the phone may have slept through midnight. [onNewDay] runs when the day has
 * changed, so the notes are read again: a repeating to-do has a new item each day.
 */
@Composable
private fun rememberToday(onNewDay: () -> Unit): LocalDate {
    var today by remember { mutableStateOf(LocalDate.now()) }
    val newDay by rememberUpdatedState(onNewDay)
    fun look() {
        val now = LocalDate.now()
        if (now != today) {
            today = now
            newDay()
        }
    }
    LaunchedEffect(Unit) {
        while (true) {
            delay(Dashboard.millisUntilNextDay(LocalDateTime.now()))
            look()
        }
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_RESUME) look() }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    return today
}

private fun LazyListScope.section(
    title: String,
    items: List<AgendaItem>,
    dashboard: Dashboard,
    model: AppViewModel,
    onOpenNote: (UUID) -> Unit,
    showDate: Boolean = false,
    showNote: Boolean = true,
) {
    if (items.isEmpty()) return
    item(key = "header-$title-${items.first().id}") {
        Text(
            title,
            style = MaterialTheme.typography.titleSmall,
            color = MaterialTheme.colorScheme.primary,
            modifier = Modifier.padding(top = 12.dp, start = 4.dp),
        )
    }
    items(items, key = { "$title-${it.id}" }) { item ->
        val note = dashboard.notesById[item.noteId]
        val caption = listOfNotNull(
            if (showDate) item.date?.let { Dashboard.dayLabel(it, dashboard.today) } else null,
            item.recurrence?.let { "Repeats $it" },
            if (showNote) note?.displayTitle else null,
        ).joinToString(" · ")
        AgendaRow(item, caption, onToggle = { model.toggle(item) }, onOpen = { onOpenNote(item.noteId) })
    }
}

@Composable
private fun AgendaRow(item: AgendaItem, caption: String, onToggle: () -> Unit, onOpen: () -> Unit) {
    Card(modifier = Modifier.fillMaxWidth().clickable(onClick = onOpen)) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(end = 16.dp, top = 4.dp, bottom = 4.dp)) {
            if (item.isTodo) {
                // Named by its to-do, so a screen reader says which box this is
                Checkbox(
                    checked = item.isDone,
                    onCheckedChange = { onToggle() },
                    modifier = Modifier.semantics { contentDescription = item.text },
                )
            } else {
                Icon(
                    Icons.Outlined.Event,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(12.dp),
                )
            }
            Column(Modifier.padding(vertical = 8.dp)) {
                Text(
                    item.text,
                    textDecoration = if (item.isDone) TextDecoration.LineThrough else null,
                    color = if (item.isDone) MaterialTheme.colorScheme.onSurfaceVariant else Color.Unspecified,
                )
                if (caption.isNotEmpty()) {
                    Text(caption, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }
}

@Composable
private fun Counters(dashboard: Dashboard) {
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
        Counter("Overdue", dashboard.overdue.size, Color(0xFFE8710A), Modifier.weight(1f))
        Counter("Today", dashboard.dueToday.size, MaterialTheme.colorScheme.primary, Modifier.weight(1f))
        Counter("Upcoming", dashboard.upcomingCount, Color(0xFF8E44D9), Modifier.weight(1f))
        Counter("To-dos", dashboard.openTodoCount, Color(0xFF2E9E55), Modifier.weight(1f))
    }
}

@Composable
private fun Counter(title: String, value: Int, tint: Color, modifier: Modifier) {
    Card(modifier.clearAndSetSemantics { contentDescription = "$value $title" }) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.fillMaxWidth().padding(vertical = 10.dp)) {
            Text(
                "$value",
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.SemiBold,
                color = if (value > 0) tint else MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Text(title, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
