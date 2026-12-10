package com.scatterednotes.core

import java.time.Duration
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit
import java.util.Locale
import java.util.UUID

/** What the dashboard shows, worked out from every note's agenda items. Same rules as the Mac and Windows apps. */
data class Dashboard(
    val today: LocalDate,
    /** Open to-dos dated before today, oldest first. Of a repeating to-do only the last [RECENT_REPEAT_DAYS] days. */
    val overdue: List<AgendaItem>,
    /**
     * Days of a repeating to-do older than those, left out of [overdue] so a month away does not bring a month
     * of the same line. The note holds them; moving the first day of the to-do forward drops them.
     */
    val earlierRepeats: List<EarlierRepeats>,
    /** Everything dated today, open items first. */
    val dueToday: List<AgendaItem>,
    /** Open items in the next [UPCOMING_DAYS] days, grouped by day. */
    val upcoming: List<Pair<LocalDate, List<AgendaItem>>>,
    /** Open to-dos without a date, grouped by note, most recently updated note first. */
    val undatedTodos: List<Pair<Note, List<AgendaItem>>>,
    val openTodoCount: Int,
    /** Ticked items the sections above do not show, newest tick first; ones with no ✅ day come last. */
    val completed: List<AgendaItem>,
    val notesById: Map<UUID, Note>,
) {
    val upcomingCount: Int get() = upcoming.sumOf { it.second.size }
    val isEmpty: Boolean get() = overdue.isEmpty() && dueToday.isEmpty() && upcoming.isEmpty() && undatedTodos.isEmpty()

    data class EarlierRepeats(val note: Note, val text: String, val count: Int) {
        val id: String get() = "${note.idString}-$text"
    }

    companion object {
        const val UPCOMING_DAYS = 14L
        const val RECENT_REPEAT_DAYS = 7

        fun build(notes: List<Note>, items: List<AgendaItem>, today: LocalDate): Dashboard {
            val notesById = notes.associateBy { it.id }
            val end = today.plusDays(UPCOMING_DAYS + 1)
            val allOverdue = items.filter { it.isTodo && !it.isDone && it.date != null && it.date < today }.sortedBy { it.date }
            // Keep the last days of each repeating to-do; count the older ones
            val repeatCount = allOverdue.filter { it.recurrence != null }.groupingBy { it.lineId }.eachCount()
            val skipped = mutableMapOf<String, Int>()
            val kept = allOverdue.filter { item ->
                val total = repeatCount[item.lineId]
                if (item.recurrence != null && total != null && total - (skipped[item.lineId] ?: 0) > RECENT_REPEAT_DAYS) {
                    skipped[item.lineId] = (skipped[item.lineId] ?: 0) + 1
                    false
                } else {
                    true
                }
            }
            val earlier = skipped.mapNotNull { (line, count) ->
                val item = allOverdue.first { it.lineId == line }
                notesById[item.noteId]?.let { EarlierRepeats(it, item.text, count) }
            }.sortedBy { it.text }
            return Dashboard(
                today = today,
                overdue = kept,
                earlierRepeats = earlier,
                dueToday = items.filter { it.date == today }.sortedBy { it.isDone },
                upcoming = items
                    .filter { it.date != null && it.date > today && it.date < end && !it.isDone }
                    .groupBy { it.date!! }
                    .toSortedMap()
                    .map { it.key to it.value },
                undatedTodos = items
                    .filter { it.isTodo && !it.isDone && it.date == null }
                    .groupBy { it.noteId }
                    .mapNotNull { (id, group) -> notesById[id]?.let { it to group.sortedBy { item -> item.lineIndex } } }
                    .sortedByDescending { it.first.updatedAt },
                openTodoCount = items.count { it.isTodo && !it.isDone },
                completed = items
                    .filter { it.isDone && it.date != today }
                    .sortedWith(
                        compareByDescending<AgendaItem> { it.doneOn?.toEpochDay() ?: Long.MIN_VALUE }
                            .thenByDescending { notesById[it.noteId]?.updatedAt }
                            .thenBy { it.noteId }
                            .thenBy { it.lineIndex },
                    ),
                notesById = notesById,
            )
        }

        /** How long until the day after [now] begins, and a little more so the clock is surely past midnight */
        fun millisUntilNextDay(now: LocalDateTime): Long =
            Duration.between(now, now.toLocalDate().plusDays(1).atStartOfDay()).toMillis() + 1000

        /** "Today", "Tomorrow", "Yesterday", a weekday within the week, otherwise e.g. "Mon, 2 Nov". */
        fun dayLabel(day: LocalDate, today: LocalDate, locale: Locale = Locale.getDefault()): String =
            when (val days = ChronoUnit.DAYS.between(today, day)) {
                0L -> "Today"
                1L -> "Tomorrow"
                -1L -> "Yesterday"
                in 2L..6L -> day.format(DateTimeFormatter.ofPattern("EEEE", locale))
                else -> day.format(DateTimeFormatter.ofPattern("EEE, d MMM", locale))
            }
    }
}
