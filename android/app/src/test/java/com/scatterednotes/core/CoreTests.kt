package com.scatterednotes.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId
import java.util.UUID

/** Ported from the Mac and Windows tests; the reference day is Monday 26 Oct 2026 in Kolkata. */
class AgendaTests {
    private val zone = ZoneId.of("Asia/Kolkata")
    private val monday = Instant.parse("2026-10-26T03:30:00Z")

    private fun day(month: Int, day: Int, year: Int = 2026) = LocalDate.of(year, month, day)
    private fun parse(line: String) = AgendaExtractor.parseDate(line, day(10, 26))

    @Test
    fun parsesSupportedDateFormats() {
        assertEquals(day(11, 2), parse("Send invoice @2026-11-02"))
        assertEquals(day(10, 27), parse("Call the bank tomorrow"))
        assertEquals(day(10, 26), parse("Finish draft today"))
        assertEquals(day(10, 30), parse("Team dinner on Friday"))
        assertEquals(day(11, 6), parse("Review next friday"))
        assertEquals(day(10, 26), parse("Gym on monday"))
        assertEquals(day(11, 2), parse("Next week, plan to buy spare parts"))
        assertEquals(day(10, 30), parse("Dentist Oct 30th at 4pm"))
        assertEquals(day(11, 3), parse("Flight on 3 November"))
        assertEquals(day(1, 15, 2027), parse("Taxes due jan 15"))
        assertEquals(day(10, 28), parse("day after tomorrow"))
        assertEquals(day(10, 29), parse("in 3 days"))
        assertEquals(day(11, 9), parse("in 2 weeks"))
    }

    @Test
    fun ignoresLinesWithoutDates() {
        assertNull(parse("Buy milk"))
        assertNull(parse("Read chapter 30"))
        assertNull(parse("Sunny weather"))
        assertNull(parse("Feb 30 is not a day"))
        assertNull(parse("Build 0000-00-00 and 2026-13-45"))
    }

    /** A picture's file name carries the day it was added; neither it nor a web address is a plan */
    @Test
    fun picturesAndLinkAddressesAreNotPlans() {
        val content = listOf(
            "Prescription",
            "![](attachments/2026-11-02-101500-a1b2.jpg)",
            "see [the report](https://example.com/2026-11-05/report)",
            "- [ ] collect glasses ![](attachments/2026-11-06-120000-ab12.jpg)",
            "refill on 2026-11-09 ![](attachments/2026-11-07-120000-cd34.jpg)",
        ).joinToString("\n")
        val items = AgendaExtractor.items(Note(title = "Health", content = content, createdAt = monday, updatedAt = monday), zone = zone)
        assertEquals(listOf(3, 4), items.map { it.lineIndex })
        assertEquals(null, items[0].date)
        assertEquals(day(11, 9), items[1].date)
    }

    @Test
    fun extractsTodosAndDatedLines() {
        val note = Note(
            title = "Week",
            content = "# Plans for tomorrow\n- [ ] Renew passport\n- [x] Pay rent\nLunch with Sam tomorrow\nJust a thought\n- [ ] Send invoice @2026-11-02",
            createdAt = monday,
            updatedAt = monday,
        )
        val items = AgendaExtractor.items(note, zone = zone)
        assertEquals(listOf("Renew passport", "Pay rent", "Lunch with Sam tomorrow", "Send invoice"), items.map { it.text })
        assertEquals(listOf(1, 2, 3, 5), items.map { it.lineIndex })
        assertEquals(listOf(true, true, false, true), items.map { it.isTodo })
        assertEquals(listOf(false, true, false, false), items.map { it.isDone })
        assertEquals(listOf(null, null, day(10, 27), day(11, 2)), items.map { it.date })
    }

    @Test
    fun plainLinesThatReadAsPlansAreTodos() {
        listOf(
            "fix the right side of the mac screen getting unresponsive.",
            "- Call the bank",
            "Need to renew passport",
            "I have to pay rent",
            "I’ll email Sam the slides",
            "we're going to repaint the hall",
            "Don't forget the charger",
            "TODO: back up photos",
        ).forEach { assertTrue(it, AgendaExtractor.isPlannedAction(AgendaExtractor.displayText(it))) }
        listOf("Just a thought", "Lunch with Sam", "Fixed the login bug", "Should we move?", "Read later:", "Fixes")
            .forEach { assertFalse(it, AgendaExtractor.isPlannedAction(it)) }
    }

