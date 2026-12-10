package com.scatterednotes.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.ZoneId

/**
 * To-dos that repeat: "log daily food" is one item for each day since it started, ticked one day at a time.
 * Same cases as Tests/ScatteredNotesTests/RecurrenceTests.swift, so both apps read and write the same lines.
 */
class RecurrenceTests {
    private val zone = ZoneId.of("UTC")

    private fun day(y: Int, m: Int, d: Int) = LocalDate.of(y, m, d)

    private fun items(content: String, now: LocalDate): List<AgendaItem> {
        val at = now.atStartOfDay(zone).toInstant()
        return AgendaExtractor.items(Note(title = "T", content = content, createdAt = at, updatedAt = at), zone, now)
    }

    private fun resolve(content: String, previous: String?, before: LocalDate?, now: LocalDate) = AgendaExtractor.resolvingDates(
        content, previous, before?.atStartOfDay(zone)?.toInstant(), now.atStartOfDay(zone).toInstant(), zone,
    )

    // Words

    @Test
    fun wordsAreRead() {
        assertEquals("every day", Recurrence.find("log daily food")?.text)
        assertEquals("every day", Recurrence.find("take vitamins every morning")?.text)
        assertEquals("every 3 days", Recurrence.find("water plants every 3 days")?.text)
        assertEquals("every weekday", Recurrence.find("stand-up every weekday")?.text)
        assertEquals("every monday and thursday", Recurrence.find("gym every Mon and thu")?.text)
        assertEquals("every month", Recurrence.find("pay rent every month")?.text)
        assertEquals("every 2 weeks", Recurrence.find("review every other week")?.text)
        assertEquals("every week", Recurrence.find("weekly report")?.text)
        assertNull(Recurrence.find("call the bank tomorrow"))
        assertNull(Recurrence.find("every thing is fine"))
    }

    @Test
    fun aWrittenRuleReadsBackAsTheSameRule() {
        for (words in listOf(
            "every day", "every 3 days", "every weekday", "every weekend", "every monday",
            "every monday, wednesday and friday", "every week", "every 2 weeks", "every month", "every year",
        )) {
            assertEquals(words, Recurrence.find(words)?.text)
        }
    }

    // Days

    @Test
    fun daysCountFromTheStart() {
        val rule = Recurrence(Recurrence.Unit.DAY, 3)
        assertEquals(
            listOf(day(2026, 11, 1), day(2026, 11, 4), day(2026, 11, 7), day(2026, 11, 10)),
            rule.days(day(2026, 11, 1), day(2026, 11, 10)),
        )
        assertEquals(day(2026, 11, 13), rule.next(day(2026, 11, 10), day(2026, 11, 1)))
    }

    @Test
    fun monthEndIsClampedWithoutShiftingLaterMonths() {
        val days = Recurrence(Recurrence.Unit.MONTH).days(day(2026, 1, 31), day(2026, 4, 30))
        assertEquals(listOf(day(2026, 1, 31), day(2026, 2, 28), day(2026, 3, 31), day(2026, 4, 30)), days)
    }

    @Test
    fun namedWeekdays() {
        val rule = Recurrence(Recurrence.Unit.WEEK, weekdays = listOf(2, 5)) // Monday, Thursday
        // 2026-11-16 is a Monday
        assertEquals(
            listOf(day(2026, 11, 16), day(2026, 11, 19), day(2026, 11, 23)),
            rule.days(day(2026, 11, 16), day(2026, 11, 23)),
        )
        assertEquals(day(2026, 11, 19), rule.firstDay(day(2026, 11, 17)))
    }

    @Test
    fun aVeryOldSeriesStaysBounded() {
        val days = Recurrence(Recurrence.Unit.DAY).days(day(2000, 1, 1), day(2026, 11, 20))
        assertTrue(days.size <= 4001)
        assertEquals(day(2026, 11, 20), days.last())
    }

    // Items

