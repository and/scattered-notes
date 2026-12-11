using System.Globalization;

namespace ScatteredNotes.Core.Text;

/// <summary>
/// The text the Insert items write where the cursor is: today's date, or the date and the time. The same as the
/// Mac app's <c>DateInsert</c>.
/// </summary>
public static class DateInsert
{
    /// <summary>
    /// <c>2026-12-10</c>, or with <paramref name="withTime"/> <c>2026-12-10 14:05</c>: the form the agenda reads
    /// as a day, in the 24-hour clock, the same whatever the computer's region is set to.
    /// </summary>
    public static string Text(DateTime localNow, bool withTime) =>
        localNow.ToString(withTime ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd", CultureInfo.InvariantCulture);
}
