using System.Text.RegularExpressions;

namespace ScatteredNotes.Core.Models;

/// <summary>
/// Pictures and scans kept with the notes, as the Mac, iPhone and Android apps save them: each is a file in
/// the <c>attachments</c> folder at the top of the notes folder, and a note shows it with a Markdown image
/// link, <c>![](attachments/2026-12-03-1415-a1b2.jpg)</c>. The link is read from the top of the notes folder,
/// so moving a note to another project never breaks it.
/// </summary>
public static partial class Attachments
{
    /// <param name="Alt">The words between the square brackets.</param>
    /// <param name="Path">The file, as written in the link.</param>
    /// <param name="Index">Where the link starts in the text.</param>
    /// <param name="Length">How long the link is.</param>
    public readonly record struct Link(string Alt, string Path, int Index, int Length);

    [GeneratedRegex(@"!\[([^\]\n]*)\]\(<?([^)>\n]+?)>?\)")]
    private static partial Regex LinkPattern();

    private static readonly HashSet<string> ImageExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".jpg", ".jpeg", ".png", ".gif", ".heic", ".heif", ".webp", ".tif", ".tiff", ".bmp", ".pdf",
    };

    /// <summary>The image links in <paramref name="text"/>, in order. Links to web addresses are left out: only files kept with the notes count.</summary>
    public static List<Link> Links(string text)
    {
        var links = new List<Link>();
        if (!text.Contains("![", StringComparison.Ordinal)) return links;
        foreach (Match match in LinkPattern().Matches(text))
        {
            var path = match.Groups[2].Value.Trim(' ', '\t');
            if (path.Contains("://", StringComparison.Ordinal) || !IsImagePath(path)) continue;
            links.Add(new Link(match.Groups[1].Value, path, match.Index, match.Length));
        }
        return links;
    }

    public static bool IsImagePath(string path) => ImageExtensions.Contains(Path.GetExtension(path));

    /// <summary><paramref name="text"/> with each picture link shown as a picture sign, for a one-line preview.</summary>
    public static string WithPictureSigns(string text)
    {
        var links = Links(text);
        for (var i = links.Count - 1; i >= 0; i--) text = text.Remove(links[i].Index, links[i].Length).Insert(links[i].Index, "🖼");
        return text;
    }

    /// <summary>
    /// The file a link points to. Read from the top of the notes folder first, then, as Obsidian also allows,
    /// from the note's own folder. Never a file outside the notes folder; null when there is no such file.
    /// </summary>
    public static string? FilePath(string linkPath, string root, string? noteFolder = null)
    {
        string decoded;
        try
        {
            decoded = Uri.UnescapeDataString(linkPath);
        }
        catch (UriFormatException)
        {
            decoded = linkPath;
        }
        if (decoded.Length == 0 || decoded.StartsWith('/') || decoded.StartsWith('\\') || Path.IsPathRooted(decoded)) return null;
        try
        {
            var top = Path.GetFullPath(root);
            var inside = top.EndsWith(Path.DirectorySeparatorChar) ? top : top + Path.DirectorySeparatorChar;
            foreach (var folder in noteFolder is null ? [top] : new[] { top, noteFolder })
            {
                var file = Path.GetFullPath(Path.Combine(folder, decoded));
                if (file.StartsWith(inside, StringComparison.Ordinal) && File.Exists(file)) return file;
            }
        }
        catch (Exception e) when (e is ArgumentException or IOException or NotSupportedException or UnauthorizedAccessException)
        {
            // Not a path this system can read
        }
        return null;
    }
}