    @Test
    fun missedDaysEachShowAndTodayToo() {
        val list = items("- [ ] log daily food 🔁 every day 📅 2026-11-18", day(2026, 11, 20))
        // Nov 18, 19 overdue, Nov 20 today, Nov 21 next
        assertEquals(listOf(day(2026, 11, 18), day(2026, 11, 19), day(2026, 11, 20), day(2026, 11, 21)), list.map { it.date })
        assertEquals(4, list.map { it.id }.toSet().size)
        assertTrue(list.all { it.recurrence == "every day" && !it.isDone && it.text == "log daily food" })
    }

    @Test
    fun aTickedDayDoesNotShowAgain() {
        val content = "- [ ] log daily food 🔁 every day 📅 2026-11-18\n- [x] log daily food 🔁 every day 📅 2026-11-19 ✅ 2026-11-19"
        val open = items(content, day(2026, 11, 20)).filter { !it.isDone }.map { it.date }
        assertEquals(listOf(day(2026, 11, 18), day(2026, 11, 20), day(2026, 11, 21)), open)
    }

    // Ticking

    @Test
    fun tickingTheOldestDayMovesTheStartOn() {
        val content = "- [ ] log daily food 🔁 every day 📅 2026-11-18"
        val result = Checklist.toggleLine(0, content, occurrence = day(2026, 11, 18), today = day(2026, 11, 20))
        assertEquals(
            "- [ ] log daily food 🔁 every day 📅 2026-11-19\n- [x] log daily food 🔁 every day 📅 2026-11-18 ✅ 2026-11-20",
            result,
        )
        val open = items(result, day(2026, 11, 20)).filter { !it.isDone }.map { it.date }
        assertEquals(listOf(day(2026, 11, 19), day(2026, 11, 20), day(2026, 11, 21)), open)
    }

    @Test
    fun tickingAMiddleDayKeepsTheStart() {
        val content = "- [ ] log daily food 🔁 every day 📅 2026-11-18"
        val result = Checklist.toggleLine(0, content, occurrence = day(2026, 11, 19), today = day(2026, 11, 20))
        assertEquals(
            "- [ ] log daily food 🔁 every day 📅 2026-11-18\n- [x] log daily food 🔁 every day 📅 2026-11-19 ✅ 2026-11-20",
            result,
        )
        val open = items(result, day(2026, 11, 20)).filter { !it.isDone }.map { it.date }
        assertEquals(listOf(day(2026, 11, 18), day(2026, 11, 20), day(2026, 11, 21)), open)
    }

    @Test
    fun tickingWithoutADayTicksToday() {
        val result = Checklist.toggleLine(0, "- [ ] log daily food 🔁 every day 📅 2026-11-18", today = day(2026, 11, 20))
        assertTrue(result, result.contains("📅 2026-11-20 ✅ 2026-11-20"))
    }

    @Test
    fun untickingATickedDayOpensItAgain() {
        val content = "- [ ] log daily food 🔁 every day 📅 2026-11-19\n- [x] log daily food 🔁 every day 📅 2026-11-18 ✅ 2026-11-20"
        val result = Checklist.toggleLine(1, content, today = day(2026, 11, 20))
        assertEquals("- [ ] log daily food 🔁 every day 📅 2026-11-19", result)
        assertEquals(day(2026, 11, 19), items(result, day(2026, 11, 20)).first { !it.isDone }.date)
    }

    @Test
    fun tickingKeepsTheLinesAroundItAndTheirLineEndings() {
        val content = "# Food\r\n  - [ ] log daily food 🔁 every day 📅 2026-11-20\r\nafter\r\n"
        val result = Checklist.toggleLine(1, content, occurrence = day(2026, 11, 20), today = day(2026, 11, 20))
        assertEquals(
            "# Food\r\n  - [ ] log daily food 🔁 every day 📅 2026-11-21\r\n" +
                "  - [x] log daily food 🔁 every day 📅 2026-11-20 ✅ 2026-11-20\r\nafter\r\n",
            result,
        )
        assertEquals(content.replace("11-20", "11-21"), Checklist.toggleLine(2, result, today = day(2026, 11, 20)))
    }

