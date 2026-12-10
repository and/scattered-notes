using System.Globalization;
using System.Text.RegularExpressions;

namespace ScatteredNotes.Core.Agenda;

/// <summary>
/// How often a to-do repeats: "every day", "every 3 days", "every weekday", "every monday and thursday",
/// "every 2 weeks", "every month", "every year". The same rules, words and results as the Mac app's
/// <c>Recurrence</c>, so a repeating to-do reads the same on every device.
///
/// A person writes it in plain words anywhere on a to-do line ("log daily food", "water plants every
/// 3 days"); <see cref="Find"/> reads those words. The app then writes the rule into the line as
/// <c>🔁 every day</c>, and reads that back through the same patterns.
/// </summary>
public sealed record Recurrence
{
    public enum RepeatUnit { Day, Week, Month, Year }

    public RepeatUnit Unit { get; }
    /// <summary>Every <c>Interval</c> days, weeks, months or years.</summary>
    public int Interval { get; }
    /// <summary>For a weekly rule that names days, those days numbered as on the Mac (1 is Sunday), sorted.</summary>
    public IReadOnlyList<int> Weekdays { get; }

    public Recurrence(RepeatUnit unit, int interval = 1, IEnumerable<int>? weekdays = null)
    {
        Unit = unit;
        Interval = Math.Max(1, interval);
        Weekdays = (weekdays ?? []).Distinct().Order().ToList();
    }

    public bool Equals(Recurrence? other) =>
        other is not null && Unit == other.Unit && Interval == other.Interval && Weekdays.SequenceEqual(other.Weekdays);

    public override int GetHashCode() => HashCode.Combine(Unit, Interval, Weekdays.Count);

    // MARK: Text

    private static readonly string[] DayNames = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"];

    private static readonly Dictionary<string, int> WeekdayNumbers = new()
    {
        ["sunday"] = 1, ["sun"] = 1, ["monday"] = 2, ["mon"] = 2, ["tuesday"] = 3, ["tues"] = 3, ["tue"] = 3,
        ["wednesday"] = 4, ["wed"] = 4, ["thursday"] = 5, ["thurs"] = 5, ["thur"] = 5, ["thu"] = 5,
        ["friday"] = 6, ["fri"] = 6, ["saturday"] = 7, ["sat"] = 7,
    };

    /// <summary>The rule as the app writes it into a line. <see cref="Find"/> of it gives the same rule back.</summary>
    public string Text
    {
        get
        {
            switch (Unit)
            {
                case RepeatUnit.Day: return Interval == 1 ? "every day" : $"every {Interval} days";
                case RepeatUnit.Week:
                    if (Weekdays.SequenceEqual([2, 3, 4, 5, 6])) return "every weekday";
                    if (Weekdays.SequenceEqual([1, 7])) return "every weekend";
                    if (Weekdays.Count > 0)
                    {
                        // Monday first, as the week is read
                        var ordered = Weekdays.OrderBy(d => (d + 5) % 7).Select(d => DayNames[d - 1]).ToList();
                        if (ordered.Count == 1) return $"every {ordered[0]}";
                        return "every " + string.Join(", ", ordered.Take(ordered.Count - 1)) + " and " + ordered[^1];
                    }
                    return Interval == 1 ? "every week" : $"every {Interval} weeks";
                case RepeatUnit.Month: return Interval == 1 ? "every month" : $"every {Interval} months";
                default: return Interval == 1 ? "every year" : $"every {Interval} years";
            }
        }
    }

    // MARK: Reading words

    private const string NamePattern = "(?:monday|mon|tuesday|tues|tue|wednesday|wed|thursday|thurs|thur|thu|friday|fri|saturday|sat|sunday|sun)s?";

