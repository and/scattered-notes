using ScatteredNotes.Core.Storage;

namespace ScatteredNotes.Core.Tests;

/// <summary>A global shortcut on keys GNOME itself uses would do nothing, so such keys are found and refused.</summary>
public class GnomeBindingsTests
{
    private const string Listing = """
        org.gnome.desktop.wm.keybindings activate-window-menu ['<Alt>space']
        org.gnome.desktop.wm.keybindings switch-input-source ['<Super>space', 'XF86Keyboard']
        org.gnome.desktop.wm.keybindings maximize @as []
        org.gnome.desktop.wm.keybindings panel-run-dialog ['<Alt>F2']
        org.gnome.shell.keybindings toggle-message-tray ['<Super>v', '<Super>m']
        org.gnome.settings-daemon.plugins.media-keys terminal ['<Primary><Alt>t']
        org.gnome.settings-daemon.plugins.media-keys screensaver ['<Super>l']
        org.gnome.settings-daemon.plugins.media-keys custom-keybindings ['/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom0/']
        org.gnome.settings-daemon.plugins.media-keys volume-step 6
        org.gnome.settings-daemon.plugins.media-keys home ['']
        """;

    [Fact]
    public void AShortcutGnomeUsesIsFound()
    {
        Assert.Equal("org.gnome.settings-daemon.plugins.media-keys terminal", GnomeBindings.UsedBy(Listing, "<Control><Alt>t"));
        Assert.Equal("org.gnome.shell.keybindings toggle-message-tray", GnomeBindings.UsedBy(Listing, "<Super>m"));
        Assert.Equal("org.gnome.desktop.wm.keybindings panel-run-dialog", GnomeBindings.UsedBy(Listing, "<Alt>f2"));
    }

    [Fact]
    public void AShortcutGnomeDoesNotUseIsFree()
    {
        // The app's own defaults
        Assert.Null(GnomeBindings.UsedBy(Listing, "<Control><Alt>n"));
        Assert.Null(GnomeBindings.UsedBy(Listing, "<Control><Alt>k"));
        // The same key with other modifiers
        Assert.Null(GnomeBindings.UsedBy(Listing, "<Control><Alt><Shift>t"));
        Assert.Null(GnomeBindings.UsedBy(Listing, "<Alt>t"));
        // Settings that are switched off, numbers and paths are not shortcuts
        Assert.Null(GnomeBindings.UsedBy(Listing, ""));
        Assert.Null(GnomeBindings.UsedBy("", "<Super>l"));
    }

    [Fact]
    public void TheSameKeysCompareEqualHoweverTheyAreWritten()
    {
        Assert.Equal(GnomeBindings.Normalized("<Control><Alt>n"), GnomeBindings.Normalized("<Alt><Primary>N"));
        Assert.Equal(GnomeBindings.Normalized("<Super><Shift>space"), GnomeBindings.Normalized("<Shift><Mod4>space"));
        Assert.NotEqual(GnomeBindings.Normalized("<Control>n"), GnomeBindings.Normalized("<Control><Shift>n"));
        Assert.Null(GnomeBindings.Normalized(""));
        Assert.Null(GnomeBindings.Normalized("/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom0/"));
    }
}
