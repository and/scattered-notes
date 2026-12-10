using ScatteredNotes.Core.Models;

namespace ScatteredNotes.Core.Tests;

/// <summary>
/// A note that could not be written (a locked file, a full disk, a drive that is not there) is never dropped: it
/// stays in the store as edited, is written again later, and survives quitting the app.
/// </summary>
public class UnsavedNotesTests
{
    /// <summary>Puts a file where a folder of the notes folder should be, so nothing can be written into it.</summary>
    private static string Block(string folder)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(folder)!);
        File.WriteAllText(folder, "in the way");
        return folder;
    }

    [Fact]
    public void ANoteThatCannotBeWrittenIsKeptAndWrittenLater()
    {
        using var temp = new TempStore();
        var blocker = Block(temp.Store.InboxPath);

        Assert.False(temp.Store.Save(new Note { Title = "Idea", Content = "typed while the folder was away" }));
        var note = temp.Store.Notes.Single();
        Assert.True(temp.Store.IsUnsaved(note.Id));
        Assert.Equal(1, temp.Store.UnsavedCount);

        // Editing it again and reloading the folder both keep the newest text
        temp.Store.Save(note with { Content = "typed while the folder was away, and more" });
        temp.Store.LoadAll();
        Assert.Equal("typed while the folder was away, and more", temp.Store.Notes.Single().Content);
        Assert.Equal(1, temp.Store.RetryUnsaved());

        File.Delete(blocker);
        Assert.Equal(0, temp.Store.RetryUnsaved());
        Assert.False(temp.Store.IsUnsaved(note.Id));
        var onDisk = temp.Open().Notes.Single();
        Assert.Equal(note.Id, onDisk.Id);
        Assert.Equal("typed while the folder was away, and more", onDisk.Content);
    }

    [Fact]
    public void AMoveThatCannotBeWrittenIsFinishedLaterWithoutADuplicate()
    {
        using var temp = new TempStore();
        var note = temp.Store.CreateNote("Plan", "text");
        var blocker = Block(temp.Store.ProjectsPath);

        Assert.False(temp.Store.Move(note, CategoryType.Project, "Work"));
        Assert.Equal("Work", temp.Store.Notes.Single().TargetName);
        Assert.Single(temp.MarkdownFiles());

        File.Delete(blocker);
        Assert.Equal(0, temp.Store.RetryUnsaved());
        var file = Assert.Single(temp.MarkdownFiles());
        Assert.Equal(Path.Combine(temp.Store.ProjectsPath, "Work"), Path.GetDirectoryName(file));
        Assert.Equal("Work", temp.Open().Notes.Single().TargetName);
    }

    [Fact]
    public void AWaitingEditIsNotWrittenOverAVersionSavedElsewhere()
    {
        using var temp = new TempStore();
        var note = temp.Store.CreateNote("Plan", "text");
        var blocker = Block(temp.Store.ProjectsPath);
        temp.Store.Save(note with { Content = "text typed here", CategoryType = CategoryType.Project, TargetName = "Work" });

        // Another device saves the note while the edit here waits
        File.AppendAllText(note.FilePath!, " and more from the phone");
        temp.Store.LoadAll();
        Assert.Equal("text typed here", temp.Store.Notes.Single().Content);

        // More typing after that, with the folder writable again, does not go over the phone's version either
        File.Delete(blocker);
        temp.Store.Save(temp.Store.Notes.Single() with { Content = "text typed here" });
        Assert.Equal("text and more from the phone", NoteFormat.Parse(File.ReadAllText(note.FilePath!)).Content);
        Assert.Equal(0, temp.Store.RetryUnsaved());
        var notes = temp.Open().Notes;
        Assert.Equal(2, notes.Count);
        Assert.Equal("text and more from the phone", notes.Single(n => n.Id == note.Id).Content);
        var copy = notes.Single(n => n.Id != note.Id);
        Assert.Equal("Plan (conflicting copy)", copy.Title);
        Assert.Equal("text typed here", copy.Content);
    }

    [Fact]
    public void NotesStillUnsavedAtQuitComeBackAtTheNextStart()
    {
        using var temp = new TempStore();
        var kept = Path.Combine(temp.Root + "-unsaved");
        try
        {
            var existing = temp.Store.CreateNote("Old", "text");
            var blocker = Block(temp.Store.ProjectsPath);
            temp.Store.Save(new Note { Title = "New", Content = "never reached the disk", CategoryType = CategoryType.Project, TargetName = "Work" });
            temp.Store.Save(existing with { Content = "text, edited", CategoryType = CategoryType.Project, TargetName = "Work" });
            Assert.Equal(2, temp.Store.UnsavedCount);
            Assert.True(temp.Store.WriteUnsavedCopies(kept));
            Assert.Equal(2, Directory.GetFiles(kept).Length);

            // The next start, with the folder writable again
            File.Delete(blocker);
            var next = temp.Open();
            Assert.Equal("text", next.Notes.Single().Content);
            Assert.Equal(2, next.RecoverUnsavedCopies(kept));
            Assert.Empty(Directory.GetFiles(kept));

            var notes = temp.Open().Notes;
            Assert.Equal(2, notes.Count);
            Assert.Equal("never reached the disk", notes.Single(n => n.Title == "New").Content);
            var old = notes.Single(n => n.Id == existing.Id);
            Assert.Equal("text, edited", old.Content);
            Assert.Equal("Work", old.TargetName);
            Assert.Equal(2, temp.MarkdownFiles().Count());
        }
        finally
        {
            if (Directory.Exists(kept)) Directory.Delete(kept, recursive: true);
        }
    }

    [Fact]
    public void ACopyOlderThanTheNoteIsKeptBesideIt()
    {
        using var temp = new TempStore();
        var kept = Path.Combine(temp.Root + "-unsaved");
        try
        {
            var note = temp.Store.CreateNote("Plan", "text");
            var blocker = Block(temp.Store.ProjectsPath);
            temp.Store.Save(note with { Content = "text typed before quitting", CategoryType = CategoryType.Project, TargetName = "Work" });
            Assert.True(temp.Store.WriteUnsavedCopies(kept));
            File.Delete(blocker);

            // Another device saves a newer version before the next start
            var next = temp.Open();
            Thread.Sleep(20);
            next.Save(next.Notes.Single() with { Content = "text saved on the Mac later" });
            Assert.Equal(1, next.RecoverUnsavedCopies(kept));

            var notes = temp.Open().Notes;
            Assert.Equal("text saved on the Mac later", notes.Single(n => n.Id == note.Id).Content);
            Assert.Equal("text typed before quitting", notes.Single(n => n.Id != note.Id).Content);
        }
        finally
        {
            if (Directory.Exists(kept)) Directory.Delete(kept, recursive: true);
        }
    }
}
