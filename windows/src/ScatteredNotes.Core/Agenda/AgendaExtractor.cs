using System.Globalization;
using System.Text.RegularExpressions;
using ScatteredNotes.Core.Models;
using ScatteredNotes.Core.Text;

namespace ScatteredNotes.Core.Agenda;

/// <summary>A line pulled out of a note for the dashboard: a checklist item, a dated plan, or both.</summary>
public sealed record AgendaItem(
    Guid NoteId,
    int LineIndex,
    string Text,
    bool IsTodo,
    bool IsDone,
    DateOnly? Date,
    DateOnly WrittenOn,
    DateOnly? DoneOn,
    // The rule of a repeating to-do ("every day"), on each of its days and on the record of a ticked day
    string? Recurrence = null)
{
    /// <summary>A repeating to-do has one item for each day, so its id holds the day.</summary>
    public string Id => Recurrence is not null && !IsDone && Date is { } day
        ? $"{Note.FormatId(NoteId)}-{LineIndex}-{day.DayNumber}"
        : $"{Note.FormatId(NoteId)}-{LineIndex}";
}

/// <summary>
/// Scans note content for checklist lines, plain lines that read as plans (see <see cref="IsPlannedAction"/>),
/// and lines that mention a day. Recognised (case-insensitive):
/// <c>2026-10-28</c> (optionally with <c>@</c>), today, tonight, tomorrow, weekday names and
/// "next friday", "next week", "day after tomorrow", "in 3 days", "in 2 weeks", "the day after" (one day
/// after the closest dated line above), and month plus day such as "oct 28", "28 october", "Oct 28th".
///
/// Relative words resolve against the day the line was written. The app writes that day into the line when
/// the note is saved (see <see cref="ResolvingDates"/>), as <c>📅 2026-10-28</c> for the day a line refers to
/// and <c>✅ 2026-10-28</c> for the day it was ticked, the markers the Obsidian Tasks plugin uses. A line
/// without a <c>📅</c> marker, e.g. one written in another editor, resolves against the note's last update.
///
/// A to-do that repeats (see <see cref="Recurrence"/>) carries its rule as <c>🔁 every day</c> and the first day
/// still open as <c>📅</c>. It is one item for each of its days not yet ticked; a ticked day is a ticked copy
/// of the line with that day. The Mac app reads and writes the same lines.
/// </summary>
public static class AgendaExtractor
{
    /// <param name="now">The moment to count a repeating to-do's days up to; the present when left out.</param>
    public static List<AgendaItem> Items(Note note, TimeZoneInfo? timeZone = null, DateTimeOffset? now = null)
    {
        timeZone ??= TimeZoneInfo.Local;
        var reference = DayOf(note.UpdatedAt, timeZone);
        var today = DayOf(now ?? DateTimeOffset.UtcNow, timeZone);
        var result = new List<AgendaItem>();
        DateOnly? previous = null;

        var lines = LineText.Split(note.Content);
        // In a log note the time at the start of a line is when it was written, not a day it plans for
        var isLog = LogNotes.IsLog(note);
        var texts = lines.Select(l => LineText.TrimWhitespace(isLog ? LogNotes.WithoutStamp(l.Text) : l.Text)).ToList();
        var ticked = TickedDays(texts);
        for (var index = 0; index < lines.Count; index++)
        {
            var trimmed = texts[index];
            // A row of a table is data, not something planned (`| Delivery | 2026-11-19 | 0 |`)
            if (trimmed.Length == 0 || trimmed.StartsWith('#') || trimmed.StartsWith('|')) continue;

            var checklist = Checklist.State(trimmed);
            // A log records what happened, so its sentences ("bought 1 TECHM today", "check the fills") aren't plans:
            // only a checkbox puts a log line on the Dashboard
            if (isLog && checklist is null) continue;
            var marks = Markers(trimmed);

            // A repeating to-do is one item for each of its days not yet ticked
            if (checklist != true && SeriesRule(trimmed) is { } rule)
            {
                var series = DisplayText(trimmed);
                if (series.Length == 0) continue;
                var start = marks.Due ?? rule.FirstDay(reference);
                var done = ticked.GetValueOrDefault(series) ?? [];
                var days = rule.Days(start, today).Where(d => !done.Contains(d)).ToList();
                if (rule.Next(today, start) is { } upcoming && !done.Contains(upcoming)) days.Add(upcoming);
                foreach (var day in days)
                    result.Add(new AgendaItem(note.Id, index, series, true, false, day, reference, null, rule.Text));
                if (days.Count > 0) previous = days[0];
                continue;
            }

            // A line that is only a picture is not something to do or a plan
            var words = WithoutLinks(WithoutMarkers(trimmed));
            if (string.IsNullOrWhiteSpace(words)) continue;
            var date = marks.Due ?? ParseDate(words, reference, previous);
            if (date is not null) previous = date;

            var text = DisplayText(trimmed);
            if (text.Length == 0) continue;
            var isTodo = checklist is not null || IsPlannedAction(text);
            if (!isTodo && date is null) continue;
            // "Created: 2026-11-19" says something was done on that day: a completed task, not an open one
            var happened = !isTodo && IsCompletedStatement(text);

            result.Add(new AgendaItem(note.Id, index, text, isTodo || happened, checklist ?? happened, date, reference,
                checklist == true ? marks.Done : happened ? date : null,
                checklist == true ? RepeatText(trimmed) : null));
        }
        return result;
    }

