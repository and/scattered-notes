using ScatteredNotes.Core.Models;
using ScatteredNotes.Core.Storage;

namespace ScatteredNotes.Core.Tests;

/// <summary>
/// A notes folder that cannot be read or changed (a drive not connected, a file in the way, a file another app
/// holds) is reported, never thrown at the app: the app stays open with what it has and tries again.
/// </summary>
public class FolderErrorTests
{
    [Fact]
    public void AFolderThatCannotBeOpenedAtStartIsReportedAndReadLater()
    {
        var root = Path.Combine(Path.GetTempPath(), "sn-tests-" + Guid.NewGuid().ToString("N"));
        // A file where the notes folder should be, as when the path points at something that is not a folder
        File.WriteAllText(root, "in the way");
        try
        {
            using var store = new NoteStore(new AppSettings(notesDirectory: root), enableFileWatcher: true, timeZone: TempStore.Kolkata);
            Assert.NotNull(store.LoadError);
            Assert.Empty(store.Notes);
            Assert.False(store.IsWatching);
            Assert.False(store.RetryFolder());

            // A note written meanwhile waits; it is not lost and not thrown
            Assert.False(store.Save(new Note { Title = "Idea", Content = "typed while the folder was away" }));

            File.Delete(root);
            Assert.True(store.RetryFolder());
            Assert.Null(store.LoadError);
            Assert.True(store.IsWatching);
            Assert.Equal(0, store.RetryUnsaved());
            Assert.Single(Directory.EnumerateFiles(root, "*.md", SearchOption.AllDirectories));
        }
        finally
        {
            if (File.Exists(root)) File.Delete(root);
            if (Directory.Exists(root)) Directory.Delete(root, recursive: true);
        }
    }

    [Fact]
    public void AFolderThatGoesAwayKeepsTheNotesItHadOnScreen()
    {
        using var temp = new TempStore();
        temp.Store.CreateNote("Plan", "text");
        var away = temp.Root + "-away";
        Directory.Move(temp.Root, away);
        File.WriteAllText(temp.Root, "in the way");
        try
        {
            var changes = 0;
            temp.Store.Changed += (_, _) => changes++;
            temp.Store.LoadAll();
            Assert.NotNull(temp.Store.LoadError);
            Assert.Equal("text", temp.Store.Notes.Single().Content);
            Assert.Equal(1, changes);
        }
        finally
        {
            File.Delete(temp.Root);
            Directory.Move(away, temp.Root);
        }
        Assert.True(temp.Store.RetryFolder());
        Assert.Equal("text", temp.Store.Notes.Single().Content);
    }

    [Fact]
    public void ANoteThatCannotBeReadDoesNotHideTheOthers()
    {
        using var temp = new TempStore();
        var locked = temp.Store.CreateNote("Locked", "text");
        temp.Store.CreateNote("Open", "text");

        FileStream? held = null;
        if (OperatingSystem.IsWindows())
        {
            held = new FileStream(locked.FilePath!, FileMode.Open, FileAccess.ReadWrite, FileShare.None);
        }
        else
        {
            File.SetUnixFileMode(locked.FilePath!, UnixFileMode.None);
            // An administrator account reads any file, so there is nothing to test
            if (CanRead(locked.FilePath!)) return;
        }
        try
        {
            var store = temp.Open();
            Assert.Null(store.LoadError);
            Assert.Equal("Open", store.Notes.Single().Title);
        }
        finally
        {
            held?.Dispose();
            if (!OperatingSystem.IsWindows()) File.SetUnixFileMode(locked.FilePath!, UnixFileMode.UserRead | UnixFileMode.UserWrite);
        }
        Assert.Equal(2, temp.Open().Notes.Count);
    }

    private static bool CanRead(string path)
    {
        try
        {
            File.ReadAllBytes(path);
            return true;
        }
        catch (UnauthorizedAccessException)
        {
            return false;
        }
    }

    [Fact]
    public void AProjectThatCannotBeMadeIsReported()
    {
        using var temp = new TempStore();
        File.WriteAllText(temp.Store.ProjectsPath, "in the way");
        Exception? reported = null;
        temp.Store.ProjectChangeFailed += (_, e) => reported = e;

        Assert.Null(temp.Store.CreateProject("Work"));
        Assert.NotNull(reported);
        Assert.Empty(temp.Store.Projects);

        // A caller that shows the reason itself gets it without the event
        reported = null;
        Assert.Null(temp.Store.TryCreateProject("Work", null, out var error));
        Assert.NotNull(error);
        Assert.Null(reported);

        File.Delete(temp.Store.ProjectsPath);
        Assert.Equal("Work", temp.Store.CreateProject("Work"));
    }

    [Fact]
    public void AProjectThatCannotBeDeletedIsReportedAndStillShows()
    {
        if (OperatingSystem.IsWindows())
        {
            using var temp = new TempStore();
            temp.Store.CreateProject("Work");
            var note = temp.Store.CreateNote("Plan", "text", CategoryType.Project, "Work");
            Exception? reported = null;
            temp.Store.ProjectChangeFailed += (_, e) => reported = e;

            // Another app holds a note of the project open
            using (new FileStream(note.FilePath!, FileMode.Open, FileAccess.Read, FileShare.None))
            {
                Assert.False(temp.Store.DeleteProject("Work"));
            }
            Assert.NotNull(reported);
            Assert.Contains(temp.Store.Projects, p => p.Name == "Work");
            Assert.True(temp.Store.DeleteProject("Work"));
            Assert.Empty(temp.Store.Projects);
        }
    }
}
