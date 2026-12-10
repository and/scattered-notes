using ScatteredNotes.Core.Agenda;
using ScatteredNotes.Core.Models;

namespace ScatteredNotes.Core.Tests;

/// <summary>
/// To-dos that repeat: "log daily food" is one item for each day since it started, ticked one day at a time.
/// The cases and the expected lines are those of the Mac app's RecurrenceTests, so both apps read and write
/// the same text.
/// </summary>
public class RecurrenceTests
{
    private static DateOnly Day(int y, int m, int d) => new(y, m, d);

    private static DateTimeOffset Noon(DateOnly day) =>
        new(day.ToDateTime(new TimeOnly(12, 0)), TempStore.Kolkata.GetUtcOffset(day.ToDateTime(new TimeOnly(12, 0))));

    private static List<AgendaItem> Items(string content, DateOnly now) =>
        AgendaExtractor.Items(new Note { Title = "T", Content = content, UpdatedAt = Noon(now) }, TempStore.Kolkata, Noon(now));

    private static string Resolved(string content, string? previous, DateOnly? previousDay, DateOnly now) =>
        AgendaExtractor.ResolvingDates(content, previous, previousDay is { } p ? Noon(p) : null, Noon(now), TempStore.Kolkata);

    // MARK: Words

    [Fact]
    public void WordsAreRead()
    {
        Assert.Equal("every day", Recurrence.Find("log daily food")?.Text);
        Assert.Equal("every day", Recurrence.Find("take vitamins every morning")?.Text);
        Assert.Equal("every 3 days", Recurrence.Find("water plants every 3 days")?.Text);
        Assert.Equal("every weekday", Recurrence.Find("stand-up every weekday")?.Text);
        Assert.Equal("every monday and thursday", Recurrence.Find("gym every Mon and thu")?.Text);
        Assert.Equal("every month", Recurrence.Find("pay rent every month")?.Text);
        Assert.Equal("every 2 weeks", Recurrence.Find("review every other week")?.Text);
        Assert.Equal("every week", Recurrence.Find("weekly report")?.Text);
        Assert.Null(Recurrence.Find("call the bank tomorrow"));
        Assert.Null(Recurrence.Find("every thing is fine"));
    }

    [Theory]
    [InlineData("every day")]
    [InlineData("every 3 days")]
    [InlineData("every weekday")]
    [InlineData("every weekend")]
    [InlineData("every monday")]
    [InlineData("every monday, wednesday and friday")]
    [InlineData("every week")]
    [InlineData("every 2 weeks")]
    [InlineData("every month")]
    [InlineData("every year")]
    public void AWrittenRuleReadsBackAsTheSameRule(string words) => Assert.Equal(words, Recurrence.Find(words)?.Text);

    // MARK: Days

    [Fact]
    public void DaysCountFromTheStart()
    {
        var rule = new Recurrence(Recurrence.RepeatUnit.Day, 3);
        Assert.Equal([Day(2026, 11, 1), Day(2026, 11, 4), Day(2026, 11, 7), Day(2026, 11, 10)], rule.Days(Day(2026, 11, 1), Day(2026, 11, 10)));
        Assert.Equal(Day(2026, 11, 13), rule.Next(Day(2026, 11, 10), Day(2026, 11, 1)));
    }

    [Fact]
    public void MonthEndIsClampedWithoutShiftingLaterMonths()
    {
        var rule = new Recurrence(Recurrence.RepeatUnit.Month);
        Assert.Equal([Day(2026, 1, 31), Day(2026, 2, 28), Day(2026, 3, 31), Day(2026, 4, 30)], rule.Days(Day(2026, 1, 31), Day(2026, 4, 30)));
    }

    [Fact]
    public void NamedWeekdays()
    {
        var rule = new Recurrence(Recurrence.RepeatUnit.Week, weekdays: [2, 5]); // Monday, Thursday
        // 2026-11-16 is a Monday
        Assert.Equal([Day(2026, 11, 16), Day(2026, 11, 19), Day(2026, 11, 23)], rule.Days(Day(2026, 11, 16), Day(2026, 11, 23)));
        Assert.Equal(Day(2026, 11, 19), rule.FirstDay(Day(2026, 11, 17)));
    }

    [Fact]
    public void AVeryOldSeriesStaysSmall()
    {
        var days = new Recurrence(Recurrence.RepeatUnit.Day).Days(Day(1990, 1, 1), Day(2026, 11, 20));
        Assert.Equal(Day(2026, 11, 20), days[^1]);
        Assert.True(days.Count <= 4001);
    }