    public static DateOnly DayOf(DateTimeOffset instant, TimeZoneInfo timeZone) =>
        DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(instant, timeZone).DateTime);

    private static readonly Regex DueMarker = new(@"\s*📅\s*(\d{4})-(\d{2})-(\d{2})");
    private static readonly Regex DoneMarker = new(@"\s*✅\s*(\d{4})-(\d{2})-(\d{2})");
    /// <summary><c>🔁 every day</c>: the rule of a repeating to-do, up to the next marker or the end of the line.</summary>
    private static readonly Regex RepeatMarker = new(@"\s*🔁\s*((?:(?!📅|✅|\u23F1).)*?)\s*(?=📅|✅|\u23F1|$)");

    /// <summary>The words of the <c>🔁</c> marker of a line, as written.</summary>
    public static string? RepeatText(string line)
    {
        if (!line.Contains("🔁", StringComparison.Ordinal) || RepeatMarker.Match(line) is not { Success: true } m) return null;
        var words = LineText.TrimWhitespace(m.Groups[1].Value);
        return words.Length == 0 ? null : words;
    }

    /// <summary>
    /// The rule of a repeating to-do: the one in its <c>🔁</c> marker, or else one written in plain words on a
    /// to-do line (an open checklist item, or a line that reads as something to do). null for any other line.
    /// </summary>
    public static Recurrence? SeriesRule(string trimmedLine)
    {
        if (RepeatText(trimmedLine) is { } words && Recurrence.Find(words) is { } marked) return marked;
        var text = DisplayText(trimmedLine);
        var state = Checklist.State(trimmedLine);
        if (!(state == false || (state is null && IsPlannedAction(text)))) return null;
        return Recurrence.Find(text);
    }

    /// <summary>
    /// The days already ticked for each repeating to-do: ticked lines that carry a <c>🔁</c> marker and a
    /// <c>📅</c> day, by the words of the line.
    /// </summary>
    private static Dictionary<string, HashSet<DateOnly>> TickedDays(IEnumerable<string> trimmedLines)
    {
        var result = new Dictionary<string, HashSet<DateOnly>>();
        foreach (var line in trimmedLines)
        {
            if (!line.Contains("🔁", StringComparison.Ordinal) || Checklist.State(line) != true || Markers(line).Due is not { } day) continue;
            var key = DisplayText(line);
            if (!result.TryGetValue(key, out var days)) result[key] = days = [];
            days.Add(day);
        }
        return result;
    }

    /// <summary>
    /// Ticks or unticks a repeating to-do, or null when line <paramref name="lineIndex"/> is not one (the caller
    /// then flips the box as for any line).
    ///
    /// Ticking a day writes a ticked copy of the line under it:
    /// <c>- [x] log food 🔁 every day 📅 &lt;that day&gt; ✅ &lt;today&gt;</c>, the shape the Obsidian Tasks plugin
    /// and the Mac app write. When the day is the oldest one still open, the first day on the open line moves to
    /// the next day. <paramref name="occurrence"/> is the day to tick; without it, today is ticked, or else the
    /// oldest open day. Unticking a ticked copy removes the copy, so the day is open again.
    /// </summary>
    public static string? TogglingRepeating(int lineIndex, string content, DateOnly? occurrence, DateOnly today)
    {
        var lines = LineText.Split(content);
        if (lineIndex < 0 || lineIndex >= lines.Count) return null;
        var line = lines[lineIndex].Text;
        var trimmed = LineText.TrimWhitespace(line);
        if (Checklist.State(trimmed) == true)
        {
            if (RepeatText(trimmed) is null) return null;
            var removed = lines[lineIndex];
            lines.RemoveAt(lineIndex);
            // The line before a removed last line is the last line now
            if (removed.Break.Length == 0 && lineIndex > 0) lines[lineIndex - 1] = lines[lineIndex - 1] with { Break = "" };
            return LineText.Join(lines);
        }
        if (SeriesRule(trimmed) is not { } rule) return null;

        var key = DisplayText(trimmed);
        var start = Markers(trimmed).Due ?? rule.FirstDay(today);
        var done = TickedDays(lines.Select(l => LineText.TrimWhitespace(l.Text))).GetValueOrDefault(key) ?? [];
        var open = rule.Days(start, today).Where(d => !done.Contains(d)).ToList();
        DateOnly day;
        if (occurrence is { } asked) day = asked;
        else if (open.Contains(today)) day = today;
        else if (open.Count > 0) day = open[0];
        else return content;
        if (done.Contains(day)) return content;

        var indent = line[..(line.Length - line.TrimStart(' ', '\t').Length)];
        var record = indent + "- [x] " + key + " 🔁 " + rule.Text + Marker("📅", day) + Marker("✅", today);
        var movesOn = (open.Count > 0 && open[0] == day) || (open.Count == 0 && day == start);
        var newStart = movesOn ? rule.Next(day, start) ?? start : start;
        var series = LineText.TrimEndWhitespace(WithoutMarkers(line)) + " 🔁 " + rule.Text + Marker("📅", newStart);
        var ending = lines[lineIndex].Break;
        lines[lineIndex] = new Line(series, ending.Length > 0 ? ending : LineText.DominantBreak(content));
        lines.Insert(lineIndex + 1, new Line(record, ending));
        return LineText.Join(lines);
    }

    private static DateOnly? MarkedDay(Regex regex, string line)
    {
        if (regex.Match(line) is not { Success: true } m) return null;
        int Part(int group) => int.Parse(m.Groups[group].Value, CultureInfo.InvariantCulture);
        int year = Part(1), month = Part(2), day = Part(3);
        return year >= 1 && month is >= 1 and <= 12 && day >= 1 && day <= DateTime.DaysInMonth(year, month)
            ? new DateOnly(year, month, day)
            : null;
    }

    /// <summary>The days written into a line by <c>📅</c> and <c>✅</c>.</summary>
    public static (DateOnly? Due, DateOnly? Done) Markers(string line) => (MarkedDay(DueMarker, line), MarkedDay(DoneMarker, line));

    /// <summary>Whether two texts are the same apart from the markers the app writes into lines.</summary>
    public static bool SameIgnoringMarkers(string a, string b) => a == b || WithoutMarkers(a) == WithoutMarkers(b);

    /// <summary>
    /// Where a position in <paramref name="old"/> lands in <paramref name="updated"/> when the latter is the
    /// former with date markers written into its lines: the same place in the words, so a caret typing at the
    /// end of a line stays before the marker written there, and one right after a marker stays after it.
    /// </summary>
    public static int MappedOffset(int offset, string old, string updated)
    {
        var oldMarkers = AllMarkers(old);
        var newMarkers = AllMarkers(updated);
        static bool InMarker(int index, List<Match> markers) => markers.Any(m => index >= m.Index && index < m.Index + m.Length);
        var wordsBefore = Enumerable.Range(0, Math.Min(offset, old.Length)).Count(i => !InMarker(i, oldMarkers));
        var afterMarker = oldMarkers.Any(m => m.Index + m.Length == offset);
        var words = 0;
        int? result = null;
        for (var index = 0; index <= updated.Length; index++)
        {
            if (words == wordsBefore)
            {
                result = index;
                if (!afterMarker) break;
            }
            if (index < updated.Length && !InMarker(index, newMarkers)) words++;
            if (words > wordsBefore) break;
        }
        return result ?? Math.Min(offset, updated.Length);
    }

    /// <summary>The line without its <c>📅</c> and <c>✅</c> markers.</summary>
    private static readonly Regex PictureLink = new(@"!\[[^\]\n]*\]\([^)\n]*\)", RegexOptions.Compiled);
    private static readonly Regex Link = new(@"\[([^\]\n]*)\]\([^)\n]*\)", RegexOptions.Compiled);

    /// <summary>A line as read for dates: pictures taken out and links reduced to their words, so a date in a
    /// file name (<c>![](attachments/2026-12-03-101500-a1b2.jpg)</c>) or a web address is never read as a plan.</summary>
    public static string WithoutLinks(string line) =>
        !line.Contains("](") ? line : Link.Replace(PictureLink.Replace(line, ""), "$1");

    public static string WithoutMarkers(string line)
    {
        var text = DoneMarker.Replace(DueMarker.Replace(line, ""), "");
        return text.Contains("🔁", StringComparison.Ordinal) ? RepeatMarker.Replace(text, "") : text;
    }

    /// <summary>Every marker the app writes into the lines of <paramref name="text"/>. The rule of a repeating to-do ends at its line.</summary>
    private static List<Match> AllMarkers(string text)
    {
        var markers = DueMarker.Matches(text).Concat(DoneMarker.Matches(text)).ToList();
        if (text.Contains("🔁", StringComparison.Ordinal)) markers.AddRange(RepeatMarkerInText.Matches(text));
        return markers;
    }

    private static readonly Regex RepeatMarkerInText = new(@"[ \t]*🔁[ \t]*((?:(?!📅|✅|\u23F1).)*?)[ \t]*(?=📅|✅|\u23F1|\r|\n|$)");

    private static string Marker(string symbol, DateOnly day) =>
        $" {symbol} {day.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)}";

    /// <summary>
    /// The note text with the days written into it. A line whose date comes from a relative word, such as
    /// "call the bank tomorrow", gets <c>📅</c> and the day it resolves to; a ticked checklist line gets <c>✅</c>
    /// and the day it was ticked; an unticked one loses its <c>✅</c>. Lines are matched with
    /// <paramref name="previous"/>, the text as last saved, by their words, so a line keeps its days when the
    /// editor's copy lacks the markers or the line is moved. A line already in <paramref name="previous"/>
    /// without markers counts as written at <paramref name="previousUpdatedAt"/>; any other line was written
    /// <paramref name="now"/>. Only lines that need a marker change.
    /// </summary>
    public static string ResolvingDates(
        string content, string? previous, DateTimeOffset? previousUpdatedAt, DateTimeOffset now, TimeZoneInfo? timeZone = null)
    {
        timeZone ??= TimeZoneInfo.Local;
        var today = DayOf(now, timeZone);
        var before = previousUpdatedAt is { } at ? DayOf(at, timeZone) : today;
        var known = new Dictionary<string, Queue<(DateOnly? Due, DateOnly? Done)>>();
        foreach (var raw in LineText.Split(previous ?? ""))
        {
            var line = LineText.TrimWhitespace(raw.Text);
            if (line.Length == 0 || line.StartsWith('#')) continue;
            var key = DisplayText(line);
            if (!known.TryGetValue(key, out var queue)) known[key] = queue = new();
            queue.Enqueue(Markers(line));
        }

        var lines = LineText.Split(content);
        DateOnly? previousDate = null;
        for (var index = 0; index < lines.Count; index++)
        {
            var line = LineText.TrimWhitespace(lines[index].Text);
            if (line.Length == 0 || line.StartsWith('#')) continue;
            var key = DisplayText(line);
            if (key.Length == 0) continue;
            (DateOnly? Due, DateOnly? Done)? old = known.TryGetValue(key, out var queue) && queue.Count > 0 ? queue.Dequeue() : null;
            var marks = Markers(line);

            // A repeating to-do keeps its rule and its first day in markers; its words are not read as a day
            if (Checklist.State(line) != true && SeriesRule(line) is { } rule)
            {
                var start = marks.Due ?? old?.Due ?? rule.FirstDay(old is null ? today : before);
                if (RepeatText(line) != rule.Text || marks.Due != start || marks.Done is not null)
                {
                    var series = LineText.TrimEndWhitespace(WithoutMarkers(lines[index].Text));
                    lines[index] = lines[index] with { Text = series + " 🔁 " + rule.Text + Marker("📅", start) };
                }
                previousDate = start;
                continue;
            }

            var due = marks.Due ?? old?.Due;
            DateOnly? found = null;
            if (due is null)
            {
                found = ParseDate(WithoutLinks(WithoutMarkers(line)), old is null ? today : before, previousDate, out var isRelative);
                if (found is not null && isRelative) due = found;
            }
            if ((due ?? found) is { } day) previousDate = day;

            var done = marks.Done;
            switch (Checklist.State(line))
            {
                case true: done = marks.Done ?? old?.Done ?? (old is null ? today : before); break;
                case false: done = null; break;
            }

            if (due == marks.Due && done == marks.Done) continue;
            var text = LineText.TrimEndWhitespace(WithoutMarkers(lines[index].Text));
            // The record of a ticked day of a repeating to-do keeps its rule
            if (RepeatText(lines[index].Text) is { } repeat) text += " 🔁 " + repeat;
            if (due is { } d) text += Marker("📅", d);
            if (done is { } c) text += Marker("✅", c);
            lines[index] = lines[index] with { Text = text };
        }
        return LineText.Join(lines);
    }

    private static readonly string[] DisplayPrefixes =
        ["- [ ]", "* [ ]", "- [x]", "- [X]", "* [x]", "* [X]", "- ", "* ", "+ "];

    /// <summary>Verbs that start a line written as an instruction to oneself, e.g. "fix the login bug".</summary>
    private static readonly string[] ActionVerbs =
    [
        "add", "ask", "book", "build", "buy", "call", "cancel", "check", "clean", "confirm", "contact",
        "create", "debug", "delete", "deploy", "draft", "email", "figure", "finish", "fix", "follow",
        "get", "install", "investigate", "look", "make", "move", "pay", "pick", "ping", "prepare",
        "print", "publish", "read", "refactor", "remind", "renew", "reply", "research", "review",
        "schedule", "send", "share", "ship", "sign", "study", "submit", "try", "update", "upload", "visit", "write",
        "find", "learn", "practice",
    ];

    private static readonly Regex PlannedAction = new(
        @"^(?:to-?\s?do\b"
        + @"|(?:(?:i|we)\s+(?:am\s+|are\s+)?|(?:i|we)['’](?:m|re)\s+)?"
        + @"(?:needs?\s+to|ha(?:ve|s)\s+to|must|should|remember\s+to|don['’]?t\s+forget"
        + @"|plan(?:ning)?\s+to|going\s+to|gonna|want\s+to)\s"
        + @"|(?:i|we)(?:\s+will|['’]ll)\s"
        + "|(?:" + string.Join("|", ActionVerbs) + @")\s)",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    /// <summary>
    /// Whether a plain line reads like something the writer plans to do, so it counts as a to-do without
    /// checklist syntax: it starts with an action verb ("fix the login bug"), an intent ("need to renew
    /// passport", "I'll call Sam") or "todo". Questions and lines ending in ":" are left out.
    /// </summary>
    public static bool IsPlannedAction(string text) =>
        !text.EndsWith('?') && !text.EndsWith(':') && PlannedAction.IsMatch(text);

    /// <summary>Past forms that don't end in "-ed".</summary>
    private static readonly string[] IrregularPastVerbs =
    [
        "began", "bought", "brought", "built", "caught", "chose", "did", "done", "drew", "drove", "fed", "felt",
        "found", "gave", "got", "had", "heard", "held", "kept", "knew", "led", "lent", "lost", "made", "meant",
        "met", "paid", "ran", "said", "sang", "sat", "saw", "sent", "slept", "sold", "spent", "spoke", "stood",
        "taught", "thought", "told", "took", "understood", "went", "woke", "won", "wore", "wrote", "written",
    ];

    /// <summary>Words ending in "-ed" that aren't a verb's past form.</summary>
    private static readonly string[] NotPastVerbs = ["hundred", "kindred", "naked", "sacred", "wicked", "bed", "red", "shed", "wed"];

    /// <summary>A date at the start of a line, as in "2026-11-19: v1 built", which isn't part of the sentence.</summary>
    private static readonly Regex LeadingDate = new(@"^\s*@?\d{4}-\d{2}-\d{2}\s*[:\-–—]?\s*", RegexOptions.CultureInvariant);

    private static readonly Regex Word = new(@"[\p{L}\p{N}'’]+", RegexOptions.CultureInvariant);

    /// <summary>Words after which a past form isn't the sentence's verb: "meeting with shared team", "to be signed".</summary>
    private static readonly HashSet<string> NotBeforeVerb =
    [
        "a", "an", "the", "with", "of", "for", "in", "on", "at", "by", "from", "about", "and", "or",
        "to", "be", "been", "being", "will", "would", "should", "must", "can", "could", "may", "might",
        "need", "needs", "want", "wants", "get", "gets",
    ];

    /// <summary>
    /// Whether a plain line states that something was done: a verb's past form among its first three words, after
    /// a date that starts the line. "Created: 2026-11-19", "2026-11-19: v1 built", "Static IP registered" and
    /// "Report was sent" count. Words ending in "eed" (need, feed, speed) don't, nor a past form after words such
    /// as "with" or "to", nor questions. Lines that read as plans are to-dos before this is asked.
    /// </summary>
    public static bool IsCompletedStatement(string text)
    {
        if (text.TrimEnd().EndsWith('?')) return false;
        var words = Word.Matches(LeadingDate.Replace(text, "", 1)).Take(3).Select(m => m.Value.ToLowerInvariant()).ToList();
        for (var i = 0; i < words.Count; i++)
        {
            if (i > 0 && NotBeforeVerb.Contains(words[i - 1])) continue;
            if (IsPastForm(words[i])) return true;
        }
        return false;
    }

    private static bool IsPastForm(string word) =>
        IrregularPastVerbs.Contains(word) ||
        (word.Length >= 5 && word.EndsWith("ed", StringComparison.Ordinal) && !word.EndsWith("eed", StringComparison.Ordinal)
            && !NotPastVerbs.Contains(word) && word.All(char.IsLetter));

    private static readonly Regex IsoDateToken = new(@"\s*@?\b\d{4}-\d{2}-\d{2}\b");

    public static string DisplayText(string line)
    {
        var text = WithoutMarkers(line);
        foreach (var prefix in DisplayPrefixes)
        {
            if (!text.StartsWith(prefix, StringComparison.Ordinal)) continue;
            text = text[prefix.Length..];
            break;
        }
        // An explicit @2026-10-28 marker is metadata; the dashboard shows the date separately
        var match = IsoDateToken.Match(text);
        if (match.Success && match.Value.Contains('@')) text = text.Remove(match.Index, match.Length);
        return LineText.TrimWhitespace(text);
    }

    private static readonly string[] Months =
        ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];

    private const string MonthPattern =
        "(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)";

    private static readonly string[] Weekdays =
        ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"];

    private const RegexOptions Options = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;
    private static readonly Regex Iso = new(@"\b(\d{4})-(\d{2})-(\d{2})\b");
    private static readonly Regex MonthDay = new(@"\b" + MonthPattern + @"\.?\s+(\d{1,2})(?:st|nd|rd|th)?\b", Options);
    private static readonly Regex DayMonth = new(@"\b(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?" + MonthPattern + @"\b", Options);
    private static readonly Regex Relative = new(@"\b(today|tonight|tomorrow)\b", Options);
    private static readonly Regex Weekday = new(@"\b(next\s+)?(sunday|monday|tuesday|wednesday|thursday|friday|saturday)\b", Options);
    private static readonly Regex DayOfMonth = new(@"\b(\d{1,2})(?:st|nd|rd|th)?\s+of\s+(?:the\s+)?(next|this)\s+month\b", Options);
    private static readonly Regex EndOfMonth = new(@"\bend\s+of\s+(?:the\s+)?(next\s+|this\s+)?month\b", Options);
    private static readonly Regex TheOrdinal = new(@"\bthe\s+(\d{1,2})(?:st|nd|rd|th)\b", Options);
    private static readonly Regex DayAfterTomorrow = new(@"\bday\s+after\s+tomorrow\b", Options);
    private static readonly Regex DayAfter = new(@"\bday\s+after\b", Options);
    private static readonly Regex InInterval = new(@"\bin\s+(\d{1,3})\s+(day|week)s?\b", Options);
    private static readonly Regex NextWeek = new(@"\bnext\s+week\b", Options);

    public static DateOnly? ParseDate(string line, DateOnly reference, DateOnly? previous = null) =>
        ParseDate(line, reference, previous, out _);

    /// <summary>
    /// The day a line refers to. <paramref name="isRelative"/> says whether it depends on when the line was
    /// written ("tomorrow", "friday") rather than being fixed ("2026-10-28", "oct 28").
    /// </summary>
    public static DateOnly? ParseDate(string line, DateOnly reference, DateOnly? previous, out bool isRelative)
    {
        isRelative = false;
        static int? Number(Group group) =>
            int.TryParse(group.Value, NumberStyles.None, CultureInfo.InvariantCulture, out var n) ? n : null;

        if (Iso.Match(line) is { Success: true } iso &&
            Number(iso.Groups[1]) is { } year && Number(iso.Groups[2]) is { } month && Number(iso.Groups[3]) is { } day &&
            year >= 1 && month is >= 1 and <= 12 && day >= 1 && day <= DateTime.DaysInMonth(year, month))
        {
            return new DateOnly(year, month, day);
        }

        if (MonthDay.Match(line) is { Success: true } md &&
            ResolveMonthDay(md.Groups[1].Value, Number(md.Groups[2]), reference) is { } monthDay)
        {
            return monthDay;
        }

        if (DayMonth.Match(line) is { Success: true } dm &&
            ResolveMonthDay(dm.Groups[2].Value, Number(dm.Groups[1]), reference) is { } dayMonth)
        {
            return dayMonth;
        }

        // "22nd of the next month", "22 of this month"
        if (DayOfMonth.Match(line) is { Success: true } dom && Number(dom.Groups[1]) is { } domDay &&
            InMonth(domDay, dom.Groups[2].Value.Equals("next", StringComparison.OrdinalIgnoreCase) ? 1 : 0, reference) is { } domDate)
        {
            return AsRelative(domDate, out isRelative);
        }

        // "end of the month", "end of next month"
        if (EndOfMonth.Match(line) is { Success: true } eom)
        {
            var ahead = eom.Groups[1].Value.StartsWith("next", StringComparison.OrdinalIgnoreCase) ? 1 : 0;
            var target = new DateOnly(reference.Year, reference.Month, 1).AddMonths(ahead);
            return AsRelative(new DateOnly(target.Year, target.Month, DateTime.DaysInMonth(target.Year, target.Month)), out isRelative);
        }

        // "on the 22nd": the next such day of a month, today included
        if (TheOrdinal.Match(line) is { Success: true } ord && Number(ord.Groups[1]) is { } ordDay)
        {
            for (var ahead = 0; ahead <= 2; ahead++)
            {
                if (InMonth(ordDay, ahead, reference) is { } date && date >= reference) return AsRelative(date, out isRelative);
            }
        }

        if (DayAfterTomorrow.IsMatch(line)) return AsRelative(reference.AddDays(2), out isRelative);

        // "the day after" continues from the dated line above, e.g. "buy milk today" then "bake the day after"
        if (DayAfter.IsMatch(line)) return AsRelative((previous ?? reference).AddDays(1), out isRelative);

        if (InInterval.Match(line) is { Success: true } interval && Number(interval.Groups[1]) is { } count)
        {
            var isWeek = interval.Groups[2].Value.Equals("week", StringComparison.OrdinalIgnoreCase);
            return AsRelative(reference.AddDays(isWeek ? count * 7 : count), out isRelative);
        }

        if (Relative.Match(line) is { Success: true } relative)
        {
            var isTomorrow = relative.Groups[1].Value.Equals("tomorrow", StringComparison.OrdinalIgnoreCase);
            return AsRelative(reference.AddDays(isTomorrow ? 1 : 0), out isRelative);
        }

        if (Weekday.Match(line) is { Success: true } weekday)
        {
            var target = Array.IndexOf(Weekdays, weekday.Groups[2].Value.ToLowerInvariant());
            var offset = (target - (int)reference.DayOfWeek + 7) % 7;
            if (weekday.Groups[1].Success) offset += 7;
            return AsRelative(reference.AddDays(offset), out isRelative);
        }

        if (NextWeek.IsMatch(line)) return AsRelative(reference.AddDays(7), out isRelative);

        return null;
    }

    private static DateOnly AsRelative(DateOnly day, out bool isRelative)
    {
        isRelative = true;
        return day;
    }

    /// <summary>The day of the month <paramref name="monthsAhead"/> months after the one <paramref name="reference"/> is in; null when the month has no such day.</summary>
    private static DateOnly? InMonth(int day, int monthsAhead, DateOnly reference)
    {
        var month = new DateOnly(reference.Year, reference.Month, 1).AddMonths(monthsAhead);
        return day >= 1 && day <= DateTime.DaysInMonth(month.Year, month.Month) ? new DateOnly(month.Year, month.Month, day) : null;
    }

    private static DateOnly? ResolveMonthDay(string month, int? day, DateOnly reference)
    {
        var monthIndex = Array.IndexOf(Months, month.ToLowerInvariant()[..3]);
        if (day is not { } d || d < 1 || monthIndex < 0) return null;
        if (d > DateTime.DaysInMonth(reference.Year, monthIndex + 1)) return null;
        var date = new DateOnly(reference.Year, monthIndex + 1, d);
        // A date more than six months before the line was written most likely means next year
        return date < reference.AddMonths(-6) ? date.AddYears(1) : date;
    }
}