    private static Regex Pattern(string pattern) => new(pattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    private static readonly Regex EveryOther = Pattern(@"\bevery\s+(?:other|second)\s+(day|week|month|year)\b");
    private static readonly Regex EveryN = Pattern(@"\bevery\s+(\d{1,3})\s+(day|week|month|year)s?\b");
    private static readonly Regex EveryUnit = Pattern(@"\b(?:every|each)\s+(day|week|month|year)\b|\b(everyday)\b");
    private static readonly Regex EveryWeekday = Pattern(@"\bevery\s+weekdays?\b");
    private static readonly Regex EveryWeekend = Pattern(@"\bevery\s+weekends?\b");
    private static readonly Regex EveryNames = Pattern(@"\bevery\s+(" + NamePattern + @"(?:\s*(?:,|&|\band\b)\s*" + NamePattern + @")*)\b");
    private static readonly Regex EveryPartOfDay = Pattern(@"\bevery\s+(?:morning|afternoon|evening|night)\b");
    private static readonly Regex Adverb = Pattern(@"\b(daily|weekly|monthly|yearly|annually|fortnightly|bi-?weekly)\b");
    private static readonly Regex NameInList = Pattern(NamePattern);

    private static RepeatUnit UnitOf(string word) => word.ToLowerInvariant() switch
    {
        "week" => RepeatUnit.Week,
        "month" => RepeatUnit.Month,
        "year" => RepeatUnit.Year,
        _ => RepeatUnit.Day,
    };

    /// <summary>
    /// The rule written in plain words somewhere in <paramref name="text"/>, or null. "log daily food" is every
    /// day, "water plants every 3 days" is every 3 days, "gym every monday and thursday" is those two days.
    /// </summary>
    public static Recurrence? Find(string text)
    {
        if (text.Length < 5) return null;
        if (EveryOther.Match(text) is { Success: true } other) return new Recurrence(UnitOf(other.Groups[1].Value), 2);
        if (EveryN.Match(text) is { Success: true } n &&
            int.TryParse(n.Groups[1].Value, NumberStyles.None, CultureInfo.InvariantCulture, out var count) && count >= 1)
            return new Recurrence(UnitOf(n.Groups[2].Value), count);
        if (EveryUnit.Match(text) is { Success: true } unit)
            return new Recurrence(UnitOf(unit.Groups[1].Success ? unit.Groups[1].Value : "day"));
        if (EveryWeekday.IsMatch(text)) return new Recurrence(RepeatUnit.Week, weekdays: [2, 3, 4, 5, 6]);
        if (EveryWeekend.IsMatch(text)) return new Recurrence(RepeatUnit.Week, weekdays: [1, 7]);
        if (EveryNames.Match(text) is { Success: true } names)
        {
            var days = new List<int>();
            foreach (Match match in NameInList.Matches(names.Groups[1].Value))
            {
                var word = match.Value.ToLowerInvariant();
                if (!WeekdayNumbers.ContainsKey(word) && word.EndsWith('s')) word = word[..^1];
                if (WeekdayNumbers.TryGetValue(word, out var number)) days.Add(number);
            }
            if (days.Count > 0) return new Recurrence(RepeatUnit.Week, weekdays: days);
        }
        if (EveryPartOfDay.IsMatch(text)) return new Recurrence(RepeatUnit.Day);
        if (Adverb.Match(text) is { Success: true } adverb)
        {
            return adverb.Groups[1].Value.ToLowerInvariant() switch
            {
                "daily" => new Recurrence(RepeatUnit.Day),
                "weekly" => new Recurrence(RepeatUnit.Week),
                "monthly" => new Recurrence(RepeatUnit.Month),
                "fortnightly" or "biweekly" or "bi-weekly" => new Recurrence(RepeatUnit.Week, 2),
                _ => new Recurrence(RepeatUnit.Year),
            };
        }
        return null;
    }

    // MARK: Days

    /// <summary>The day's number as the Mac counts weekdays: 1 is Sunday.</summary>
    private static int Weekday(DateOnly day) => (int)day.DayOfWeek + 1;

    /// <summary>The first day on or after <paramref name="day"/> the rule falls on. Only a rule that names weekdays can skip days.</summary>
    public DateOnly FirstDay(DateOnly day)
    {
        if (Unit != RepeatUnit.Week || Weekdays.Count == 0) return day;
        for (var offset = 0; offset < 7; offset++)
        {
            var candidate = day.AddDays(offset);
            if (Weekdays.Contains(Weekday(candidate))) return candidate;
        }
        return day;
    }

    /// <summary>
    /// The days from <paramref name="start"/> through <paramref name="end"/> the rule falls on, oldest first.
    /// <paramref name="start"/> is the first day of the series: every step is counted from it, so "every 3 days"
    /// keeps its rhythm. Bounded, so a series started years ago cannot make a huge list.
    /// </summary>
    public List<DateOnly> Days(DateOnly start, DateOnly end)
    {
        var result = new List<DateOnly>();
        if (start > end) return result;
        const int limit = 4000;

        if (Unit == RepeatUnit.Week && Weekdays.Count > 0)
        {
            var day = start;
            var steps = 0;
            // Counting from the series start, only the most recent days matter for a very old series
            if (end.DayNumber - start.DayNumber > limit) day = end.AddDays(-limit);
            while (day <= end && steps < limit + 7)
            {
                if (Weekdays.Contains(Weekday(day))) result.Add(day);
                if (day == DateOnly.MaxValue) break;
                day = day.AddDays(1);
                steps++;
            }
            return result;
        }

        var step = Unit == RepeatUnit.Week ? Interval * 7 : Interval;
        var k = 0;
        // Skip ahead for an old series so only the last `limit` steps are walked
        if (Unit is RepeatUnit.Day or RepeatUnit.Week)
        {
            var steps = (end.DayNumber - start.DayNumber) / step;
            if (steps > limit) k = steps - limit;
        }
        for (var count = 0; count < limit * 2; count++)
        {
            // Each day is counted from the start, so the end of a short month never shifts later ones
            DateOnly day;
            try
            {
                day = Unit switch
                {
                    RepeatUnit.Month => start.AddMonths(k * step),
                    RepeatUnit.Year => start.AddYears(k * step),
                    _ => start.AddDays(k * step),
                };
            }
            catch (ArgumentOutOfRangeException)
            {
                break;
            }
            if (day > end) break;
            result.Add(day);
            k++;
        }
        return result;
    }

    /// <summary>The first day after <paramref name="day"/> the rule falls on, counting from the series start <paramref name="start"/>.</summary>
    public DateOnly? Next(DateOnly day, DateOnly start)
    {
        var horizon = Unit switch
        {
            RepeatUnit.Day => Interval + 1,
            RepeatUnit.Week => Weekdays.Count == 0 ? Interval * 7 + 7 : 8,
            RepeatUnit.Month => Interval * 31 + 31,
            _ => Interval * 366 + 366,
        };
        if (DateOnly.MaxValue.DayNumber - day.DayNumber < horizon) return null;
        // A start still ahead of `day` is itself the next day
        if (start > day) return FirstDay(start);
        var after = Days(start, day.AddDays(horizon)).Where(d => d > day).ToList();
        return after.Count > 0 ? after[0] : null;
    }
}
