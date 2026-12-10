using System.Text.RegularExpressions;

namespace ScatteredNotes.Core.Storage;

/// <summary>
/// Reads the keyboard shortcuts GNOME itself uses, as <c>gsettings list-recursively</c> prints them, to tell
/// whether a shortcut the person picked is already taken there. GNOME's own shortcut wins over a custom one
/// on the same keys, so such a shortcut would be set and then do nothing.
/// </summary>
public static partial class GnomeBindings
{
    /// <summary>The schemas that hold GNOME's own shortcuts.</summary>
    public static readonly IReadOnlyList<string> Schemas =
    [
        "org.gnome.desktop.wm.keybindings",
        "org.gnome.shell.keybindings",
        "org.gnome.mutter.keybindings",
        "org.gnome.mutter.wayland.keybindings",
        "org.gnome.settings-daemon.plugins.media-keys",
    ];

    [GeneratedRegex(@"'((?:[^'\\]|\\.)*)'")]
    private static partial Regex QuotedString();

    [GeneratedRegex(@"<([^<>]+)>")]
    private static partial Regex Modifier();

    /// <summary>
    /// The setting that uses <paramref name="accelerator"/>, such as "org.gnome.shell.keybindings
    /// toggle-message-tray", or null when none does.
    /// </summary>
    /// <param name="listing">What <c>gsettings list-recursively &lt;schema&gt;</c> printed: a schema, a key and a value on each line.</param>
    public static string? UsedBy(string listing, string accelerator)
    {
        if (Normalized(accelerator) is not { } wanted) return null;
        foreach (var line in listing.Split('\n'))
        {
            var parts = line.Trim().Split(' ', 3, StringSplitOptions.RemoveEmptyEntries);
            // Shortcuts are lists of strings; other settings (a number, a single path) are not looked at
            if (parts.Length < 3 || !(parts[2].StartsWith('[') || parts[2].StartsWith("@as", StringComparison.Ordinal))) continue;
            foreach (Match match in QuotedString().Matches(parts[2]))
            {
                if (Normalized(match.Groups[1].Value) == wanted) return $"{parts[0]} {parts[1]}";
            }
        }
        return null;
    }

    /// <summary>
    /// An accelerator such as "&lt;Primary&gt;&lt;Alt&gt;N" in one spelling, so two that mean the same keys
    /// compare equal: the modifiers in a fixed order under one name each, the key in lower case. null for text
    /// that is no accelerator (an empty string, a path).
    /// </summary>
    public static string? Normalized(string accelerator)
    {
        var modifiers = new SortedSet<string>(StringComparer.Ordinal);
        foreach (Match match in Modifier().Matches(accelerator))
        {
            modifiers.Add(match.Groups[1].Value.ToLowerInvariant() switch
            {
                "primary" or "control" or "ctrl" or "ctl" => "control",
                "alt" or "mod1" => "alt",
                "super" or "mod4" => "super",
                "shift" or "shft" => "shift",
                var other => other,
            });
        }
        var key = Modifier().Replace(accelerator, "").Trim();
        if (key.Length == 0 || key.Contains('/') || key.Contains(' ')) return null;
        return string.Concat(modifiers.Select(m => $"<{m}>")) + key.ToLowerInvariant();
    }
}