    // MARK: Items

    [Fact]
    public void MissedDaysEachShowAndTodayToo()
    {
        var list = Items("- [ ] log daily food 🔁 every day 📅 2026-11-18", Day(2026, 11, 20));
        // Nov 18, 19 overdue, Nov 20 today, Nov 21 next
        Assert.Equal([Day(2026, 11, 18), Day(2026, 11, 19), Day(2026, 11, 20), Day(2026, 11, 21)], list.Select(i => i.Date!.Value));
        Assert.Equal(4, list.Select(i => i.Id).Distinct().Count());
        Assert.All(list, i =>
        {
            Assert.Equal("every day", i.Recurrence);
            Assert.False(i.IsDone);
            Assert.Equal("log daily food", i.Text);
        });
    }

    [Fact]
    public void ATickedDayDoesNotShowAgain()
    {
        var content = "- [ ] log daily food 🔁 every day 📅 2026-11-18\n- [x] log daily food 🔁 every day 📅 2026-11-19 ✅ 2026-11-19";
        var list = Items(content, Day(2026, 11, 20));
        Assert.Equal([Day(2026, 11, 18), Day(2026, 11, 20), Day(2026, 11, 21)], list.Where(i => !i.IsDone).Select(i => i.Date!.Value));
        var record = list.Single(i => i.IsDone);
        Assert.Equal("every day", record.Recurrence);
        Assert.Equal(Day(2026, 11, 19), record.DoneOn);
    }

    // MARK: Ticking

    [Fact]
    public void TickingTheOldestDayMovesTheStartOn()
    {
        var result = Checklist.ToggleLine(0, "- [ ] log daily food 🔁 every day 📅 2026-11-18", Day(2026, 11, 18), Day(2026, 11, 20));
        Assert.Equal("- [ ] log daily food 🔁 every day 📅 2026-11-19\n- [x] log daily food 🔁 every day 📅 2026-11-18 ✅ 2026-11-20", result);
        Assert.Equal([Day(2026, 11, 19), Day(2026, 11, 20), Day(2026, 11, 21)],
            Items(result, Day(2026, 11, 20)).Where(i => !i.IsDone).Select(i => i.Date!.Value));
    }

    [Fact]
    public void TickingAMiddleDayKeepsTheStart()
    {
        var result = Checklist.ToggleLine(0, "- [ ] log daily food 🔁 every day 📅 2026-11-18", Day(2026, 11, 19), Day(2026, 11, 20));
        Assert.Equal("- [ ] log daily food 🔁 every day 📅 2026-11-18\n- [x] log daily food 🔁 every day 📅 2026-11-19 ✅ 2026-11-20", result);
        Assert.Equal([Day(2026, 11, 18), Day(2026, 11, 20), Day(2026, 11, 21)],
            Items(result, Day(2026, 11, 20)).Where(i => !i.IsDone).Select(i => i.Date!.Value));
    }

    [Fact]
    public void ATickInTheEditorTicksToday()
    {
        var result = Checklist.ToggleLine(0, "- [ ] log daily food 🔁 every day 📅 2026-11-18", today: Day(2026, 11, 20));
        Assert.Contains("📅 2026-11-20 ✅ 2026-11-20", result);
        // The series is still there and still open
        Assert.StartsWith("- [ ] log daily food 🔁 every day 📅 2026-11-18\n", result);
    }

    [Fact]
    public void UntickingATickedDayOpensItAgain()
    {
        var content = "- [ ] log daily food 🔁 every day 📅 2026-11-19\n- [x] log daily food 🔁 every day 📅 2026-11-18 ✅ 2026-11-20";
        var result = Checklist.ToggleLine(1, content, today: Day(2026, 11, 20));
        Assert.Equal("- [ ] log daily food 🔁 every day 📅 2026-11-19", result);
    }

    [Fact]
    public void AnOrdinaryChecklistLineStillFlips()
    {
        Assert.Equal("- [x] call mom", Checklist.ToggleLine(0, "- [ ] call mom", today: Day(2026, 11, 20)));
        Assert.Equal("- [ ] call mom", Checklist.ToggleLine(0, "- [x] call mom", today: Day(2026, 11, 20)));
    }

    [Fact]
    public void TickingKeepsIndentOtherLinesAndLineEndings()
    {
        var content = "# Health\r\n  - [ ] log daily food 🔁 every day 📅 2026-11-20\r\nnotes\r\n";
        var result = Checklist.ToggleLine(1, content, today: Day(2026, 11, 20));
        Assert.Equal("# Health\r\n  - [ ] log daily food 🔁 every day 📅 2026-11-21\r\n  - [x] log daily food 🔁 every day 📅 2026-11-20 ✅ 2026-11-20\r\nnotes\r\n", result);
    }