    @Test
    fun anOrdinaryChecklistLineStillFlips() {
        assertEquals("- [x] call mom", Checklist.toggleLine(0, "- [ ] call mom", today = day(2026, 11, 20)))
    }

    @Test
    fun aPlainToDoWrittenWithARepeatIsTickedAsOne() {
        // Not saved yet, so no markers: the words are the rule and the series starts today
        val result = Checklist.toggleLine(0, "- [ ] log daily food", today = day(2026, 11, 20))
        assertEquals(
            "- [ ] log daily food 🔁 every day 📅 2026-11-21\n- [x] log daily food 🔁 every day 📅 2026-11-20 ✅ 2026-11-20",
            result,
        )
    }

    // Saving

    @Test
    fun savingAddsTheMarkerAndFirstDay() {
        val saved = resolve("- [ ] log daily food", null, null, day(2026, 11, 20))
        assertEquals("- [ ] log daily food 🔁 every day 📅 2026-11-20", saved)
        // Saving again changes nothing, and the records of ticked days survive it
        assertEquals(saved, resolve(saved, saved, day(2026, 11, 20), day(2026, 11, 21)))
        val ticked = "- [ ] log daily food 🔁 every day 📅 2026-11-21\n- [x] log daily food 🔁 every day 📅 2026-11-20 ✅ 2026-11-20"
        assertEquals(ticked, resolve(ticked, ticked, day(2026, 11, 20), day(2026, 11, 21)))
    }

    @Test
    fun weekdayWordsAreNotReadAsADate() {
        // 2026-11-18 is a Wednesday; "every monday" starts on the next Monday, not "monday" as a one-off date
        assertEquals(
            "- [ ] gym every monday 🔁 every monday 📅 2026-11-23",
            resolve("- [ ] gym every monday", null, null, day(2026, 11, 18)),
        )
    }

    @Test
    fun aTickedLineThatLosesItsDaysKeepsItsRule() {
        // The editor's copy of a ticked day without its ✅: the day is put back and the rule stays where it was
        val previous = "- [x] log daily food 🔁 every day 📅 2026-11-20 ✅ 2026-11-20"
        assertEquals(previous, resolve("- [x] log daily food 🔁 every day 📅 2026-11-20", previous, day(2026, 11, 20), day(2026, 11, 21)))
    }

    // Dashboard

    @Test
    fun oldMissedDaysFoldIntoOneCount() {
        val now = day(2026, 11, 30)
        val at = now.atStartOfDay(zone).toInstant()
        val note = Note(title = "Food", content = "- [ ] log daily food 🔁 every day 📅 2026-11-01", createdAt = at, updatedAt = at)
        val dashboard = Dashboard.build(listOf(note), AgendaExtractor.items(note, zone, now), now)
        // 29 days overdue (Nov 1 to 29): the last 7 stay, 22 fold
        assertEquals(Dashboard.RECENT_REPEAT_DAYS, dashboard.overdue.size)
        assertEquals(22, dashboard.earlierRepeats.first().count)
        assertEquals(day(2026, 11, 23), dashboard.overdue.first().date)
    }

    // Morning summary

    @Test
    fun aRepeatMissedOnManyDaysIsOneOverdueLine() {
        val now = day(2026, 11, 30)
        val summary = MorningSummary.make(items("- [ ] log daily food 🔁 every day 📅 2026-11-20", now), now)!!
        assertEquals("1 to-do today, 1 overdue", summary.title)
        assertEquals("log daily food", summary.body)
    }

    @Test
    fun aTickedRepeatDayIsNotListed() {
        val content = "- [ ] log daily food 🔁 every day 📅 2026-11-25\n- [x] log daily food 🔁 every day 📅 2026-11-24 ✅ 2026-11-24"
        assertNull(MorningSummary.make(items(content, day(2026, 11, 24)), day(2026, 11, 24)))
    }
}
