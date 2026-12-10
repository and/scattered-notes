using ScatteredNotes.Core.Models;
using ScatteredNotes.Core.Storage;

namespace ScatteredNotes.Core.Tests;

/// <summary>
/// A deleted note or project goes to the system's trash, where it can be brought back. When the trash will not
/// take it, nothing is deleted until the person agrees to delete for good.
/// </summary>
public class TrashTests : IDisposable
{
    private readonly string _trash = Path.Combine(Path.GetTempPath(), "sn-trash-" + Guid.NewGuid().ToString("N"));

    public void Dispose()
    {
        if (Directory.Exists(_trash)) Directory.Delete(_trash, recursive: true);
    }

    /// <summary>A store whose trash is a folder of this test, laid out as on a Linux desktop.</summary>
    private TempStore StoreWithTrash()
    {
        var temp = new TempStore();
        temp.Store.MoveToTrash = path => Trash.MoveToFreedesktopTrash(path, _trash);
        return temp;
    }

    [Fact]
    public void ADeletedNoteGoesToTheTrashWithWhereItWas()
    {
        using var temp = StoreWithTrash();
        var note = temp.Store.CreateNote("Plan: draft #1", "text worth keeping");
        var name = Path.GetFileName(note.FilePath!);

        Assert.Equal(NoteStore.DeleteOutcome.Trashed, temp.Store.Delete(note));

        Assert.Empty(temp.Store.Notes);
        Assert.False(File.Exists(note.FilePath));
        Assert.Contains("text worth keeping", File.ReadAllText(Path.Combine(_trash, "files", name)));
        var info = File.ReadAllText(Path.Combine(_trash, "info", name + ".trashinfo"));
        Assert.StartsWith("[Trash Info]\nPath=", info);
        Assert.Contains("\nDeletionDate=", info);
        // The path is written as in a URL, and reads back as where the file was
        var written = info.Split('\n')[1]["Path=".Length..];
        Assert.DoesNotContain(' ', written);
        Assert.Equal(Path.GetFullPath(note.FilePath!), string.Join(Path.DirectorySeparatorChar, written.Split('/').Select(Uri.UnescapeDataString)));
    }

    [Fact]
    public void TwoDeletedFilesOfTheSameNameBothStay()
    {
        using var temp = StoreWithTrash();
        var first = temp.Store.CreateNote("Same", "first");
        var path = first.FilePath!;
        temp.Store.Delete(first);
        File.WriteAllText(path, "---\ntitle: Same\n---\n\nsecond\n");
        temp.Store.LoadAll();
        Assert.Equal(NoteStore.DeleteOutcome.Trashed, temp.Store.Delete(temp.Store.Notes.Single()));

        Assert.Equal(2, Directory.GetFiles(Path.Combine(_trash, "files")).Length);
        Assert.Equal(2, Directory.GetFiles(Path.Combine(_trash, "info")).Length);
    }

    [Fact]
    public void ANoteTheTrashWillNotTakeIsKeptUntilDeletedForGood()
    {
        using var temp = new TempStore();
        temp.Store.MoveToTrash = _ => false;
        var note = temp.Store.CreateNote("Plan", "text");

        Assert.Equal(NoteStore.DeleteOutcome.TrashUnavailable, temp.Store.Delete(note));
        Assert.Single(temp.Store.Notes);
        Assert.True(File.Exists(note.FilePath));

        Assert.Equal(NoteStore.DeleteOutcome.Deleted, temp.Store.Delete(note, permanently: true));
        Assert.Empty(temp.Store.Notes);
        Assert.False(File.Exists(note.FilePath));
    }