    @Test
    fun parsesDaysOfTheMonth() {
        val reference = day(10, 26)
        fun parse(line: String) = AgendaExtractor.parseDate(line, reference)
        assertEquals(day(11, 22), parse("there is a driving class on 22nd of the next month"))
        assertEquals(day(11, 1), parse("Rent due 1 of next month"))
        assertEquals(day(10, 28), parse("Report on the 28th of this month"))
        assertEquals(day(10, 31), parse("Pay it by the end of the month"))
        assertEquals(day(11, 30), parse("Plan ready end of next month"))
        assertEquals(day(10, 28), parse("Class on the 28th"))
        assertEquals(day(11, 22), parse("Class on the 22nd"))
        assertEquals(day(10, 26), parse("Class on the 26th"))
        assertNull(parse("Class on 31st of next month"))
        assertNull(parse("Buy the 3 apples"))
    }

    @Test
    fun theNextLookAtTheDateIsJustAfterMidnight() {
        assertEquals(61_000L, Dashboard.millisUntilNextDay(LocalDateTime.of(2026, 10, 26, 23, 59, 0)))
        assertEquals(24 * 3600_000L + 1000, Dashboard.millisUntilNextDay(LocalDateTime.of(2026, 10, 26, 0, 0, 0)))
        assertEquals(1001L, Dashboard.millisUntilNextDay(LocalDateTime.of(2026, 12, 31, 23, 59, 59, 999_000_000)))
    }

    @Test
    fun completedListsEveryTickedItemNotShownInPlaceNewestFirst() {
        val note = Note(content = "x", createdAt = monday, updatedAt = monday)
        val today = day(10, 26)
        fun item(line: Int, date: LocalDate?, doneOn: LocalDate?) =
            AgendaItem(note.id, line, "line $line", true, true, date, today, doneOn)
        val items = listOf(item(0, null, day(10, 20)), item(1, null, null), item(2, null, day(10, 25)), item(3, today, today))
        val dashboard = Dashboard.build(listOf(note), items, today)
        assertEquals(listOf(2, 0, 1), dashboard.completed.map { it.lineIndex })
    }

    @Test
    fun tickingAPlainLineMakesItAChecklistItem() {
        assertEquals("a\n- [x] fix the screen bug\r\nb", Checklist.toggleLine(1, "a\nfix the screen bug\r\nb"))
        assertEquals("  - [ ] Pay rent", Checklist.toggleLine(0, "  - [x] Pay rent"))
        assertEquals("# Heading", Checklist.toggleLine(0, "# Heading"))
    }

    @Test
    fun dashboardSortsItemsIntoSections() {
        val note = Note(content = "overdue thing 2026-10-20\n- [ ] pay rent today\nlunch friday\nfix the bike", createdAt = monday, updatedAt = monday)
        val dashboard = Dashboard.build(listOf(note), AgendaExtractor.items(note, zone = zone), day(10, 26))
        assertEquals(emptyList<String>(), dashboard.overdue.map { it.text })
        assertEquals(listOf("pay rent today"), dashboard.dueToday.map { it.text })
        assertEquals(listOf(day(10, 30)), dashboard.upcoming.map { it.first })
        assertEquals(listOf("fix the bike"), dashboard.undatedTodos.single().second.map { it.text })
        assertEquals(2, dashboard.openTodoCount)
        assertEquals("Tomorrow", Dashboard.dayLabel(day(10, 27), day(10, 26)))
    }
}

class NoteFormatTests {
    @Test
    fun roundTripsTheSharedFormat() {
        val note = Note(
            id = UUID.fromString("7C1F3A52-1111-4B5B-9C8E-1234567890AB"),
            title = "Say \"hi\"\nthere",
            content = "Body\n---\nmore",
            categoryType = CategoryType.PROJECT,
            targetName = "Garden",
            createdAt = Instant.parse("2026-10-27T09:00:00.123Z"),
            updatedAt = Instant.parse("2026-10-28T05:00:00Z"),
            tags = listOf("home", "weekend"),
            isPinned = true,
        )
        val text = NoteFormat.serialize(note)
        assertTrue(text.startsWith("---\nid: 7C1F3A52-1111-4B5B-9C8E-1234567890AB\ntitle: \"Say \\\"hi\\\"\\nthere\"\ntype: project\n"))
        assertTrue(text.contains("created_at: 2026-10-27T09:00:00.123Z\n"))
        assertEquals(note.copy(filePath = "x.md"), NoteFormat.parse(text, "x.md"))
    }

