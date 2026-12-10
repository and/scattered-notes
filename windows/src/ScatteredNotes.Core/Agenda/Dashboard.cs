using System.Globalization;
using ScatteredNotes.Core.Models;

namespace ScatteredNotes.Core.Agenda;

/// <summary>What the dashboard shows, worked out from every note's agenda items. Same rules as the Mac app.</summary>
public sealed class Dashboard
{
    public const int UpcomingDays = 14;

    public required DateOnly Today { get; init; }
    /// <summary>How many missed days of one repeating to-do show in <see cref="Overdue"/>; older ones are counted in <see cref="EarlierRepeats"/>.</summary>
    public const int RecentRepeatDays = 7;

    /// <summary>Open to-dos dated before today, oldest first.</summary>
    public required List<AgendaItem> Overdue { get; init; }
    /// <summary>
    /// Days of a repeating to-do older than the last <see cref="RecentRepeatDays"/>, left out of
    /// <see cref="Overdue"/> so a to-do missed for a month is not a month of rows. By the to-do's words.
    /// </summary>
    public List<(Note Note, string Text, int Count)> EarlierRepeats { get; init; } = [];
    /// <summary>Everything dated today, open items first.</summary>
    public required List<AgendaItem> DueToday { get; init; }
    /// <summary>Open items in the next <see cref="UpcomingDays"/> days, grouped by day.</summary>
    public required List<(DateOnly Day, List<AgendaItem> Items)> Upcoming { get; init; }
    /// <summary>Open to-dos without a date, grouped by note, most recently updated note first.</summary>
    public required List<(Note Note, List<AgendaItem> Items)> UndatedTodos { get; init; }
    public required int OpenTodoCount { get; init; }
    /// <summary>Ticked items the sections above do not show, newest tick first; ones with no <c>✅</c> day come last.</summary>
    public required List<AgendaItem> Completed { get; init; }

    public int DueTodayOpenCount => DueToday.Count(i => !i.IsDone);
    public int UpcomingCount => Upcoming.Sum(g => g.Items.Count);
    public bool IsEmpty => Overdue.Count == 0 && DueToday.Count == 0 && Upcoming.Count == 0 && UndatedTodos.Count == 0;

    public static Dashboard Build(IReadOnlyList<Note> notes, IReadOnlyList<AgendaItem> items, DateOnly today)
    {
        var notesById = notes.ToDictionary(n => n.Id);
        var end = today.AddDays(UpcomingDays + 1);
        var allOverdue = items.Where(i => i.IsTodo && !i.IsDone && i.Date < today).OrderBy(i => i.Date).ToList();
        // Keep the last days of each repeating to-do; count the older ones
        var repeatCount = allOverdue.Where(i => i.Recurrence is not null).GroupBy(i => (i.NoteId, i.LineIndex)).ToDictionary(g => g.Key, g => g.Count());
        var skipped = new Dictionary<(Guid, int), int>();
        var overdue = new List<AgendaItem>();
        foreach (var item in allOverdue)
        {
            var key = (item.NoteId, item.LineIndex);
            if (item.Recurrence is not null && repeatCount[key] - skipped.GetValueOrDefault(key) > RecentRepeatDays)
                skipped[key] = skipped.GetValueOrDefault(key) + 1;
            else
                overdue.Add(item);
        }
        return new Dashboard
        {
            Today = today,
            Overdue = overdue,
            EarlierRepeats = skipped
                .Where(s => notesById.ContainsKey(s.Key.Item1))
                .Select(s => (notesById[s.Key.Item1], allOverdue.First(i => (i.NoteId, i.LineIndex) == s.Key).Text, s.Value))
                .OrderBy(e => e.Item2, StringComparer.Ordinal)
                .ToList(),
            DueToday = items.Where(i => i.Date == today).OrderBy(i => i.IsDone).ToList(),
            Upcoming = items
                .Where(i => i.Date is { } d && d > today && d < end && !i.IsDone)
                .GroupBy(i => i.Date!.Value)
                .OrderBy(g => g.Key)
                .Select(g => (g.Key, g.ToList()))
                .ToList(),
            UndatedTodos = items
                .Where(i => i.IsTodo && !i.IsDone && i.Date is null)
                .GroupBy(i => i.NoteId)
                .Where(g => notesById.ContainsKey(g.Key))
                .Select(g => (notesById[g.Key], g.OrderBy(i => i.LineIndex).ToList()))
                .OrderByDescending(g => g.Item1.UpdatedAt)
                .ToList(),
            OpenTodoCount = items.Count(i => i.IsTodo && !i.IsDone),
            Completed = items
                .Where(i => i.IsDone && i.Date != today)
                .OrderByDescending(i => i.DoneOn)
                .ThenByDescending(i => notesById.TryGetValue(i.NoteId, out var note) ? note.UpdatedAt : DateTimeOffset.MinValue)
                .ThenBy(i => i.NoteId)
                .ThenBy(i => i.LineIndex)
                .ToList(),
        };
    }

    /// <summary>"Tomorrow", "Yesterday", a weekday within the week, otherwise e.g. "Mon, 2 Nov".</summary>
    public static string DayLabel(DateOnly day, DateOnly today, CultureInfo? culture = null)
    {
        culture ??= CultureInfo.CurrentCulture;
        var days = day.DayNumber - today.DayNumber;
        return days switch
        {
            1 => "Tomorrow",
            -1 => "Yesterday",
            >= 2 and <= 6 => day.ToString("dddd", culture),
            _ => day.ToString("ddd, d MMM", culture),
        };
    }
}