    // MARK: Saving

    [Fact]
    public void SavingAddsTheMarkerAndFirstDay()
    {
        var saved = Resolved("- [ ] log daily food", null, null, Day(2026, 11, 20));
        Assert.Equal("- [ ] log daily food 🔁 every day 📅 2026-11-20", saved);
        // Saving again changes nothing, and the records of ticked days survive it
        Assert.Equal(saved, Resolved(saved, saved, Day(2026, 11, 20), Day(2026, 11, 21)));
        var ticked = "- [ ] log daily food 🔁 every day 📅 2026-11-21\n- [x] log daily food 🔁 every day 📅 2026-11-20 ✅ 2026-11-20";
        Assert.Equal(ticked, Resolved(ticked, ticked, Day(2026, 11, 20), Day(2026, 11, 21)));
    }

    [Fact]
    public void WeekdayWordsAreNotReadAsADate()
    {
        // 2026-11-18 is a Wednesday; "every monday" starts on the next Monday, not "monday" as a one-off date
        Assert.Equal("- [ ] gym every monday 🔁 every monday 📅 2026-11-23", Resolved("- [ ] gym every monday", null, null, Day(2026, 11, 18)));
    }

    [Fact]
    public void ARecordOfATickedDayKeepsItsRuleWhenItsMarkersAreWritten()
    {
        // A ticked copy typed or pasted without its ✅ day gets one, and the rule stays in the line
        var saved = Resolved("- [x] log daily food 🔁 every day 📅 2026-11-19", null, null, Day(2026, 11, 20));
        Assert.Equal("- [x] log daily food 🔁 every day 📅 2026-11-19 ✅ 2026-11-20", saved);
    }

    [Fact]
    public void TheStoreTicksOneDayAndKeepsTheSeries()
    {
        using var temp = new TempStore();
        var today = AgendaExtractor.DayOf(DateTimeOffset.UtcNow, TempStore.Kolkata);
        var note = temp.Store.CreateNote("Health", "- [ ] log daily food");
        Assert.Equal($"- [ ] log daily food 🔁 every day 📅 {today:yyyy-MM-dd}", note.Content);

        var item = temp.Store.AgendaItemsFor(note).First(i => i.Date == today);
        temp.Store.ToggleChecklistItem(note.Id, item.LineIndex, item.Date);

        var saved = temp.Open().Notes.Single();
        Assert.Equal(
            $"- [ ] log daily food 🔁 every day 📅 {today.AddDays(1):yyyy-MM-dd}\n- [x] log daily food 🔁 every day 📅 {today:yyyy-MM-dd} ✅ {today:yyyy-MM-dd}",
            saved.Content);
        // Tomorrow is still to do
        Assert.Contains(temp.Store.AgendaItemsFor(saved), i => !i.IsDone && i.Date == today.AddDays(1) && i.Recurrence == "every day");
    }

    [Fact]
    public void TheCaretStaysInTheWordsWhenTheRuleIsWritten()
    {
        var old = "- [ ] log daily food\nnext line";
        var updated = "- [ ] log daily food 🔁 every day 📅 2026-11-20\nnext line";
        Assert.Equal(20, AgendaExtractor.MappedOffset(20, old, updated));
        Assert.Equal(updated.IndexOf("line", StringComparison.Ordinal), AgendaExtractor.MappedOffset(old.IndexOf("line", StringComparison.Ordinal), old, updated));
    }

    // MARK: Dashboard

    [Fact]
    public void OldMissedDaysFoldIntoOneCount()
    {
        var now = Day(2026, 11, 30);
        var note = new Note { Title = "Food", Content = "- [ ] log daily food 🔁 every day 📅 2026-11-01", UpdatedAt = Noon(now) };
        var dashboard = Dashboard.Build([note], AgendaExtractor.Items(note, TempStore.Kolkata, Noon(now)), now);
        // 29 days overdue (Nov 1 to 29): the last 7 stay, 22 fold
        Assert.Equal(Dashboard.RecentRepeatDays, dashboard.Overdue.Count);
        Assert.Equal(22, dashboard.EarlierRepeats.Single().Count);
        Assert.Equal("log daily food", dashboard.EarlierRepeats.Single().Text);
        Assert.Equal(Day(2026, 11, 23), dashboard.Overdue[0].Date);
    }
}