    @Test
    fun readsFilesWrittenByOtherApps() {
        val raw = "---\r\nid: 7c1f3a52-1111-4b5b-9c8e-1234567890ab\r\ntitle: \"\"\r\ncreated_at: 2026-10-27T09:00:00+05:30\r\n---\r\n\r\n# Groceries\r\nmilk"
        val note = NoteFormat.parse(raw)
        assertEquals("7C1F3A52-1111-4B5B-9C8E-1234567890AB", note.idString)
        assertEquals("Groceries", note.title)
        assertEquals(Instant.parse("2026-10-27T03:30:00Z"), note.createdAt)
        assertEquals("# Groceries\nmilk", note.content)
    }

    private val windowsFile = "---\r\nid: 02EFF95A-1111-4B5B-9C8E-1234567890AB\r\ntitle: \"From Windows\"\r\ntype: inbox\r\n" +
        "created_at: 2026-11-01T10:00:00.000Z\r\nupdated_at: 2026-11-01T10:00:00.000Z\r\nrating: 4\r\n---\r\n\r\n- [ ] a\r\n- [ ] b\r\ntext"

    @Test
    fun aWindowsFileIsReadWholeAndWrittenBackAsItWas() {
        for (file in listOf(windowsFile, "\uFEFF" + windowsFile)) {
            val note = NoteFormat.parse(file, "Inbox/From Windows.md")
            assertEquals("02EFF95A-1111-4B5B-9C8E-1234567890AB", note.idString)
            assertEquals("From Windows", note.title)
            assertEquals("plain line breaks in memory", "- [ ] a\n- [ ] b\ntext", note.content)
            assertEquals("rating: 4", note.extraFrontmatter)
            assertEquals("saved in the form it was read in", file, NoteFormat.serialize(note))
        }
    }

    @Test
    fun tickingInAWindowsFileKeepsEveryLineWhereItWas() {
        val read = NoteFormat.parse(windowsFile, "Inbox/From Windows.md")
        val note = read.copy(content = Checklist.toggleLine(0, read.content))
        assertTrue(note.content, note.content.startsWith("- [x] a"))
        assertEquals("no blank lines between the lines", 3, note.content.split("\n").size)
        val saved = NoteFormat.serialize(note)
        assertFalse("every line break is still CR LF", saved.replace("\r\n", "").contains("\n"))
        assertEquals("one frontmatter block", 3, saved.split("---\r\n").size)
    }

    @Test
    fun aNoteWithoutAnIdIsTheSameNoteAtEveryReadAndOnTheMac() {
        val file = "---\ntitle: \"Meeting\"\n---\n\nbody"
        val first = NoteFormat.parse(file, "Inbox/Meeting notes.md")
        assertEquals("the id a later read gives it", first.id, NoteFormat.parse(file, "Inbox/Meeting notes.md").id)
        // The ids the Mac app's NoteStorageManager.stableID gives the same paths
        assertEquals("C9E0A8B8-B943-605C-DE50-A1A4E15556C4", first.idString)
        assertEquals("0DF22289-77B7-C619-C054-74A2A3880EC6", NoteFormat.stableId("Projects/Cafe\u0301/plan.md").toString().uppercase())
        assertTrue("a file of its own id keeps it", NoteFormat.parse(windowsFile, "Inbox/Meeting notes.md").idString.startsWith("02EFF95A"))
    }

    @Test
    fun crlfPastedIntoAPlainFileIsReadAsPlainBreaks() {
        val note = NoteFormat.parse(NoteFormat.serialize(Note(title = "Plain", content = "one\r\ntwo\nthree")), "Inbox/Plain.md")
        assertEquals("one\ntwo\nthree", note.content)
        assertFalse(note.fileForm.crlf)
        assertFalse(NoteFormat.serialize(note).contains("\r"))
    }

    @Test
    fun withoutFrontmatterTheWholeFileIsTheBody() {
        val note = NoteFormat.parse("just text\n---\n")
        assertEquals("just text\n---\n", note.content)
        assertEquals(CategoryType.INBOX, note.categoryType)
    }
}

