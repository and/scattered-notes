using System.Diagnostics;
using Avalonia.Controls;
using FluentIcons.Common;
using ScatteredNotes.Core.Models;
using ScatteredNotes.Core.Storage;

namespace ScatteredNotes.App.Views;

/// <summary>Menus shared by the note list and the editor toolbar.</summary>
internal static class NoteMenus
{
    public static ContextMenu ContextMenu(AppState state, Note note, Window? owner)
    {
        var menu = new ContextMenu();
        var pin = new MenuItem { Header = note.IsPinned ? "Unpin Note" : "Pin Note", Icon = Ui.Icon(note.IsPinned ? Symbol.PinOff : Symbol.Pin) };
        pin.Click += (_, _) => state.Store.TogglePin(note);
        menu.Items.Add(pin);
        menu.Items.Add(new Separator());

        var move = new MenuItem { Header = "Move to" };
        foreach (var item in MoveItems(state, note)) move.Items.Add(item);
        menu.Items.Add(move);

        if (note.FilePath is { } path)
        {
            var reveal = new MenuItem { Header = RevealLabel, Icon = Ui.Icon(Symbol.FolderOpen) };
            reveal.Click += (_, _) => RevealFile(path);
            menu.Items.Add(reveal);
        }
        menu.Items.Add(new Separator());

        var delete = new MenuItem { Header = "Delete Note…", Icon = Ui.Icon(Symbol.Delete) };
        delete.Click += async (_, _) => await ConfirmDeleteAsync(state, note, owner);
        menu.Items.Add(delete);
        return menu;
    }

    /// <summary>Inbox, then each project, for "Move to" menus.</summary>
    public static List<Control> MoveItems(AppState state, Note note)
    {
        var items = new List<Control>();
        MenuItem Item(string header, string icon, CategoryType type, string? target)
        {
            var isCurrent = note.CategoryType == type && (type == CategoryType.Inbox || note.TargetName == target);
            var item = new MenuItem
            {
                Header = header,
                Icon = Ui.Icon(Ui.SymbolFor(icon), 16, Ui.DestinationBrush(type)),
                ToggleType = MenuItemToggleType.Radio,
                IsChecked = isCurrent,
            };
            item.Click += (_, _) => state.Store.Move(note, type, target);
            return item;
        }

        items.Add(Item("Inbox", "tray.fill", CategoryType.Inbox, null));
        if (state.Store.Projects.Count > 0)
        {
            items.Add(new Separator());
            items.AddRange(state.Store.Projects.Select(p => Item(p.Name, p.IconName, CategoryType.Project, p.Name)));
        }
        return items;
    }

    public static async Task ConfirmDeleteAsync(AppState state, Note note, Window? owner)
    {
        if (owner is null) return;
        var toTrash = state.Store.MoveToTrash is not null;
        var confirmed = await Dialogs.ConfirmAsync(owner, "Delete Note?",
            toTrash
                ? $"\"{note.DisplayTitle}\" will be moved to the {Trash.Name}. You can bring it back from there."
                : $"Are you sure you want to delete \"{note.DisplayTitle}\"? This will remove the file from disk.",
            toTrash ? $"Move to {Trash.Name}" : "Delete");
        if (!confirmed) return;
        var wasOpen = state.SelectedNote?.Id == note.Id;
        // The editor writes what is typed when it closes, so it closes before the file goes
        if (wasOpen) state.SelectNote(null);
        var outcome = state.Store.Delete(note);
        if (outcome == NoteStore.DeleteOutcome.TrashUnavailable)
        {
            // The trash did not take it (a network drive, say). Nothing is gone; deleting for good is asked for
            if (await Dialogs.ConfirmAsync(owner, $"Couldn't use the {Trash.Name}",
                    $"\"{note.DisplayTitle}\" could not be moved to the {Trash.Name}. Delete it for good? This cannot be undone.", "Delete for Good"))
                outcome = state.Store.Delete(note, permanently: true);
        }
        if (wasOpen && outcome is NoteStore.DeleteOutcome.TrashUnavailable or NoteStore.DeleteOutcome.Failed &&
            state.Store.Notes.FirstOrDefault(n => n.Id == note.Id) is { } kept)
            state.SelectNote(kept);
    }

    public static void RevealFile(string path)
    {
        if (OperatingSystem.IsWindows())
            Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{path}\"") { UseShellExecute = false });
        else if (OperatingSystem.IsMacOS())
            Process.Start("open", ["-R", path]);
        else if (OperatingSystem.IsLinux())
            Platform.LinuxDesktop.Reveal(path);
    }

    /// <summary>What the file manager is called on this system.</summary>
    public static string RevealLabel =>
        OperatingSystem.IsWindows() ? "Show in File Explorer" :
        OperatingSystem.IsLinux() ? "Show in Files" :
        "Reveal in Finder";
}
