using ScatteredNotes.Core.Models;
using ScatteredNotes.Core.Storage;

namespace ScatteredNotes.Core.Tests;

/// <summary>
/// The folder can be read off the thread the store is used from, so the window never waits for a large folder
/// or a slow drive. What such a read finds must be the same as a plain load, and must never undo a save made
/// while it ran.
/// </summary>
public class BackgroundLoadTests
{
    [Fact]
    public async Task AStoreCanStartEmptyAndLoadLater()
    {
        using var temp = new TempStore();
        temp.Store.CreateProject("Work");
        temp.Store.CreateNote("One", "first");
        temp.Store.CreateNote("Two", "second", CategoryType.Project, "Work");

        using var store = new NoteStore(new AppSettings(notesDirectory: temp.Root), enableFileWatcher: false, timeZone: TempStore.Kolkata, loadNow: false);
        Assert.Empty(store.Notes);
        var changes = 0;
        store.Changed += (_, _) => changes++;

        await store.LoadAllAsync();

        Assert.Equal(1, changes);
        Assert.Null(store.LoadError);
        Assert.Equal(["One", "Two"], store.Notes.Select(n => n.Title).Order());
        Assert.Equal("Work", store.Projects.Single().Name);
        Assert.Equal(temp.Open().Notes.Select(n => (n.Id, n.Content, n.TargetName)).Order(), store.Notes.Select(n => (n.Id, n.Content, n.TargetName)).Order());
    }

    [Fact]
    public async Task AReloadSeesWhatChangedElsewhere()
    {
        using var temp = new TempStore();
        var kept = temp.Store.CreateNote("Kept", "text");
        var gone = temp.Store.CreateNote("Gone", "text");
        var changed = temp.Store.CreateNote("Changed", "text");
        File.Delete(gone.FilePath!);
        File.AppendAllText(changed.FilePath!, "and more from the phone\n");
        File.WriteAllText(Path.Combine(temp.Store.InboxPath, "new.md"), "---\ntitle: New\n---\n\nfrom elsewhere\n");

        await temp.Store.LoadAllAsync();

        Assert.Equal(["Changed", "Kept", "New"], temp.Store.Notes.Select(n => n.Title).Order());
        Assert.Contains("and more from the phone", temp.Store.Notes.Single(n => n.Id == changed.Id).Content);
        Assert.Equal(kept.Content, temp.Store.Notes.Single(n => n.Id == kept.Id).Content);
        // What was read is known, so the next save is not taken for a clash with another device
        Assert.False(temp.Store.ReloadIfChanged(changed.Id));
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
    public void ASaveMadeWhileTheFolderIsBeingReadIsNotUndone()
    {
        using var temp = new TempStore();
        for (var i = 0; i < 200; i++) temp.Store.CreateNote($"Note {i}", $"text {i}");
        var note = temp.Store.Notes.First();

        var before = SynchronizationContext.Current;
        var thread = new OneThread();
        SynchronizationContext.SetSynchronizationContext(thread);
        try
        {
            // The read starts with the old text on disk. The save lands before what was read is put in place,
            // as when the user types while a large folder loads
            var load = temp.Store.LoadAllAsync();
            temp.Store.Save(note with { Content = "typed while the folder was being read" });
            while (!load.IsCompleted)
            {
                thread.Drain();
                Thread.Sleep(1);
            }
            Assert.True(load.IsCompletedSuccessfully);
        }
        finally
        {
            SynchronizationContext.SetSynchronizationContext(before);
        }

        Assert.Equal("typed while the folder was being read", temp.Store.Notes.Single(n => n.Id == note.Id).Content);
        Assert.Equal(200, temp.Store.Notes.Count);
        Assert.Equal("typed while the folder was being read", temp.Open().Notes.Single(n => n.Id == note.Id).Content);
    }

    [Fact]
    public async Task AFolderThatCannotBeReadIsReportedTheSameWay()
    {
        var root = Path.Combine(Path.GetTempPath(), "sn-tests-" + Guid.NewGuid().ToString("N"));
        File.WriteAllText(root, "in the way");
        try
        {
            using var store = new NoteStore(new AppSettings(notesDirectory: root), enableFileWatcher: false, timeZone: TempStore.Kolkata, loadNow: false);
            await store.LoadAllAsync();
            Assert.NotNull(store.LoadError);
            File.Delete(root);
            await store.LoadAllAsync();
            Assert.Null(store.LoadError);
        }
        finally
        {
            if (File.Exists(root)) File.Delete(root);
            if (Directory.Exists(root)) Directory.Delete(root, recursive: true);
        }
    }

    [Fact]
    public void ASaveWaitsOnlyBrieflyForALockedFile()
    {
        if (!OperatingSystem.IsWindows()) return;
        using var temp = new TempStore();
        var note = temp.Store.CreateNote("Plan", "text");
        Exception? deleteError = null;
        temp.Store.DeleteFailed += (_, e) => deleteError = e;

        var watch = System.Diagnostics.Stopwatch.StartNew();
        using (new FileStream(note.FilePath!, FileMode.Open, FileAccess.Read, FileShare.None))
        {
            // Held by another program: the save gives up fast and the note waits, instead of freezing the window
            Assert.False(temp.Store.Save(note with { Content = "typed while the file was held" }));
            Assert.True(watch.ElapsedMilliseconds < 1000, $"took {watch.ElapsedMilliseconds} ms");
            Assert.True(temp.Store.IsUnsaved(note.Id));
        }
        Assert.Equal(0, temp.Store.RetryUnsaved());
        Assert.Equal("typed while the file was held", temp.Open().Notes.Single().Content);
        Assert.Null(deleteError);
    }
}
