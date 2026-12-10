using ScatteredNotes.Core.Storage;

namespace ScatteredNotes.Core.Tests;

/// <summary>The main window comes back as it was left, and never larger than the screen it opens on.</summary>
public class WindowLayoutTests
{
    [Fact]
    public void TheLayoutIsKeptAcrossLaunches()
    {
        var path = Path.Combine(Path.GetTempPath(), "sn-settings-" + Guid.NewGuid().ToString("N"), "settings.json");
        try
        {
            var settings = new AppSettings(path);
            Assert.Null(settings.WindowLayout);
            var layout = new WindowLayout { Width = 1000, Height = 700, Maximized = true, SidebarWidth = 200, ListWidth = 380 };
            settings.WindowLayout = layout;

            Assert.Equal(layout, new AppSettings(path).WindowLayout);
            // Other settings are untouched by it
            Assert.Equal(14, new AppSettings(path).EditorFontSize);
        }
        finally
        {
            Directory.Delete(Path.GetDirectoryName(path)!, recursive: true);
        }
    }

    [Fact]
    public void TheDefaultWindowIsMadeToFitASmallScreen()
    {
        // A 1366 x 768 laptop at 125% scaling, less the taskbar
        var fitted = WindowLayout.Default.Fitted(1093, 574);
        Assert.Equal(1093, fitted.Width);
        Assert.Equal(574, fitted.Height);
        Assert.Equal(230, fitted.SidebarWidth);
        Assert.Equal(300, fitted.ListWidth);
        // A screen with room leaves it as it is
        Assert.Equal(WindowLayout.Default, WindowLayout.Default.Fitted(1920, 1040));
    }

    [Fact]
    public void WideColumnsGiveWayToTheNote()
    {
        var fitted = new WindowLayout { Width = 800, Height = 600, SidebarWidth = 400, ListWidth = 600 }.Fitted(1920, 1040);
        Assert.Equal(800, fitted.Width);
        Assert.True(fitted.SidebarWidth + fitted.ListWidth <= 800 - 280);
        Assert.True(fitted.ListWidth >= 200);
        Assert.True(fitted.SidebarWidth >= 160);
    }

    [Fact]
    public void NumbersThatMakeNoSenseGiveTheDefault()
    {
        var fitted = new WindowLayout { Width = double.NaN, Height = -5, SidebarWidth = 0, ListWidth = double.PositiveInfinity }.Fitted(1920, 1040);
        Assert.Equal(WindowLayout.Default, fitted);
        // A window is never smaller than it allows, whatever the screen says
        var tiny = new WindowLayout { Width = 100, Height = 100 }.Fitted(0, double.NaN);
        Assert.Equal(WindowLayout.MinWidth, tiny.Width);
        Assert.Equal(WindowLayout.MinHeight, tiny.Height);
    }
}