class AgendaMarkerTests {
    private val zone = ZoneId.of("Asia/Kolkata")
    private val monday = Instant.parse("2026-10-26T03:30:00Z")

    private fun day(month: Int, day: Int) = LocalDate.of(2026, month, day)

    private fun resolve(content: String, previous: String? = null, previousUpdatedAt: Instant? = null, now: Instant = monday) =
        AgendaExtractor.resolvingDates(content, previous, previousUpdatedAt, now, zone)

    @Test
    fun markersFixAWordsDayAndShowTheTickDay() {
        val note = Note(
            content = "Call bank tomorrow 📅 2026-10-30\n- [x] Pay rent ✅ 2026-10-25\n- [x] Send form friday 📅 2026-11-06 ✅ 2026-10-28",
            createdAt = monday, updatedAt = monday,
        )
        val items = AgendaExtractor.items(note, zone)

        assertEquals(listOf("Call bank tomorrow", "Pay rent", "Send form friday"), items.map { it.text })
        assertEquals(listOf(day(10, 30), null, day(11, 6)), items.map { it.date })
        assertEquals(listOf(null, day(10, 25), day(10, 28)), items.map { it.doneOn })
    }

    @Test
    fun writesTheDayOfRelativeWordsOnly() {
        val content = "Call bank tomorrow\nlunch on 2026-11-02\nbuy milk oct 28\n# Heading today\nplain line"
        val once = resolve(content)
        assertEquals("Call bank tomorrow 📅 2026-10-27\nlunch on 2026-11-02\nbuy milk oct 28\n# Heading today\nplain line", once)
        assertEquals("a marked line never moves", once, resolve(once, once, monday, monday.plusSeconds(5 * 86_400)))
    }

    @Test
    fun keepsTheMarkerWhenTheEditorsCopyLacksIt() {
        val saved = "Call bank tomorrow 📅 2026-10-27"
        val later = monday.plusSeconds(4 * 86_400)
        assertEquals(saved, resolve("Call bank tomorrow", saved, monday, later))
        assertEquals("intro\n$saved", resolve("intro\nCall bank tomorrow", saved, monday, later))
        assertEquals("Call bank tomorrow 📅 2026-11-02", resolve("Call bank tomorrow 📅 2026-11-02", saved, monday, later))
    }

    @Test
    fun duplicateLinesKeepTheirOwnDays() {
        val saved = "call bank tomorrow 📅 2026-10-27\ncall bank tomorrow 📅 2026-10-31"
        assertEquals(saved, resolve("call bank tomorrow\ncall bank tomorrow", saved, monday, monday.plusSeconds(9 * 86_400)))
    }

    @Test
    fun datesNewLinesFromNowAndOldUnmarkedLinesFromTheirNote() {
        val result = resolve("old plan tomorrow\nnew plan tomorrow", "old plan tomorrow", monday, monday.plusSeconds(3 * 86_400))
        assertEquals("old plan tomorrow 📅 2026-10-27\nnew plan tomorrow 📅 2026-10-30", result)
    }

    @Test
    fun chainsTheDayAfterFromTheLineAbove() {
        assertEquals("buy tomatoes today 📅 2026-10-26\nbake the day after 📅 2026-10-27", resolve("buy tomatoes today\nbake the day after"))
    }

    @Test
    fun writesAndRemovesTheTickDay() {
        val ticked = resolve("- [x] call bank")
        assertEquals("- [x] call bank ✅ 2026-10-26", ticked)
        val later = monday.plusSeconds(86_400)
        assertEquals(ticked, resolve(ticked, ticked, monday, later))
        assertEquals(ticked, resolve("- [x] call bank", ticked, monday, later))
        assertEquals("- [ ] call bank", resolve("- [ ] call bank ✅ 2026-10-26", ticked, monday, later))
        assertEquals("- [x] send form friday 📅 2026-10-30 ✅ 2026-10-26", resolve("- [x] send form friday"))
    }

    @Test
    fun keepsWindowsLineEndings() {
        assertEquals("a\r\ncall bank tomorrow 📅 2026-10-27\r\nb", resolve("a\r\ncall bank tomorrow\r\nb"))
    }

