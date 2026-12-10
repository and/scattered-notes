package com.scatterednotes.core

import java.time.LocalDate
import java.time.temporal.ChronoUnit

/**
 * How often a to-do repeats: "every day", "every 3 days", "every weekday", "every monday and thursday",
 * "every 2 weeks", "every month", "every year". Same rules as the Mac app (`Sources/Models/Recurrence.swift`).
 *
 * A person writes it in plain words anywhere on a to-do line ("log daily food", "water plants every
 * 3 days"); [find] reads those words. The app then writes the rule into the line as `🔁 every day`, and
 * [find] reads that back, so what the app writes it also understands.
 *
 * [weekdays] are the days of a weekly rule that names days, numbered as on the Mac (1 is Sunday), sorted.
 */
class Recurrence(val unit: Unit, interval: Int = 1, weekdays: List<Int> = emptyList()) {
    enum class Unit { DAY, WEEK, MONTH, YEAR }

    /** Every [interval] days, weeks, months or years */
    val interval: Int = maxOf(1, interval)
    val weekdays: List<Int> = weekdays.distinct().sorted()

    override fun equals(other: Any?): Boolean =
        other is Recurrence && unit == other.unit && interval == other.interval && weekdays == other.weekdays

    override fun hashCode(): Int = listOf(unit, interval, weekdays).hashCode()

    /** The rule as the app writes it into a line. [find] of it gives the same rule back. */
    val text: String
        get() = when (unit) {
            Unit.DAY -> if (interval == 1) "every day" else "every $interval days"
            Unit.WEEK -> when {
                weekdays == listOf(2, 3, 4, 5, 6) -> "every weekday"
                weekdays == listOf(1, 7) -> "every weekend"
                weekdays.isNotEmpty() -> {
                    // Monday first, as the week is read
                    val ordered = weekdays.sortedBy { (it + 5) % 7 }.map { dayNames[it - 1] }
                    if (ordered.size == 1) "every ${ordered[0]}" else "every " + ordered.dropLast(1).joinToString(", ") + " and " + ordered.last()
                }
                else -> if (interval == 1) "every week" else "every $interval weeks"
            }
            Unit.MONTH -> if (interval == 1) "every month" else "every $interval months"
            Unit.YEAR -> if (interval == 1) "every year" else "every $interval years"
        }

    private fun weekdayNumber(day: LocalDate): Int = day.dayOfWeek.value % 7 + 1

    /** The first day on or after [day] the rule falls on. Only a rule that names weekdays can skip days. */
    fun firstDay(onOrAfter: LocalDate): LocalDate {
        if (unit != Unit.WEEK || weekdays.isEmpty()) return onOrAfter
        for (offset in 0L until 7L) {
            val candidate = onOrAfter.plusDays(offset)
            if (weekdayNumber(candidate) in weekdays) return candidate
        }
        return onOrAfter
    }

    /**
     * The days from [start] through [end] the rule falls on, oldest first. [start] is the first day of the
     * series: every step is counted from it, so "every 3 days" keeps its rhythm. Bounded, so a series
     * started years ago cannot make a huge list.
     */
    fun days(start: LocalDate, end: LocalDate): List<LocalDate> {
        if (start > end) return emptyList()
        val result = mutableListOf<LocalDate>()
        val limit = 4000

        if (unit == Unit.WEEK && weekdays.isNotEmpty()) {
            // Counting from the series start, only the most recent days matter for a very old series
            var day = if (ChronoUnit.DAYS.between(start, end) > limit) end.minusDays(limit.toLong()) else start
            var steps = 0
            while (day <= end && steps < limit + 7) {
                if (weekdayNumber(day) in weekdays) result.add(day)
                day = day.plusDays(1)
                steps++
            }
            return result
        }

        val step = if (unit == Unit.WEEK) interval * 7 else interval
        var k = 0L
        // Skip ahead for an old series so only the last `limit` steps are walked
        if (unit == Unit.DAY || unit == Unit.WEEK) {
            val steps = ChronoUnit.DAYS.between(start, end) / step
            if (steps > limit) k = steps - limit
        }
        var count = 0
        while (count < limit * 2) {
            count++
            // Each day is counted from the start, so the end of a short month never shifts later ones
            val day = when (unit) {
                Unit.DAY, Unit.WEEK -> start.plusDays(k * step)
                Unit.MONTH -> start.plusMonths(k * step)
                Unit.YEAR -> start.plusYears(k * step)
            }
            if (day > end) break
            result.add(day)
            k++
        }
        return result
    }

