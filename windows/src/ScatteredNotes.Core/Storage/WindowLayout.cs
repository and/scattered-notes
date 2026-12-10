using System.Text.Json.Serialization;

namespace ScatteredNotes.Core.Storage;

/// <summary>
/// How the main window was left: its size and the widths of the sidebar and the note list. Kept in the settings
/// so the window comes back as the person arranged it. Sizes are in the units the window uses, which do not
/// change with the screen's scaling.
/// </summary>
public sealed record WindowLayout
{
    public const double MinWidth = 720;
    public const double MinHeight = 420;
    private const double MinSidebar = 160;
    private const double MaxSidebar = 420;
    private const double MinList = 200;
    private const double MaxList = 640;
    /// <summary>What must stay for the note itself beside the sidebar and the list.</summary>
    private const double MinDetail = 280;

    [JsonPropertyName("width")] public double Width { get; init; } = 1200;
    [JsonPropertyName("height")] public double Height { get; init; } = 760;
    [JsonPropertyName("maximized")] public bool Maximized { get; init; }
    [JsonPropertyName("sidebarWidth")] public double SidebarWidth { get; init; } = 230;
    [JsonPropertyName("listWidth")] public double ListWidth { get; init; } = 300;

    public static WindowLayout Default { get; } = new();

    /// <summary>
    /// This layout made to fit a screen with that much room: never larger than the screen (a window made on a
    /// large monitor, or the default size on a small laptop at 125% scaling), never smaller than the window
    /// allows, and with columns that leave room for the note. Numbers that make no sense, as from a settings
    /// file edited by hand, give the default.
    /// </summary>
    public WindowLayout Fitted(double availableWidth, double availableHeight)
    {
        var width = Fit(Width, Default.Width, MinWidth, Math.Max(MinWidth, Sane(availableWidth, double.MaxValue)));
        var height = Fit(Height, Default.Height, MinHeight, Math.Max(MinHeight, Sane(availableHeight, double.MaxValue)));
        var sidebar = Fit(SidebarWidth, Default.SidebarWidth, MinSidebar, MaxSidebar);
        var list = Fit(ListWidth, Default.ListWidth, MinList, MaxList);
        // The list gives way first, then the sidebar
        list = Math.Max(MinList, Math.Min(list, width - MinDetail - sidebar));
        sidebar = Math.Max(MinSidebar, Math.Min(sidebar, width - MinDetail - list));
        return this with { Width = width, Height = height, SidebarWidth = sidebar, ListWidth = list };
    }

    private static double Sane(double value, double otherwise) => double.IsFinite(value) && value > 0 ? value : otherwise;

    private static double Fit(double value, double otherwise, double min, double max) =>
        Math.Clamp(Sane(value, otherwise), min, max);
}