    @Test
    fun markersStayOutOfTitlesAndPreviews() {
        val note = Note(content = "do this tomorrow 📅 2026-10-30\n- [x] check linkedin today 📅 2026-10-29 ✅ 2026-10-29")
        assertEquals("do this tomorrow", note.displayTitle)
        assertEquals("do this tomorrow - [x] check linkedin today", note.previewExcerpt)
    }

    @Test
    fun markersAreInvisibleToTheLineText() {
        assertEquals("call bank tomorrow", AgendaExtractor.displayText("- [x] call bank tomorrow 📅 2026-10-27 ✅ 2026-10-28"))
        assertTrue(AgendaExtractor.isPlannedAction(AgendaExtractor.displayText("call bank 📅 2026-10-27")))
    }
}

class ForeignFrontmatterTests {
    @Test
    fun propertiesFromOtherAppsSurviveASave() {
        val raw = "---\nid: 7C1F3A52-1111-4B5B-9C8E-1234567890AB\ntitle: \"Trip\"\naliases:\n  - Holiday\n  - \"Trip 2026\"\ncssclasses: wide\ntags:\n  - travel\n  - \"#plans\"\nrating: 4\n---\n\nbody"
        val note = NoteFormat.parse(raw)
        assertEquals(listOf("travel", "plans"), note.tags)
        assertEquals("aliases:\n  - Holiday\n  - \"Trip 2026\"\ncssclasses: wide\nrating: 4", note.extraFrontmatter)

        val saved = NoteFormat.serialize(note)
        assertTrue(saved, saved.contains("\naliases:\n  - Holiday\n  - \"Trip 2026\"\ncssclasses: wide\nrating: 4\n---\n\nbody"))
        assertEquals(2, saved.split("\ntags:").size)
        val again = NoteFormat.parse(saved)
        assertEquals(note.extraFrontmatter, again.extraFrontmatter)
        assertEquals(note.tags, again.tags)
        assertEquals(saved, NoteFormat.serialize(again))
    }
}

class SearchAndFileNameTests {
    @Test
    fun searchIgnoresCaseAndAccents() {
        val cafe = Note(title = "Café plans", content = "Meet at the CAFÉ on friday", tags = listOf("food"))
        val other = Note(title = "Bank", content = "call")
        val results = NoteSearch.search("cafe", listOf(other, cafe))
        assertEquals(listOf(cafe.id), results.map { it.note.id })
        assertEquals("Meet at the CAFÉ on friday", results.single().snippet)
        assertEquals(listOf(cafe.id), NoteSearch.search("#foo", listOf(cafe, other)).map { it.note.id })
        assertTrue(NoteSearch.search("cafe bank", listOf(cafe, other)).isEmpty())
    }

    @Test
    fun fileNamesMatchTheMacApp() {
        val note = Note(
            id = UUID.fromString("7C1F3A52-1111-4B5B-9C8E-1234567890AB"),
            title = "Plan: the \"big\" trip / 2026",
            createdAt = Instant.parse("2026-10-27T20:00:00Z"),
        )
        val zone = ZoneId.of("Asia/Kolkata")
        assertEquals("2026-10-28_Plan-the-big-trip-2026.md", FileNames.noteFileName(note, 0, zone))
        assertEquals("2026-10-28_Plan-the-big-trip-2026_7C1F3A.md", FileNames.noteFileName(note, 6, zone))
        assertEquals("CON_", FileNames.sanitizeFolderName("CON"))
        assertEquals("a-b", FileNames.sanitizeFolderName(" a/b. "))
    }

    @Test
    fun anIndexFindsTheSameAsASearchFromScratchAndFollowsChanges() {
        val cafe = Note(title = "Café list", content = "Meet at the CAFÉ on Monday\nBring the résumé", tags = listOf("food"))
        val bank = Note(title = "Bank", content = "call the bank about the café loan", isPinned = true)
        val index = NoteSearch.Index()
        for (query in listOf("cafe", "CAFÉ resume", "#foo", "bank cafe", "nothing here", "  ")) {
            assertEquals(query, NoteSearch.search(query, listOf(cafe, bank)), index.search(query, listOf(cafe, bank)))
        }
        assertEquals("Meet at the CAFÉ on Monday", index.search("cafe", listOf(cafe)).single().snippet)

        // A changed note is read again; a note that is gone is no longer found
        val edited = bank.copy(content = "call the bank about the mortgage")
        assertEquals(listOf(cafe.id), index.search("cafe", listOf(cafe, edited)).map { it.note.id })
        assertEquals(listOf(edited.id), index.search("mortgage", listOf(cafe, edited)).map { it.note.id })
        assertTrue(index.search("cafe", listOf(edited)).isEmpty())
    }