    /** The first day after [after] the rule falls on, counting from the series start [start] */
    fun next(after: LocalDate, start: LocalDate): LocalDate? {
        val horizon = when (unit) {
            Unit.DAY -> interval + 1
            Unit.WEEK -> if (weekdays.isEmpty()) interval * 7 + 7 else 8
            Unit.MONTH -> interval * 31 + 31
            Unit.YEAR -> interval * 366 + 366
        }
        // A start still ahead of the day is itself the next day
        if (start > after) return firstDay(start)
        return days(start, after.plusDays(horizon.toLong())).firstOrNull { it > after }
    }

    companion object {
        private val dayNames = listOf("sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday")
        private val weekdayNumbers = mapOf(
            "sunday" to 1, "sun" to 1, "monday" to 2, "mon" to 2, "tuesday" to 3, "tues" to 3, "tue" to 3,
            "wednesday" to 4, "wed" to 4, "thursday" to 5, "thurs" to 5, "thur" to 5, "thu" to 5,
            "friday" to 6, "fri" to 6, "saturday" to 7, "sat" to 7,
        )

        private const val NAME = "(?:monday|mon|tuesday|tues|tue|wednesday|wed|thursday|thurs|thur|thu|friday|fri|saturday|sat|sunday|sun)s?"
        private fun regex(pattern: String) = Regex(pattern, RegexOption.IGNORE_CASE)
        private val everyOther = regex("""\bevery\s+(?:other|second)\s+(day|week|month|year)\b""")
        private val everyN = regex("""\bevery\s+(\d{1,3})\s+(day|week|month|year)s?\b""")
        private val everyUnit = regex("""\b(?:every|each)\s+(day|week|month|year)\b|\b(everyday)\b""")
        private val everyWeekday = regex("""\bevery\s+weekdays?\b""")
        private val everyWeekend = regex("""\bevery\s+weekends?\b""")
        private val everyNames = regex("""\bevery\s+(""" + NAME + """(?:\s*(?:,|&|\band\b)\s*""" + NAME + """)*)\b""")
        private val everyPartOfDay = regex("""\bevery\s+(?:morning|afternoon|evening|night)\b""")
        private val adverb = regex("""\b(daily|weekly|monthly|yearly|annually|fortnightly|bi-?weekly)\b""")
        private val nameInList = regex(NAME)

        private fun unit(word: String): Unit = when (word.lowercase()) {
            "week" -> Unit.WEEK
            "month" -> Unit.MONTH
            "year" -> Unit.YEAR
            else -> Unit.DAY
        }

        /**
         * The rule written in plain words somewhere in [text], or null. "log daily food" is every day, "water
         * plants every 3 days" is every 3 days, "gym every monday and thursday" is those two days.
         */
        fun find(text: String): Recurrence? {
            if (text.length < 5) return null
            everyOther.find(text)?.let { return Recurrence(unit(it.groupValues[1]), 2) }
            everyN.find(text)?.let { match ->
                val n = match.groupValues[1].toIntOrNull()
                if (n != null && n >= 1) return Recurrence(unit(match.groupValues[2]), n)
            }
            everyUnit.find(text)?.let { return Recurrence(unit(it.groupValues[1].ifEmpty { "day" })) }
            if (everyWeekday.containsMatchIn(text)) return Recurrence(Unit.WEEK, weekdays = listOf(2, 3, 4, 5, 6))
            if (everyWeekend.containsMatchIn(text)) return Recurrence(Unit.WEEK, weekdays = listOf(1, 7))
            everyNames.find(text)?.let { match ->
                val days = nameInList.findAll(match.groupValues[1]).mapNotNull { name ->
                    val word = name.value.lowercase()
                    weekdayNumbers[word] ?: weekdayNumbers[word.removeSuffix("s")]
                }.toList()
                if (days.isNotEmpty()) return Recurrence(Unit.WEEK, weekdays = days)
            }
            if (everyPartOfDay.containsMatchIn(text)) return Recurrence(Unit.DAY)
            adverb.find(text)?.let { match ->
                return when (match.groupValues[1].lowercase()) {
                    "daily" -> Recurrence(Unit.DAY)
                    "weekly" -> Recurrence(Unit.WEEK)
                    "monthly" -> Recurrence(Unit.MONTH)
                    "fortnightly", "biweekly", "bi-weekly" -> Recurrence(Unit.WEEK, 2)
                    else -> Recurrence(Unit.YEAR)
                }
            }
            return null
        }
    }
}