    [Fact]
    public void ADeletedProjectGoesToTheTrashAsOneFolder()
    {
        using var temp = StoreWithTrash();
        temp.Store.CreateProject("Website", "globe");
        temp.Store.CreateNote("Landing page", "Hero copy", CategoryType.Project, "Website");
        temp.Store.CreateNote("Pricing", "Tiers", CategoryType.Project, "Website");
        File.WriteAllText(Path.Combine(temp.Store.ProjectsPath, "Website", "logo.svg"), "<svg/>");
        temp.Store.CreateNote("Elsewhere", "stays");

        // The icon file is the app's own; the picture is counted, so the question can say it goes too
        Assert.Equal(1, temp.Store.OtherFilesInProject("Website"));
        Assert.Equal(NoteStore.DeleteOutcome.Trashed, temp.Store.TryDeleteProject("Website"));

        Assert.Empty(temp.Store.Projects);
        Assert.Equal("Elsewhere", temp.Store.Notes.Single().Title);
        var trashed = Path.Combine(_trash, "files", "Website");
        Assert.Equal(2, Directory.GetFiles(trashed, "*.md").Length);
        Assert.True(File.Exists(Path.Combine(trashed, "logo.svg")));
        Assert.True(File.Exists(Path.Combine(_trash, "info", "Website.trashinfo")));
    }

    [Fact]
    public void AProjectTheTrashWillNotTakeIsKeptUntilDeletedForGood()
    {
        using var temp = new TempStore();
        temp.Store.MoveToTrash = _ => false;
        temp.Store.CreateProject("Website");
        temp.Store.CreateNote("Landing page", "Hero copy", CategoryType.Project, "Website");
        var failures = 0;
        temp.Store.ProjectChangeFailed += (_, _) => failures++;

        Assert.Equal(NoteStore.DeleteOutcome.TrashUnavailable, temp.Store.TryDeleteProject("Website"));
        Assert.Single(temp.Store.Notes);
        Assert.Single(temp.Store.Projects);
        Assert.Equal(0, failures);

        Assert.Equal(NoteStore.DeleteOutcome.Deleted, temp.Store.TryDeleteProject("Website", permanently: true));
        Assert.Empty(temp.Store.Notes);
        Assert.Empty(temp.Store.Projects);
    }

    [Fact]
    public void AFolderOfNotesOutsideProjectsLosesOnlyItsNotes()
    {
        using var temp = StoreWithTrash();
        var folder = Path.Combine(temp.Root, "Journal");
        Directory.CreateDirectory(folder);
        File.WriteAllText(Path.Combine(folder, "Monday.md"), "a day");
        File.WriteAllText(Path.Combine(folder, "sketch.png"), "a picture");
        temp.Store.LoadAll();
        Assert.Equal(0, temp.Store.OtherFilesInProject("Journal"));

        Assert.Equal(NoteStore.DeleteOutcome.Trashed, temp.Store.TryDeleteProject("Journal"));

        Assert.Empty(temp.Store.Notes);
        Assert.True(File.Exists(Path.Combine(folder, "sketch.png")));
        Assert.True(File.Exists(Path.Combine(_trash, "files", "Monday.md")));
    }

    [Fact]
    public void WithoutATrashADeleteIsForGoodAsBefore()
    {
        using var temp = new TempStore();
        var note = temp.Store.CreateNote("Plan", "text");
        Assert.Null(temp.Store.MoveToTrash);
        Assert.Equal(NoteStore.DeleteOutcome.Deleted, temp.Store.Delete(note));
        Assert.False(File.Exists(note.FilePath));
    }

    [Fact]
    public void TheSystemsOwnTrashTakesAFile()
    {
        // Windows only: the Recycle Bin of the machine the tests run on. On Linux the layout is tested above with
        // a folder of the test's own, so nothing is put in a person's real Trash
        if (!OperatingSystem.IsWindows() || Trash.ForThisSystem is not { } trash) return;
        using var temp = new TempStore();
        var note = temp.Store.CreateNote("For the Recycle Bin", "text");
        var onFixedDrive = new DriveInfo(Path.GetPathRoot(Path.GetFullPath(note.FilePath!))!).DriveType == DriveType.Fixed;

        var taken = trash(note.FilePath!);

        // Either it went, or it was refused and is still there: never gone without being in the Recycle Bin
        Assert.Equal(taken, !File.Exists(note.FilePath));
        if (onFixedDrive) Assert.True(taken);
    }
}
