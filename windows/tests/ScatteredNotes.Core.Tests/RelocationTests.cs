using ScatteredNotes.Core.Models;
using ScatteredNotes.Core.Storage;

namespace ScatteredNotes.Core.Tests;

/// <summary>
/// Moving the notes folder takes everything of the notes along, and either all of it arrives or nothing
/// changes: the notes are never left half in one folder and half in the other.
/// </summary>
public class RelocationTests : IDisposable
{
    private readonly string _scratch = Path.Combine(Path.GetTempPath(), "sn-relocate-" + Guid.NewGuid().ToString("N"));
    private string NewRoot => Path.Combine(_scratch, "Chosen");
    private string NoDefault => Path.Combine(_scratch, "Default");

    public void Dispose()
    {
        if (Directory.Exists(_scratch)) Directory.Delete(_scratch, recursive: true);
    }

    private static string Write(string path, string text)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, text);
        return path;
    }

    [Fact]
    public void PicturesTopLevelNotesAndFoldersOfNotesComeAlong()
    {
        using var temp = new TempStore();
        temp.Store.CreateProject("Website", "globe");
        temp.Store.CreateNote("Idea", "![](attachments/2026-12-03-101500-a1b2.jpg)");
        temp.Store.CreateNote("Landing page", "Hero copy", CategoryType.Project, "Website");
        Write(Path.Combine(temp.Root, "attachments", "2026-12-03-101500-a1b2.jpg"), "picture bytes");
        Write(Path.Combine(temp.Root, "Loose thought.md"), "at the top of the folder, as in an Obsidian vault");
        Write(Path.Combine(temp.Root, "Journal", "Monday.md"), "a folder of notes beside the app's own");
        Write(Path.Combine(temp.Root, "Journal", "sketch.png"), "a picture kept beside that note");
        Write(Path.Combine(temp.Root, "Projects", "Website", "logo.svg"), "a file kept in a project");
        // Not the app's: stays where it is
        Write(Path.Combine(temp.Root, ".obsidian", "app.json"), "{}");
        Write(Path.Combine(temp.Root, "budget.xlsx"), "sheet");
        temp.Store.LoadAll();
        Assert.Equal(4, temp.Store.Notes.Count);
        Assert.Equal(4, temp.Store.NotesToRelocate(NewRoot, NoDefault));

        var result = temp.Store.Relocate(NewRoot, NoDefault);

        Assert.Equal(4, result.Notes);
        Assert.Empty(result.LeftBehind);
        Assert.Equal(Path.GetFullPath(NewRoot), temp.Settings.NotesDirectory);
        Assert.Equal(4, temp.Store.Notes.Count);
        Assert.Equal(["Journal", "Website"], temp.Store.Projects.Select(p => p.Name));
        Assert.Equal("globe", temp.Store.Projects.Single(p => p.Name == "Website").CustomIcon);
        Assert.Equal("picture bytes", File.ReadAllText(Path.Combine(NewRoot, "attachments", "2026-12-03-101500-a1b2.jpg")));
        Assert.True(File.Exists(Path.Combine(NewRoot, "Loose thought.md")));
        Assert.True(File.Exists(Path.Combine(NewRoot, "Journal", "sketch.png")));
        Assert.True(File.Exists(Path.Combine(NewRoot, "Projects", "Website", "logo.svg")));

        // The old folder keeps only what is not the app's
        Assert.Empty(Directory.EnumerateFiles(temp.Root, "*.md", SearchOption.AllDirectories));
        Assert.Equal([".obsidian", "budget.xlsx"], Directory.EnumerateFileSystemEntries(temp.Root).Select(Path.GetFileName).Order(StringComparer.Ordinal));
    }

    [Fact]
    public void AMoveThatCannotFinishChangesNothing()
    {
        using var temp = new TempStore();
        temp.Store.CreateProject("Website");
        for (var i = 0; i < 5; i++) temp.Store.CreateNote($"Note {i}", "text");
        temp.Store.CreateNote("Landing page", "Hero copy", CategoryType.Project, "Website");
        var before = temp.MarkdownFiles().Order().ToList();
        // Something in the new folder is in the way of the Projects folder, so the copy fails after the Inbox is over
        Write(Path.Combine(NewRoot, "Projects"), "in the way");
        Write(Path.Combine(NewRoot, "keep.txt"), "was here before");

        Assert.ThrowsAny<IOException>(() => temp.Store.Relocate(NewRoot, NoDefault));

        Assert.Equal(temp.Root, temp.Settings.NotesDirectory);
        Assert.Equal(before, temp.MarkdownFiles().Order().ToList());
        Assert.Equal(6, temp.Store.Notes.Count);
        // The copies made before the failure are gone again
        Assert.Equal(["Projects", "keep.txt"], Directory.EnumerateFileSystemEntries(NewRoot).Select(Path.GetFileName).Order(StringComparer.Ordinal));
        Assert.Equal(6, temp.Open().Notes.Count);
    }

    [Fact]
    public void AFolderCanBeUsedWithoutMovingAnythingIntoIt()
    {
        using var temp = new TempStore();
        var here = temp.Store.CreateNote("Stays here", "text");
        Write(Path.Combine(NewRoot, "Inbox", "there.md"), "---\ntitle: Already there\n---\n\nsynced from another device\n");

        var result = temp.Store.Relocate(NewRoot, NoDefault, move: false);

        Assert.Equal(0, result.Notes);
        Assert.Equal(Path.GetFullPath(NewRoot), temp.Settings.NotesDirectory);
        Assert.Equal("Already there", temp.Store.Notes.Single().Title);
        Assert.True(File.Exists(here.FilePath));
    }

    [Fact]
    public void AFileTheNewFolderAlreadyHasIsNotDoubledOrReplaced()
    {
        using var temp = new TempStore();
        temp.Store.CreateNote("Idea", "text");
        var same = Write(Path.Combine(temp.Root, "attachments", "same.jpg"), "one picture");
        var other = Write(Path.Combine(temp.Root, "attachments", "other.jpg"), "this folder's picture");
        Write(Path.Combine(NewRoot, "attachments", "same.jpg"), "one picture");
        Write(Path.Combine(NewRoot, "attachments", "other.jpg"), "another picture of that name");

        var result = temp.Store.Relocate(NewRoot, NoDefault);

        Assert.Equal(1, result.Notes);
        // Notes point at a picture by its name, so it is never renamed. The one that differs stays where it was
        Assert.Equal([other], result.LeftBehind);
        Assert.True(File.Exists(other));
        Assert.False(File.Exists(same));
        Assert.Equal("another picture of that name", File.ReadAllText(Path.Combine(NewRoot, "attachments", "other.jpg")));
        Assert.Equal(2, Directory.GetFiles(Path.Combine(NewRoot, "attachments")).Length);
    }

    [Fact]
    public void ChangesMadeElsewhereAreFollowedAgainAfterAMoveThatFailed()
    {
        using var temp = new TempStore();
        using var store = new NoteStore(temp.Settings, enableFileWatcher: true, timeZone: TempStore.Kolkata);
        store.CreateNote("Idea", "text");
        Write(Path.Combine(NewRoot, "Inbox"), "in the way");

        Assert.ThrowsAny<IOException>(() => store.Relocate(NewRoot, NoDefault));

        Assert.True(store.IsWatching);
        Assert.Equal(temp.Root, temp.Settings.NotesDirectory);
    }

    /// <summary>Runs what is posted to it on the thread that calls <see cref="Drain"/>, as a UI thread does.</summary>
    private sealed class OneThread : SynchronizationContext
    {
        private readonly System.Collections.Concurrent.ConcurrentQueue<(SendOrPostCallback Callback, object? State)> _posted = new();

        public override void Post(SendOrPostCallback d, object? state) => _posted.Enqueue((d, state));

        public void Drain()
        {
            while (_posted.TryDequeue(out var work)) work.Callback(work.State);
        }
    }

    [Fact]
    public void ANoteChangedWhileTheMoveRunsStopsTheMove()
    {
        using var temp = new TempStore();
        for (var i = 0; i < 50; i++) temp.Store.CreateNote($"Note {i}", "text");
        var note = temp.Store.Notes.First();

        var before = SynchronizationContext.Current;
        var thread = new OneThread();
        SynchronizationContext.SetSynchronizationContext(thread);
        Task<NoteStore.RelocationResult> move;
        try
        {
            // The copy runs on another thread. A save lands before the app switches folders, as when a Quick
            // Capture is made during a long move: the copy no longer holds everything
            move = temp.Store.RelocateAsync(NewRoot, NoDefault);
            temp.Store.Save(note with { Content = "typed while the notes were being moved" });
            while (!move.IsCompleted)
            {
                thread.Drain();
                Thread.Sleep(1);
            }
        }
        finally
        {
            SynchronizationContext.SetSynchronizationContext(before);
        }

        Assert.IsType<NoteStore.RelocationException>(move.Exception?.InnerException);
        Assert.Equal(temp.Root, temp.Settings.NotesDirectory);
        Assert.False(Directory.Exists(NewRoot) && Directory.EnumerateFileSystemEntries(NewRoot).Any());
        Assert.Equal("typed while the notes were being moved", temp.Open().Notes.Single(n => n.Id == note.Id).Content);
        Assert.Equal(50, temp.Open().Notes.Count);
    }

    [Fact]
    public async Task AMoveOffTheCallingThreadMovesTheSameThings()
    {
        using var temp = new TempStore();
        temp.Store.CreateProject("Website", "globe");
        temp.Store.CreateNote("Idea", "text");
        temp.Store.CreateNote("Landing page", "Hero copy", CategoryType.Project, "Website");
        Write(Path.Combine(temp.Root, "attachments", "a.jpg"), "picture");

        var result = await temp.Store.RelocateAsync(NewRoot, NoDefault);

        Assert.Equal(2, result.Notes);
        Assert.Equal(2, result.OtherFiles); // the picture and the project's icon file
        Assert.Equal(2, temp.Store.Notes.Count);
        Assert.All(temp.Store.Notes, n => Assert.StartsWith(Path.GetFullPath(NewRoot), n.FilePath));
        Assert.Empty(temp.MarkdownFiles());
    }
}