    @Test
    fun aMatchIsPlacedRightInTextThatChangesLengthWhenFolded() {
        // The Korean syllable becomes three letters when its parts are taken apart, so later indexes shift
        val text = "한 Café déjà vu"
        assertEquals(2 to 4, NoteSearch.find(text, "cafe"))
        assertEquals(7 to 4, NoteSearch.find(text, "DEJA"))
        assertEquals(7 to 4, NoteSearch.find(text, "deja", startIndex = 3))
        assertNull(NoteSearch.find(text, "cafe", startIndex = 3))
        assertEquals(0 to 4, NoteSearch.find("Café déjà vu", "cafe"))
        assertEquals(5 to 4, NoteSearch.find("Café déjà vu", "deja", startIndex = 4))
        assertNull(NoteSearch.find("abc", ""))
    }

    @Test
    fun aNoteWithoutATitleOfItsOwnIsNamedByItsFile() {
        // Same as Note.parse in the Mac app
        assertEquals("Meeting notes", NoteFormat.parse("# Agenda\nbudget", "Inbox/Meeting notes.md").title)
        assertEquals("Meeting notes", NoteFormat.parse("---\ntags: [work]\n---\n\n# Agenda", "Projects/Work/Meeting notes.md").title)
        assertEquals("v1.2 plan", NoteFormat.parse("text", "Inbox/v1.2 plan.md").title)
        assertEquals("a title of its own wins", "Budget", NoteFormat.parse("---\ntitle: \"Budget\"\n---\n\ntext", "Inbox/Meeting notes.md").title)
        // An empty title was written by the app for a note named by its first line
        assertEquals("Agenda", NoteFormat.parse("---\ntitle: \"\"\n---\n\n# Agenda", "Inbox/2026-10-26_Agenda.md").title)
        assertEquals("Meeting notes", NoteFormat.parse("---\ntitle:\n---\n\n# Agenda", "Inbox/Meeting notes.md").title)
        assertEquals("without a file, the first line", "Agenda", NoteFormat.parse("# Agenda\nbudget").title)

        // Saved from Android, the Mac still sees the file's name as the title
        val saved = NoteFormat.serialize(NoteFormat.parse("# Agenda\nbudget", "Inbox/Meeting notes.md"))
        assertTrue(saved, saved.contains("title: \"Meeting notes\""))
    }

    @Test
    fun aFileWithAByteOrderMarkIsReadAndWrittenBackWithIt() {
        val file = "\uFEFF---\nid: 7C1F3A52-1111-4B5B-9C8E-1234567890AB\ntitle: \"bom\"\nrating: 4\n---\n\nbody"
        val note = NoteFormat.parse(file, "Inbox/bom.md")
        assertEquals("bom", note.title)
        assertEquals("body", note.content)
        assertEquals("7C1F3A52-1111-4B5B-9C8E-1234567890AB", note.idString)
        assertTrue(note.fileForm.byteOrderMark)

        val saved = NoteFormat.serialize(note.copy(content = "body, edited"))
        assertTrue("the mark is still first", saved.startsWith("\uFEFF---\n"))
        assertEquals("one frontmatter block", 3, saved.split("---\n").size)
        assertTrue(saved.contains("rating: 4"))
        assertEquals(note.copy(content = "body, edited"), NoteFormat.parse(saved, "Inbox/bom.md").copy(updatedAt = note.updatedAt, createdAt = note.createdAt))

        // A file without frontmatter keeps its mark too, and the mark is not part of its text
        val plain = NoteFormat.parse("\uFEFFjust text", "Inbox/plain.md")
        assertEquals("just text", plain.content)
        assertTrue(NoteFormat.serialize(plain).startsWith("\uFEFF---\n"))
        assertFalse(NoteFormat.parse("just text").fileForm.byteOrderMark)
        assertFalse(NoteFormat.serialize(NoteFormat.parse("just text")).startsWith("\uFEFF"))
    }
}
