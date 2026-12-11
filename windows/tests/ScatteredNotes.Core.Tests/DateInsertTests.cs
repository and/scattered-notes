using System.Globalization;
using ScatteredNotes.Core.Agenda;
using ScatteredNotes.Core.Text;

namespace ScatteredNotes.Core.Tests;

public class DateInsertTests
{
    [Fact]
    public void WritesTheDayAndTimeInTheFormTheAgendaReads()
    {
        var now = new DateTime(2026, 12, 10, 14, 5, 59);
        Assert.Equal("2026-12-10", DateInsert.Text(now, withTime: false));
        Assert.Equal("2026-12-10 14:05", DateInsert.Text(now, withTime: true));
        Assert.Equal("2026-12-10 09:05", DateInsert.Text(now.AddHours(-5), withTime: true));
    }

    [Fact]
    public void TheDashboardReadsTheInsertedDateAsTheDay()
    {
        var note = new ScatteredNotes.Core.Models.Note { Content = "dentist " + DateInsert.Text(new DateTime(2026, 12, 14, 9, 30, 0), withTime: true) };
        var item = Assert.Single(AgendaExtractor.Items(note, TempStore.Kolkata, new DateTimeOffset(2026, 12, 10, 9, 0, 0, TimeSpan.FromHours(5.5))));
        Assert.Equal(new DateOnly(2026, 12, 14), item.Date);
    }

    [Fact]
    public void IsTheSameWhateverTheRegion()
    {
        var before = CultureInfo.CurrentCulture;
        try
        {
            foreach (var name in new[] { "ar-SA", "th-TH", "fa-IR", "de-DE", "en-US" })
            {
                CultureInfo.CurrentCulture = new CultureInfo(name);
                Assert.Equal("2026-12-10 14:05", DateInsert.Text(new DateTime(2026, 12, 10, 14, 5, 0), withTime: true));
            }
        }
        finally
        {
            CultureInfo.CurrentCulture = before;
        }
    }
}
