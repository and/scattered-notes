using ScatteredNotes.Core.Models;
using ScatteredNotes.Core.Storage;

namespace ScatteredNotes.Core.Tests;

/// <summary>
/// Changes made elsewhere that the folder watcher did not report (a network share, a burst of events that
/// overflowed, a drive that dropped) are still found: by a look at the folder when the app comes to the front,
/// and by reading the folder again when the watcher says it lost track.
/// </summary>
public class MissedChangeTests
{
    [Fact]
    public async Task ALookAtAnUnchangedFolderDoesNothing()
    {
        using var temp = new TempStore();
        temp.Store.CreateProject("Work");
        temp.Store.CreateNote("One", "text");
        temp.Store.CreateNote("Two", "text", CategoryType.Project, "Work");
        File.WriteAllText(Path.Combine(temp.Root, "Top.md"), "at the top of the folder");
        temp.Store.LoadAll();
        var changes = 0;
        temp.Store.Changed += (_, _) => changes++;

        Assert.False(await temp.Store.ReloadIfFolderChangedAsync());
        Assert.Equal(0, changes);
    }

    [Fact]
    public async Task ALookFindsWhatWasChangedAddedAndRemovedElsewhere()
    {
        using var temp = new TempStore();
        var changed = temp.Store.CreateNote("Changed", "text");
        var gone = temp.Store.CreateNote("Gone", "text");

        File.AppendAllText(changed.FilePath!, "and more from the phone\n");
        Assert.True(await temp.Store.ReloadIfFolderChangedAsync());
        Assert.Contains("and more from the phone", temp.Store.Notes.Single(n => n.Id == changed.Id).Content);

        File.Delete(gone.FilePath!);
        Assert.True(await temp.Store.ReloadIfFolderChangedAsync());
        Assert.DoesNotContain(temp.Store.Notes, n => n.Id == gone.Id);

        File.WriteAllText(Path.Combine(temp.Store.InboxPath, "new.md"), "from elsewhere");
        Assert.True(await temp.Store.ReloadIfFolderChangedAsync());
        Assert.Equal(2, temp.Store.Notes.Count);

        Directory.CreateDirectory(Path.Combine(temp.Store.ProjectsPath, "Made elsewhere"));
        Assert.True(await temp.Store.ReloadIfFolderChangedAsync());
        Assert.Equal("Made elsewhere", temp.Store.Projects.Single().Name);

        Assert.False(await temp.Store.ReloadIfFolderChangedAsync());
    }

    [Fact]
    public async Task AWatcherThatLostTrackIsStartedAgainAfterTheFolderIsRead()
    {
        using var temp = new TempStore();
        using var store = new NoteStore(temp.Settings, enableFileWatcher: true, timeZone: TempStore.Kolkata);
        Assert.True(store.IsWatching);
        var asked = 0;
        store.FilesChangedExternally += (_, _) => asked++;

        // What the system raises when more files changed at once than it could report
        store.OnWatcherError(store, new ErrorEventArgs(new InternalBufferOverflowException()));

        // The app is asked to read the folder, since anything may have changed
        Assert.Equal(1, asked);
        Assert.False(store.IsWatching);
        await store.LoadAllAsync();
        Assert.True(store.IsWatching);
    }

    [Fact]
    public void AWatcherThatLostTrackIsAlsoStartedAgainByTheRegularCheck()
    {
        using var temp = new TempStore();
        using var store = new NoteStore(temp.Settings, enableFileWatcher: true, timeZone: TempStore.Kolkata);
        store.OnWatcherError(store, new ErrorEventArgs(new IOException("the network name is no longer available")));
        Assert.False(store.IsWatching);
        Assert.True(store.RetryFolder());
        Assert.True(store.IsWatching);
    }
}
