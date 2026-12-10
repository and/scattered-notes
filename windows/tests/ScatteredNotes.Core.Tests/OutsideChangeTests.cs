using ScatteredNotes.Core.Models;

namespace ScatteredNotes.Core.Tests;

/// <summary>
/// A note file changed by another device or app (over OneDrive, Dropbox, Syncthing) is never saved over before the
/// app has read it, and the app's own writes are not taken for changes made elsewhere.
/// </summary>
public class OutsideChangeTests
{
    /// <summary>Adds a line to a note's file the way another app would, without the store knowing.</summary>
    private static void AppendOutside(Note note, string line) => File.AppendAllText(note.FilePath!, line);

    [Fact]
    public void ATickIsNotWrittenOverAVersionSavedElsewhere()
    {
        using var temp = new TempStore();
        var note = temp.Store.CreateNote("List", "- [ ] one\n- [ ] two");
        AppendOutside(note, "\n- [ ] three from the phone");

        // The line number came from the older text, so nothing is ticked; the newer text is loaded instead
        temp.Store.ToggleChecklistItem(note.Id, 0);
        var loaded = temp.Store.Notes.Single();
        Assert.Contains("three from the phone", loaded.Content);
        Assert.Contains("- [ ] one", loaded.Content);
        Assert.Contains("three from the phone", File.ReadAllText(note.FilePath!));

        temp.Store.ToggleChecklistItem(note.Id, 0);
        var saved = temp.Open().Notes.Single().Content;
        Assert.Contains("- [x] one", saved);
        Assert.Contains("three from the phone", saved);
    }

    [Fact]
    public void PinAndMoveKeepTextSavedElsewhere()
    {
        using var temp = new TempStore();
        var note = temp.Store.CreateNote("Plan", "first");
        AppendOutside(note, " and more from the Mac");
        Assert.True(temp.Store.TogglePin(note));

        var pinned = temp.Store.Notes.Single();
        Assert.True(pinned.IsPinned);
        Assert.Equal("first and more from the Mac", pinned.Content);

        AppendOutside(pinned, ", then more");
        temp.Store.CreateProject("Work");
        Assert.True(temp.Store.Move(note, CategoryType.Project, "Work"));
        var moved = temp.Open().Notes.Single();
        Assert.Equal("first and more from the Mac, then more", moved.Content);
        Assert.Equal("Work", moved.TargetName);
    }

    [Fact]
    public void ReloadIfChangedReadsTheFolderOnlyWhenTheFileChanged()
    {
        using var temp = new TempStore();
        var note = temp.Store.CreateNote("One", "text");
        temp.Store.Save(note with { Content = "text typed here" });
        var reloads = 0;
        temp.Store.Changed += (_, _) => reloads++;

        // The app's own save is known, so nothing is read again
        Assert.False(temp.Store.ReloadIfChanged(note.Id));
        Assert.Equal(0, reloads);

        AppendOutside(temp.Store.Notes.Single(), " and elsewhere");
        Assert.True(temp.Store.ReloadIfChanged(note.Id));
        Assert.Equal(1, reloads);
        Assert.Equal("text typed here and elsewhere", temp.Store.Notes.Single().Content);
        Assert.False(temp.Store.ReloadIfChanged(note.Id));
    }

    [Fact]
    public void TheAppsOwnWritesAreNotReportedAsChangesMadeElsewhere()
    {
        using var temp = new TempStore();
        var note = temp.Store.CreateNote("One", "text");
        var path = note.FilePath!;
        Assert.False(temp.Store.IsOutsideChange(path));

        temp.Store.Save(note with { Content = "more text" });
        Assert.False(temp.Store.IsOutsideChange(path));

        // A change made elsewhere is reported however soon after the app's own save it comes
        AppendOutside(note, " from elsewhere");
        Assert.True(temp.Store.IsOutsideChange(path));
        temp.Store.LoadAll();
        Assert.False(temp.Store.IsOutsideChange(path));

        // A note moved by the app leaves nothing to report at either path
        temp.Store.CreateProject("Work");
        temp.Store.Move(temp.Store.Notes.Single(), CategoryType.Project, "Work");
        var movedPath = temp.Store.Notes.Single().FilePath!;
        Assert.NotEqual(path, movedPath);
        Assert.False(temp.Store.IsOutsideChange(path));
        Assert.False(temp.Store.IsOutsideChange(movedPath));

        temp.Store.Delete(temp.Store.Notes.Single());
        Assert.False(temp.Store.IsOutsideChange(movedPath));
    }

    [Fact]
    public void FilesAddedAndRemovedElsewhereAreReported()
    {
        using var temp = new TempStore();
        var note = temp.Store.CreateNote("One", "text");

        var added = Path.Combine(temp.Store.InboxPath, "from-the-phone.md");
        File.WriteAllText(added, "new");
        Assert.True(temp.Store.IsOutsideChange(added));

        File.Delete(note.FilePath!);
        Assert.True(temp.Store.IsOutsideChange(note.FilePath!));

        // A project folder made elsewhere changes the sidebar; a picture saved beside the notes changes nothing
        var folder = Path.Combine(temp.Store.ProjectsPath, "Trip");
        Directory.CreateDirectory(folder);
        Assert.True(temp.Store.IsOutsideChange(folder));
        var picture = Path.Combine(temp.Root, "photo.jpg");
        File.WriteAllText(picture, "not a note");
        Assert.False(temp.Store.IsOutsideChange(picture));
    }

    [Fact]
    public void AFileWithoutAnIdIsTheSameNoteAfterItChangesElsewhere()
    {
        using var temp = new TempStore();
        var path = Path.Combine(temp.Root, "Journal.md");
        File.WriteAllText(path, "# Journal\n\nfirst line\n");
        temp.Store.LoadAll();
        var id = temp.Store.Notes.Single().Id;

        File.AppendAllText(path, "second line, written in Obsidian\n");
        temp.Store.LoadAll();

        var note = temp.Store.Notes.Single();
        Assert.Equal(id, note.Id);
        Assert.Contains("second line", note.Content);
    }
}
