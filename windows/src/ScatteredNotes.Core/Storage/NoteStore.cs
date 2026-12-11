using System.Collections.Concurrent;
using System.ComponentModel;
using System.Text.Json;
using ScatteredNotes.Core.Agenda;
using ScatteredNotes.Core.Models;

namespace ScatteredNotes.Core.Storage;

/// <summary>
/// Reads and writes the notes folder. Call it from one thread (the UI thread); file watcher callbacks only
/// raise <see cref="FilesChangedExternally"/>, and the app reloads on its own thread.
///
/// Data safety rules: writes are atomic; a moved note's new file is written before the old one is removed;
/// loading never writes a note file; files that cannot be read are left alone; a file another device or app
/// changed is read before anything is saved over it (see <see cref="ReloadIfChanged"/>); a note that could not
/// be written stays in <see cref="Notes"/> and is written again later (see <see cref="RetryUnsaved"/>).
/// </summary>
public sealed class NoteStore : IDisposable
{
    public const string MetadataFileName = ".metadata.json";

    private readonly AppSettings _settings;
    private readonly bool _enableFileWatcher;
    private readonly TimeZoneInfo _timeZone;
    private FileSystemWatcher? _watcher;
    private Timer? _debounce;
    /// <summary>Paths the watcher reported since the last reload, checked against <see cref="_knownFiles"/> once the events settle.</summary>
    private readonly ConcurrentDictionary<string, byte> _reportedPaths = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>
    /// Parsed notes by file path, reused by <see cref="LoadAll"/> while a file's modification time and size are
    /// unchanged, so a reload only reads the files that changed.
    /// </summary>
    private readonly Dictionary<string, CachedFile> _fileCache = new(StringComparer.OrdinalIgnoreCase);
    private sealed record CachedFile(DateTime Modified, long Size, Note Note);

    /// <summary>
    /// The modification time and size of each note file as the app last read or wrote it. The watcher thread
    /// reads this to tell the app's own writes from changes made elsewhere, so it is safe to use from any thread.
    /// </summary>
    private readonly ConcurrentDictionary<string, (DateTime Modified, long Size)> _knownFiles = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>Agenda items per note, valid while the note's text and update time are unchanged, because the update time decides what relative words without a <c>📅</c> marker resolve to.</summary>
    private readonly Dictionary<Guid, CachedAgenda> _agendaCache = [];
    /// <summary>The <c>@people</c> of each note, valid while its text is unchanged, so the sidebar does not rescan every note on each save.</summary>
    private readonly Dictionary<Guid, (string Content, IReadOnlyList<string> Names)> _peopleCache = [];

    /// <param name="Day">The day the items were worked out on: a repeating to-do has other items the next day.</param>
    private sealed record CachedAgenda(string Content, DateTimeOffset UpdatedAt, DateOnly Day, List<AgendaItem> Items);

    private List<Note> _notes = [];

    /// <summary>
    /// Notes whose last save could not be written, by ID, each with the file path it had before that save. They
    /// stay in <see cref="Notes"/> as edited, across reloads, until <see cref="RetryUnsaved"/> gets them on disk.
    /// </summary>
    private readonly Dictionary<Guid, Unsaved> _unsaved = [];

    /// <param name="Base">The note as it was on disk when the save failed; null for a note that was new.</param>
    /// <param name="ChangedElsewhere">The file was changed by another device or app while this edit waited.</param>
    private sealed record Unsaved(Note Note, Note? Base, bool ChangedElsewhere = false);

    /// <summary>How many notes are waiting to be written because their last save failed.</summary>
    public int UnsavedCount => _unsaved.Count;

    /// <summary>Whether this note's last save failed and it is still waiting to be written.</summary>
    public bool IsUnsaved(Guid id) => _unsaved.ContainsKey(id);

    /// <summary>Notes, pinned first, then most recently updated.</summary>
    public IReadOnlyList<Note> Notes => _notes;
    public IReadOnlyList<ProjectArea> Projects { get; private set; } = [];

    /// <summary>Raised after notes or projects change.</summary>
    public event EventHandler? Changed;

    /// <summary>Raised on a background thread when files change outside the app; reload with <see cref="LoadAll"/>.</summary>
    public event EventHandler? FilesChangedExternally;

    /// <summary>Raised when a note could not be written. The edit is still in the editor and is retried on the next save.</summary>
    public event EventHandler<Exception>? SaveFailed;

    /// <summary>Raised when a note's file could not be deleted. The note stays.</summary>
    public event EventHandler<Exception>? DeleteFailed;

    /// <summary>Raised when a project could not be created or deleted.</summary>
    public event EventHandler<Exception>? ProjectChangeFailed;

    /// <summary>
    /// Why the notes folder could not be read, for example a drive that is not connected or a folder this
    /// account may not open; null when the last read worked. The app stays open, shows the notes it had, and
    /// <see cref="RetryFolder"/> reads the folder again.
    /// </summary>
    public Exception? LoadError { get; private set; }

    /// <summary>Whether changes made in the folder by other apps are being followed.</summary>
    public bool IsWatching => _watcher is not null && !_watchFailed;

    /// <summary>The watcher said it lost track; it is started afresh after the next load.</summary>
    private volatile bool _watchFailed;

    /// <param name="loadNow">
    /// false leaves the store empty until <see cref="LoadAllAsync"/> is called, so an app can show its window
    /// first and read a large or slow folder without freezing it.
    /// </param>
    public NoteStore(AppSettings settings, bool enableFileWatcher = true, TimeZoneInfo? timeZone = null, bool loadNow = true)
    {
        _settings = settings;
        _enableFileWatcher = enableFileWatcher;
        _timeZone = timeZone ?? TimeZoneInfo.Local;
        if (loadNow)
        {
            LoadAll();
            if (enableFileWatcher) StartWatching();
        }
        _settings.PropertyChanged += OnSettingsChanged;
    }

    public void Dispose()
    {
        _settings.PropertyChanged -= OnSettingsChanged;
        StopWatching();
    }

    private void OnSettingsChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName != nameof(AppSettings.NotesDirectory)) return;
        LoadAll();
        if (_enableFileWatcher) StartWatching();
    }

    // MARK: Folders

    public string RootPath => _settings.NotesDirectory;
    public string InboxPath => Path.Combine(RootPath, "Inbox");
    public string ProjectsPath => Path.Combine(RootPath, "Projects");
    /// <summary>Where areas were kept before tags replaced them; see <see cref="MoveAreaNotesToInbox"/>.</summary>
    public string AreasPath => Path.Combine(RootPath, "Areas");

    /// <summary>The app's own folders, never read as loose project folders.</summary>
    private static readonly string[] AppFolders = ["Inbox", "Projects", "Areas"];

    /// <summary>Where the Mac, iPhone and Android apps keep the pictures of notes, at the top of the notes folder.</summary>
    public const string AttachmentsFolder = "attachments";

    /// <summary>
    /// Top-level folders of the notes folder that hold notes but aren't the app's own, as an Obsidian vault has.
    /// Each shows as a project of the same name and its notes stay where they are.
    /// </summary>
    private HashSet<string> _looseFolders = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>
    /// Creates only the notes folder. Inbox/ and Projects/ are made when a note or project first needs them, so
    /// a folder shared with Obsidian doesn't fill up with empty folders.
    /// </summary>
    public void SetupDirectories() => Directory.CreateDirectory(RootPath);

    // MARK: Loading

    public void LoadAll()
    {
        try
        {
            ReadFolder();
            LoadError = null;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // The notes as last read stay, so nothing looks deleted while the folder is away
            LoadError = e;
        }
        Changed?.Invoke(this, EventArgs.Empty);
    }

    /// <summary>
    /// Reads the folder again after it could not be read, and follows its changes again if that could not be
    /// started. Call it now and then; it does nothing when all is well. Returns true when the folder is readable.
    /// </summary>
    public bool RetryFolder()
    {
        if (LoadError is not null) LoadAll();
        if (LoadError is null && _enableFileWatcher && !IsWatching) StartWatching();
        return LoadError is null;
    }

    /// <summary>
    /// Counts every change this store makes to its notes. A folder read on another thread is used only when the
    /// count is still what it was when the read began; otherwise it may be older than a save made meanwhile.
    /// </summary>
    private int _version;

    /// <summary>
    /// <see cref="LoadAll"/> with the reading and parsing of files done off the calling thread, so the window
    /// stays responsive with a large folder or a slow drive. What was read is put in place back on the calling
    /// thread. If a note was saved here while the folder was being read, it is read again.
    /// </summary>
    public async Task LoadAllAsync()
    {
        for (var attempt = 0; attempt < 3; attempt++)
        {
            var version = _version;
            var root = RootPath;
            var cache = new Dictionary<string, CachedFile>(_fileCache, StringComparer.OrdinalIgnoreCase);
            FolderSnapshot? snapshot = null;
            Exception? error = null;
            await Task.Run(() =>
            {
                try
                {
                    snapshot = ReadSnapshot(root, cache);
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException)
                {
                    error = e;
                }
            });
            if (version != _version || !SamePath(root, RootPath)) continue;
            if (snapshot is not null) Apply(snapshot);
            LoadError = error;
            if (error is null && _enableFileWatcher && !IsWatching) StartWatching();
            Changed?.Invoke(this, EventArgs.Empty);
            return;
        }
        // Saves keep coming in; read it here and now
        LoadAll();
    }

    /// <summary>What a read of the notes folder found. Made on any thread; nothing in the store is touched.</summary>
    private sealed record FolderSnapshot(
        List<ProjectArea> Projects, HashSet<string> LooseFolders, List<Note> Notes, Dictionary<string, CachedFile> Files, bool HasAreas);

    private void ReadFolder() => Apply(ReadSnapshot(RootPath, _fileCache));

    /// <param name="cache">Files as last parsed; one whose time and size are unchanged is not read again. Only read here.</param>
    private static FolderSnapshot ReadSnapshot(string root, IReadOnlyDictionary<string, CachedFile> cache)
    {
        var inboxPath = Path.Combine(root, "Inbox");
        var projectsPath = Path.Combine(root, "Projects");
        var areasPath = Path.Combine(root, "Areas");
        Directory.CreateDirectory(root);
        var projects = DiscoverFolders(projectsPath, CategoryType.Project);
        var areas = DiscoverFolders(areasPath, CategoryType.Area);
        var loose = DiscoverLooseFolders(root);
        var files = new Dictionary<string, CachedFile>(StringComparer.OrdinalIgnoreCase);

        var loaded = new List<Note>();
        loaded.AddRange(LoadNotes(inboxPath, CategoryType.Inbox, null, root, cache, files));
        // Notes at the top of the notes folder, as in an Obsidian vault, show in the Inbox
        loaded.AddRange(LoadNotes(root, CategoryType.Inbox, null, root, cache, files));
        foreach (var project in projects)
            loaded.AddRange(LoadNotes(Path.Combine(projectsPath, project.Name), CategoryType.Project, project.Name, root, cache, files));
        foreach (var folder in loose)
            loaded.AddRange(LoadNotes(Path.Combine(root, folder.Name), CategoryType.Project, folder.Name, root, cache, files));
        foreach (var area in areas)
            loaded.AddRange(LoadNotes(Path.Combine(areasPath, area.Name), CategoryType.Area, area.Name, root, cache, files));

        // Two files can hold the same note: a crash while moving it leaves its file in two folders, and a sync
        // service that could not merge two edits keeps the losing one beside the note ("… (conflicted copy).md",
        // "….sync-conflict-….md"). The newest shows as the note. Another that says the same is left out, and one
        // that says something else shows as a note of its own, so no version is out of sight. No file is touched
        var newest = new Dictionary<Guid, Note>();
        foreach (var note in loaded)
        {
            if (!newest.TryGetValue(note.Id, out var seen) || seen.UpdatedAt <= note.UpdatedAt) newest[note.Id] = note;
        }
        var shown = new List<Note>();
        var ids = loaded.Select(n => n.Id).ToHashSet();
        foreach (var note in loaded)
        {
            var winner = newest[note.Id];
            if (winner.FilePath == note.FilePath) shown.Add(note);
            else if (ConflictCopy(winner, note) is { } copy && ids.Add(copy.Id)) shown.Add(copy);
        }

        return new FolderSnapshot(
            // A loose folder named like a project in Projects/ shows once; its notes still load
            projects.Concat(loose.Where(l => !projects.Any(p => string.Equals(p.Name, l.Name, StringComparison.OrdinalIgnoreCase))))
                .OrderBy(p => p.Name, StringComparer.CurrentCultureIgnoreCase)
                .ToList(),
            loose.Select(p => p.Name).ToHashSet(StringComparer.OrdinalIgnoreCase),
            shown, files, Directory.Exists(areasPath));
    }

    /// <summary>Puts what a read of the folder found in place. Only on the thread the store is used from.</summary>
    private void Apply(FolderSnapshot snapshot)
    {
        _looseFolders = snapshot.LooseFolders;
        Projects = snapshot.Projects;

        // Forget files that are gone, so the caches never outgrow the folder
        foreach (var path in _fileCache.Keys.Where(p => !snapshot.Files.ContainsKey(p)).ToList()) Forget(path);
        foreach (var (path, file) in snapshot.Files) Remember(path, file.Modified, file.Size, file.Note);

        var loaded = snapshot.Notes.ToList();
        // A note still waiting to be written shows as edited, not as the older text on disk
        foreach (var (id, waiting) in _unsaved.ToList())
        {
            // A version saved elsewhere since then is not saved over when the edit is written (see RetryUnsaved)
            if (waiting.Base is { } known && loaded.FirstOrDefault(n => n.Id == id) is { } onDisk &&
                (onDisk.Title != known.Title || onDisk.Content != known.Content))
                _unsaved[id] = waiting with { ChangedElsewhere = true };
            loaded.RemoveAll(n => n.Id == id);
            loaded.Add(waiting.Note);
        }
        var liveIds = loaded.Select(n => n.Id).ToHashSet();
        foreach (var id in _agendaCache.Keys.Where(id => !liveIds.Contains(id)).ToList()) _agendaCache.Remove(id);
        foreach (var id in _peopleCache.Keys.Where(id => !liveIds.Contains(id)).ToList()) _peopleCache.Remove(id);

        _notes = loaded;
        _version++;
        SortNotes();
        if (snapshot.HasAreas || _notes.Any(n => n.CategoryType == CategoryType.Area)) MoveAreaNotesToInbox();
    }

    /// <summary>
    /// Areas were replaced by tags, as in the Mac app. Moves each note still in an area (written by an older
    /// version, perhaps on another device) to the Inbox tagged with the area's name, then removes area folders
    /// left with nothing but their icon file. A note is written to the Inbox before its old file is removed.
    /// </summary>
    private void MoveAreaNotesToInbox()
    {
        foreach (var note in _notes.Where(n => n.CategoryType == CategoryType.Area).ToList())
        {
            var tag = Mentions.TagNameForArea(note.TargetName ?? "");
            var content = note.Content;
            if (!Mentions.Names(Mentions.Kind.Tag, content).Contains(tag, StringComparer.OrdinalIgnoreCase))
            {
                var body = content.Trim('\n', '\r');
                content = body.Length == 0 ? "#" + tag : body + "\n\n#" + tag;
            }
            Save(note with { Content = content, CategoryType = CategoryType.Inbox, TargetName = null, Tags = Mentions.Names(Mentions.Kind.Tag, content) });
        }

        if (!Directory.Exists(AreasPath)) return;
        try
        {
            foreach (var dir in Directory.EnumerateDirectories(AreasPath))
            {
                var files = Directory.EnumerateFileSystemEntries(dir).Select(Path.GetFileName).ToList();
                if (files.All(f => f is MetadataFileName or ".DS_Store" or "desktop.ini")) Directory.Delete(dir, recursive: true);
            }
            if (Directory.EnumerateFileSystemEntries(AreasPath).Select(Path.GetFileName).All(f => f is ".DS_Store" or "desktop.ini"))
                Directory.Delete(AreasPath, recursive: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // An empty folder left behind harms nothing; the next load tries again
        }
    }

    private static bool IsHidden(string path)
    {
        if (Path.GetFileName(path).StartsWith('.')) return true;
        if (!OperatingSystem.IsWindows()) return false;
        try
        {
            return File.GetAttributes(path).HasFlag(FileAttributes.Hidden);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // Gone or locked between being listed and being looked at; reading it decides what happens next
            return false;
        }
    }

    private static List<ProjectArea> DiscoverFolders(string parent, CategoryType type)
    {
        if (!Directory.Exists(parent)) return [];
        return Directory.EnumerateDirectories(parent)
            .Where(dir => !IsHidden(dir))
            .Select(dir => new ProjectArea(Path.GetFileName(dir), type, ReadIcon(dir)))
            .OrderBy(p => p.Name, StringComparer.CurrentCultureIgnoreCase)
            .ToList();
    }

    private static List<ProjectArea> DiscoverLooseFolders(string root)
    {
        if (!Directory.Exists(root)) return [];
        return Directory.EnumerateDirectories(root)
            .Where(dir => !IsHidden(dir) && !AppFolders.Contains(Path.GetFileName(dir), StringComparer.OrdinalIgnoreCase))
            .Where(dir => Directory.EnumerateFiles(dir, "*.md").Any(f => !IsHidden(f)))
            .Select(dir => new ProjectArea(Path.GetFileName(dir), CategoryType.Project, ReadIcon(dir)))
            .ToList();
    }

    private static string? ReadIcon(string dir)
    {
        var path = Path.Combine(dir, MetadataFileName);
        if (!File.Exists(path)) return null;
        try
        {
            return JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllBytes(path))?.GetValueOrDefault("icon");
        }
        catch (Exception)
        {
            return null;
        }
    }

    private static List<Note> LoadNotes(string directory, CategoryType category, string? targetName, string root,
        IReadOnlyDictionary<string, CachedFile> cache, Dictionary<string, CachedFile> files)
    {
        if (!Directory.Exists(directory)) return [];
        var result = new List<Note>();
        foreach (var file in Directory.EnumerateFiles(directory))
        {
            if (!file.EndsWith(".md", StringComparison.OrdinalIgnoreCase) || IsHidden(file)) continue;
            var note = CachedOrParsedNote(file, root, cache, files);
            if (note is null) continue;
            // Frontmatter without a destination takes it from the folder
            if (note.CategoryType == CategoryType.Inbox && category != CategoryType.Inbox)
                note = note with { CategoryType = category, TargetName = targetName };
            result.Add(note);
        }
        return result;
    }

    /// <summary>
    /// The parsed note at <paramref name="file"/>, read from disk only when the file changed since it was last
    /// parsed. Each file read or still as cached goes into <paramref name="files"/>; one that cannot be read
    /// does not, so it is read again next time.
    /// </summary>
    private static Note? CachedOrParsedNote(string file, string root, IReadOnlyDictionary<string, CachedFile> cache, Dictionary<string, CachedFile> files)
    {
        FileInfo info;
        cache.TryGetValue(file, out var cached);
        try
        {
            info = new FileInfo(file);
            if (cached is not null && cached.Modified == info.LastWriteTimeUtc && cached.Size == info.Length)
            {
                files[file] = cached;
                return cached.Note;
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return null;
        }

        string? raw;
        try
        {
            raw = AtomicFile.ReadUtf8(file);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // One file that cannot be read (locked, or not allowed) does not stop the other notes from loading
            return null;
        }
        if (raw is null) return null;
        // A file without an ID of its own (one written by Obsidian, say) keeps the ID it was given when first
        // read, so a note open in the editor is still the same note after another app changes its file. That
        // ID comes from where the file is in the notes folder, so it is the same at every launch
        var note = NoteFormat.Parse(raw, file, cached?.Note.Id ?? NoteFormat.StableId(Path.GetRelativePath(root, file)));
        files[file] = new CachedFile(info.LastWriteTimeUtc, info.Length, note);
        return note;
    }

    private void Remember(string file, DateTime modified, long size, Note note)
    {
        _fileCache[file] = new CachedFile(modified, size, note);
        _knownFiles[file] = (modified, size);
    }

    private void Forget(string file)
    {
        _fileCache.Remove(file);
        _knownFiles.TryRemove(file, out _);
    }

    /// <summary>
    /// Whether a note file is no longer as the app last read or wrote it: changed, removed, or new. Safe to call
    /// from any thread.
    /// </summary>
    private bool ChangedSinceKnown(string file)
    {
        var known = _knownFiles.TryGetValue(file, out var stamp);
        try
        {
            var info = new FileInfo(file);
            if (!info.Exists) return known;
            return !known || stamp.Modified != info.LastWriteTimeUtc || stamp.Size != info.Length;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return true;
        }
    }

    /// <summary>
    /// Reads the folder again when the file of note <paramref name="id"/> changed on disk since it was last read,
    /// e.g. when another device saved it and the watcher did not report it. Call it before saving a change to a
    /// note, so a version that has not been seen is never saved over. Costs one file lookup when nothing changed.
    /// Returns whether it reloaded.
    /// </summary>
    public bool ReloadIfChanged(Guid id)
    {
        if (_notes.FirstOrDefault(n => n.Id == id)?.FilePath is not { } path || !ChangedSinceKnown(path)) return false;
        LoadAll();
        return true;
    }

    // MARK: Notes

    public Note CreateNote(
        string title = "",
        string content = "",
        CategoryType category = CategoryType.Inbox,
        string? targetName = null,
        IReadOnlyList<string>? tags = null)
    {
        var note = NewNote(title, content, category, targetName, tags);
        Save(note);
        return _notes.FirstOrDefault(n => n.Id == note.Id) ?? note;
    }

    /// <summary>
    /// Creates a note for a caller that has the only copy of the text, such as Quick Capture: null when the file
    /// could not be written, with the reason in <paramref name="error"/>, so the caller keeps the text and says
    /// why. <see cref="SaveFailed"/> is not raised.
    /// </summary>
    public Note? TryCreateNote(
        string title, string content, CategoryType category, string? targetName, IReadOnlyList<string>? tags, out Exception? error)
    {
        var note = NewNote(title, content, category, targetName, tags);
        return Write(note, out _, out error) ? _notes.FirstOrDefault(n => n.Id == note.Id) ?? note : null;
    }

    private static Note NewNote(string title, string content, CategoryType category, string? targetName, IReadOnlyList<string>? tags)
    {
        var now = DateTimeOffset.UtcNow;
        return new Note
        {
            Title = title,
            Content = content,
            CategoryType = category,
            TargetName = targetName,
            CreatedAt = now,
            UpdatedAt = now,
            Tags = tags ?? [],
        };
    }

    /// <summary>
    /// Writes the note to disk and updates <see cref="Notes"/>. Returns false when the file could not be written.
    /// The edit is not dropped then: the note stays in <see cref="Notes"/> as edited, and
    /// <see cref="RetryUnsaved"/> writes it later.
    /// </summary>
    public bool Save(Note note)
    {
        if (_unsaved.TryGetValue(note.Id, out var waiting) && waiting.ChangedElsewhere)
        {
            // The file now holds a version from elsewhere. This edit joins the waiting one, which goes beside
            // that version as a copy (see RetryUnsaved), never over it
            KeepUnsaved(note with { UpdatedAt = DateTimeOffset.UtcNow }, waiting.Base);
            return false;
        }
        var before = _notes.FirstOrDefault(n => n.Id == note.Id);
        if (Write(note, out var updated, out var error)) return true;
        // Kept with the path it had, so writing it again moves or creates the file as this save would have
        KeepUnsaved(updated with { FilePath = note.FilePath }, before);
        SaveFailed?.Invoke(this, error!);
        return false;
    }

    private void KeepUnsaved(Note note, Note? before)
    {
        _version++;
        // A note already waiting keeps the version it was first typed over
        _unsaved[note.Id] = _unsaved.TryGetValue(note.Id, out var waiting) ? waiting with { Note = note } : new Unsaved(note, before);
        var index = _notes.FindIndex(n => n.Id == note.Id);
        if (index >= 0) _notes[index] = note;
        else _notes.Insert(0, note);
        SortNotes();
        Changed?.Invoke(this, EventArgs.Empty);
    }

    /// <summary>
    /// Writes the notes whose save failed. Call it now and then while <see cref="UnsavedCount"/> is not zero, and
    /// before quitting. A note whose file was changed elsewhere in the meantime is not saved over: the edit is
    /// kept beside it as "(conflicting copy)". Returns how many are still unsaved.
    /// </summary>
    public int RetryUnsaved()
    {
        var reload = false;
        foreach (var (note, _, changedElsewhere) in _unsaved.Values.ToList())
        {
            if (changedElsewhere || (note.FilePath is { } path && ChangedSinceKnown(path)))
            {
                if (!Write(ConflictingCopy(note), out _, out _)) continue;
                _unsaved.Remove(note.Id);
                reload = true;
            }
            else
            {
                Write(note, out _, out _, force: true);
            }
        }
        if (reload) LoadAll();
        return _unsaved.Count;
    }

    /// <summary>
    /// A second file with the ID of <paramref name="note"/>, as a note of its own, or null when it says the same
    /// as the note. It keeps its file, so opening, editing and deleting it work on that file; the first save
    /// writes its new ID and title into it. The ID comes from the note and the text, the way the Mac app makes
    /// the ID of a version iCloud could not merge, so it is the same on every load and every device.
    /// </summary>
    internal static Note? ConflictCopy(Note note, Note other)
    {
        if (other.Content == note.Content && other.Title == note.Title) return null;
        var digest = System.Security.Cryptography.SHA256.HashData(
            System.Text.Encoding.UTF8.GetBytes(note.IdString + "\n" + other.Title + "\n" + other.Content));
        var title = (other.Title.Length == 0 ? other.DisplayTitle : other.Title) + " (conflicting copy)";
        return other with { Id = new Guid(digest.AsSpan(0, 16), bigEndian: true), Title = title };
    }

    private static Note ConflictingCopy(Note note) =>
        NewNote(note.DisplayTitle + " (conflicting copy)", note.Content, note.CategoryType, note.TargetName, note.Tags);

    /// <summary>
    /// Writes each unsaved note into <paramref name="directory"/>, outside the notes folder, for when the app quits
    /// while the notes folder still cannot be written. <see cref="RecoverUnsavedCopies"/> puts them back at the
    /// next start. Returns false when a copy could not be written either.
    /// </summary>
    public bool WriteUnsavedCopies(string directory)
    {
        try
        {
            if (_unsaved.Count > 0) Directory.CreateDirectory(directory);
            foreach (var (note, _, _) in _unsaved.Values)
                AtomicFile.WriteAllText(Path.Combine(directory, note.IdString + ".md"), NoteFormat.Serialize(note));
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    /// <summary>
    /// Puts back the notes <see cref="WriteUnsavedCopies"/> left in <paramref name="directory"/>. A copy newer than
    /// its note replaces the note's text; a note saved elsewhere since then is left alone and the copy is kept
    /// beside it as "(conflicting copy)". A copy is removed only once it is safely in the notes folder. Returns
    /// how many were put back.
    /// </summary>
    public int RecoverUnsavedCopies(string directory)
    {
        if (!Directory.Exists(directory)) return 0;
        var recovered = 0;
        foreach (var file in Directory.EnumerateFiles(directory, "*.md").ToList())
        {
            try
            {
                if (AtomicFile.ReadUtf8(file) is not { } raw) continue;
                var copy = NoteFormat.Parse(raw);
                var existing = _notes.FirstOrDefault(n => n.Id == copy.Id);
                var written = existing switch
                {
                    null => Write(copy, out _, out _),
                    _ when existing.Title == copy.Title && existing.Content == copy.Content => true,
                    _ when existing.UpdatedAt <= copy.UpdatedAt =>
                        Write(existing with { Title = copy.Title, Content = copy.Content, Tags = copy.Tags, CategoryType = copy.CategoryType, TargetName = copy.TargetName, IsPinned = copy.IsPinned }, out _, out _),
                    _ => Write(ConflictingCopy(copy), out _, out _),
                };
                if (!written) continue;
                File.Delete(file);
                recovered++;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                // Left where it is for the next start
            }
        }
        return recovered;
    }

    /// <param name="updated">The note as it was, or would have been, written: with its dates and new update time.</param>
    /// <param name="force">Write even when nothing differs from <see cref="Notes"/>, as for a note that is there but not on disk.</param>
    private bool Write(Note note, out Note updated, out Exception? error, bool force = false)
    {
        error = null;
        updated = note;
        var existing = _notes.FirstOrDefault(n => n.Id == note.Id);
        if (!force && existing is not null && existing.HasSameContent(note) && note.FilePath is not null && !_unsaved.ContainsKey(note.Id)) return true;

        updated = note with { UpdatedAt = DateTimeOffset.UtcNow, TargetName = NormalizedTarget(note) };
        updated = updated with
        {
            Content = AgendaExtractor.ResolvingDates(updated.Content, existing?.Content, existing?.UpdatedAt, updated.UpdatedAt, _timeZone),
        };
        var destination = TargetDirectory(updated.CategoryType, updated.TargetName);

        string? stale = null;
        string filePath;
        if (updated.FilePath is { } current && IsHomeFolder(Path.GetDirectoryName(current), updated.CategoryType, updated.TargetName))
        {
            filePath = current;
        }
        else
        {
            // Moved to another folder, or new. The old file goes only after the new one is safely on disk,
            // so a crash in between leaves a duplicate, never a lost note
            if (updated.FilePath is { } old && File.Exists(old)) stale = old;
            try
            {
                filePath = UniqueFilePath(updated, destination);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                error = e;
                return false;
            }
            updated = updated with { FilePath = filePath };
        }

        _version++;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(filePath)!);
            var text = NoteFormat.Serialize(updated);
            // A file held by a sync client or antivirus is waited for only briefly, since this runs while the
            // user types: the note is kept and written again in a few seconds (see RetryUnsaved)
            AtomicFile.WriteAllText(filePath, text, AtomicFile.BriefRetries);
            // The file as written is what is known of it now, so a later change is recognised as coming from elsewhere
            RememberWritten(filePath, text);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            error = e;
            return false;
        }

        if (stale is not null && !SamePath(stale, filePath))
        {
            try
            {
                AtomicFile.WithRetry(() => File.Delete(stale), AtomicFile.BriefRetries);
                Forget(stale);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                // The note is safe at its new path; the leftover copy is hidden as a duplicate on load
            }
        }

        _unsaved.Remove(updated.Id);
        var written = updated;
        var index = _notes.FindIndex(n => n.Id == written.Id);
        if (index >= 0) _notes[index] = written;
        else _notes.Insert(0, written);
        SortNotes();
        Changed?.Invoke(this, EventArgs.Empty);
        return true;
    }

    /// <summary>
    /// Moves a deleted file or folder to the system's trash and says whether it went. null deletes for good, as
    /// on a system without a trash. The app sets it to <see cref="Trash.ForThisSystem"/>.
    /// </summary>
    public Func<string, bool>? MoveToTrash { get; set; }

    public enum DeleteOutcome
    {
        /// <summary>In the Recycle Bin or Trash, where it can be brought back.</summary>
        Trashed,
        /// <summary>Gone for good.</summary>
        Deleted,
        /// <summary>The trash would not take it. Nothing was deleted; ask before deleting for good.</summary>
        TrashUnavailable,
        /// <summary>Could not be deleted; <see cref="DeleteFailed"/> or <see cref="ProjectChangeFailed"/> says why.</summary>
        Failed,
    }

    /// <summary>
    /// Deletes a note: into the trash when there is one (see <see cref="MoveToTrash"/>), otherwise, or with
    /// <paramref name="permanently"/>, for good.
    /// </summary>
    public DeleteOutcome Delete(Note note, bool permanently = false)
    {
        _version++;
        var outcome = DeleteOutcome.Deleted;
        if (note.FilePath is { } path && File.Exists(path))
        {
            try
            {
                if (!permanently && MoveToTrash is { } trash)
                {
                    if (!trash(path)) return DeleteOutcome.TrashUnavailable;
                    outcome = DeleteOutcome.Trashed;
                }
                else
                {
                    AtomicFile.WithRetry(() => File.Delete(path));
                }
                Forget(path);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                DeleteFailed?.Invoke(this, e);
                return DeleteOutcome.Failed;
            }
        }
        _notes.RemoveAll(n => n.Id == note.Id);
        _unsaved.Remove(note.Id);
        _agendaCache.Remove(note.Id);
        _peopleCache.Remove(note.Id);
        Changed?.Invoke(this, EventArgs.Empty);
        return outcome;
    }

    public bool Move(Note note, CategoryType category, string? targetName) =>
        Save(Latest(note) with { CategoryType = category, TargetName = targetName });

    public bool TogglePin(Note note)
    {
        var latest = Latest(note);
        return Save(latest with { IsPinned = !latest.IsPinned });
    }

    /// <summary>
    /// Flips the checkbox on a line of a note. When the note's file was changed elsewhere since it was read, the
    /// newer text is loaded and nothing is flipped: the line number came from the older text.
    /// <paramref name="occurrence"/> is the day to tick of a repeating to-do.
    /// </summary>
    public void ToggleChecklistItem(Guid noteId, int lineIndex, DateOnly? occurrence = null)
    {
        var seen = _notes.FirstOrDefault(n => n.Id == noteId)?.Content;
        ReloadIfChanged(noteId);
        if (_notes.FirstOrDefault(n => n.Id == noteId) is not { } note || note.Content != seen) return;
        Save(note with { Content = Checklist.ToggleLine(lineIndex, note.Content, occurrence, AgendaExtractor.DayOf(DateTimeOffset.UtcNow, _timeZone)) });
    }

    /// <summary>
    /// The note as it is on disk now, for a change that does not touch its text (pin, move): the copy the caller
    /// holds may be older than a version another device saved.
    /// </summary>
    private Note Latest(Note note)
    {
        ReloadIfChanged(note.Id);
        return _notes.FirstOrDefault(n => n.Id == note.Id) ?? note;
    }

    private void RememberWritten(string filePath, string text)
    {
        try
        {
            var info = new FileInfo(filePath);
            Remember(filePath, info.LastWriteTimeUtc, info.Length, NoteFormat.Parse(text, filePath));
        }
        catch (IOException)
        {
            // Not known, so the next reload reads the file
            Forget(filePath);
        }
    }

    // MARK: Agenda

    /// <summary>Checklist items and dated lines from every note, for the dashboard.</summary>
    public List<AgendaItem> AgendaItems() => _notes.SelectMany(AgendaItemsFor).ToList();

    /// <summary>Checklist items and dated lines of one note, dated from when each line was written.</summary>
    public List<AgendaItem> AgendaItemsFor(Note note)
    {
        var now = DateTimeOffset.UtcNow;
        var today = AgendaExtractor.DayOf(now, _timeZone);
        if (_agendaCache.TryGetValue(note.Id, out var cached) && cached.UpdatedAt == note.UpdatedAt &&
            cached.Content == note.Content && cached.Day == today)
            return cached.Items;
        var items = AgendaExtractor.Items(note, _timeZone, now);
        _agendaCache[note.Id] = new CachedAgenda(note.Content, note.UpdatedAt, today, items);
        return items;
    }

    /// <summary>The people mentioned in a note as <c>@name</c>, in the order they first appear.</summary>
    public IReadOnlyList<string> PeopleIn(Note note)
    {
        if (_peopleCache.TryGetValue(note.Id, out var cached) && cached.Content == note.Content) return cached.Names;
        var names = note.People;
        _peopleCache[note.Id] = (note.Content, names);
        return names;
    }

    // MARK: Projects

    /// <summary>Creates a project folder and returns the name it got, which may differ to be valid on Windows.</summary>
    /// <remarks>null also when the folder could not be made; <see cref="ProjectChangeFailed"/> says why.</remarks>
    public string? CreateProject(string name, string? icon = null)
    {
        var folder = TryCreateProject(name, icon, out var error);
        if (error is not null) ProjectChangeFailed?.Invoke(this, error);
        return folder;
    }

    /// <summary><see cref="CreateProject"/> for a caller that shows the reason itself: <see cref="ProjectChangeFailed"/> is not raised.</summary>
    public string? TryCreateProject(string name, string? icon, out Exception? error)
    {
        error = null;
        try
        {
            return CreateFolder(ProjectsPath, name, icon);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            error = e;
            LoadAll();
            return null;
        }
    }

    /// <summary>Deletes a project and its notes. False when not everything could be deleted; what is left shows again.</summary>
    public bool DeleteProject(string name) => TryDeleteProject(name) is DeleteOutcome.Trashed or DeleteOutcome.Deleted;

    /// <summary>
    /// Deletes a project and its notes: into the trash when there is one (see <see cref="MoveToTrash"/>), where
    /// the whole folder can be brought back, otherwise, or with <paramref name="permanently"/>, for good.
    /// </summary>
    public DeleteOutcome TryDeleteProject(string name, bool permanently = false)
    {
        var trash = permanently ? null : MoveToTrash;
        try
        {
            DeleteOutcome outcome;
            if (!Directory.Exists(Path.Combine(ProjectsPath, name)) && _looseFolders.Contains(name))
                outcome = DeleteLooseFolderNotes(Path.Combine(RootPath, name), trash);
            else
                outcome = DeleteFolder(Path.Combine(ProjectsPath, name), trash);
            if (outcome != DeleteOutcome.TrashUnavailable) LoadAll();
            return outcome;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // A file held open by another app stops the delete part way; show what is still there
            LoadAll();
            ProjectChangeFailed?.Invoke(this, e);
            return DeleteOutcome.Failed;
        }
    }

    /// <summary>
    /// What deleting a project takes away besides its notes: the other files in its folder, such as pictures
    /// kept there. None for a folder of notes outside Projects, where only the notes are deleted.
    /// </summary>
    public int OtherFilesInProject(string name)
    {
        var dir = Path.Combine(ProjectsPath, name);
        if (!Directory.Exists(dir)) return 0;
        try
        {
            return Directory.EnumerateFiles(dir, "*", SearchOption.AllDirectories)
                .Select(Path.GetFileName)
                .Count(f => f is not (MetadataFileName or ".DS_Store" or "desktop.ini" or "Thumbs.db") && !f!.EndsWith(".md", StringComparison.OrdinalIgnoreCase));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return 0;
        }
    }

    /// <summary>
    /// A loose folder may hold more than notes (an Obsidian vault keeps images and attachments beside them), so
    /// only its notes are deleted, and the folder only when nothing else is left in it.
    /// </summary>
    private static DeleteOutcome DeleteLooseFolderNotes(string dir, Func<string, bool>? trash)
    {
        var files = Directory.EnumerateFiles(dir, "*.md").Where(f => !IsHidden(f)).ToList();
        for (var index = 0; index < files.Count; index++)
        {
            var file = files[index];
            if (trash is null) AtomicFile.WithRetry(() => File.Delete(file));
            // Nothing is gone yet when the first one is refused, so the caller can still ask
            else if (!trash(file) && index == 0) return DeleteOutcome.TrashUnavailable;
            else if (File.Exists(file)) throw new IOException($"\"{Path.GetFileName(file)}\" could not be moved to the {Trash.Name}.");
        }
        if (!Directory.EnumerateFileSystemEntries(dir).Any()) Directory.Delete(dir);
        return trash is null ? DeleteOutcome.Deleted : DeleteOutcome.Trashed;
    }

    private string? CreateFolder(string parent, string name, string? icon)
    {
        var folder = FileNames.SanitizeFolderName(name);
        if (folder.Length == 0) return null;
        // "work" beside "Work" can exist on Linux only. Windows and the Mac, and the tools that sync to them,
        // see one folder there, so a name already used in another spelling means that folder
        folder = ExistingSpelling(parent, folder, lookFirst: true) ?? folder;
        var dir = Path.Combine(parent, folder);
        Directory.CreateDirectory(dir);
        if (!string.IsNullOrEmpty(icon))
            AtomicFile.WriteAllBytes(Path.Combine(dir, MetadataFileName), JsonSerializer.SerializeToUtf8Bytes(new Dictionary<string, string> { ["icon"] = icon }));
        LoadAll();
        return folder;
    }

    private static DeleteOutcome DeleteFolder(string dir, Func<string, bool>? trash)
    {
        if (!Directory.Exists(dir)) return DeleteOutcome.Deleted;
        if (trash is not null) return trash(dir) ? DeleteOutcome.Trashed : DeleteOutcome.TrashUnavailable;
        Directory.Delete(dir, recursive: true);
        return DeleteOutcome.Deleted;
    }

    // MARK: Moving the notes folder

    public sealed class RelocationException(string message) : Exception(message);

    /// <param name="Notes">Notes brought into the new folder.</param>
    /// <param name="OtherFiles">Pictures, project icons and other files brought with them.</param>
    /// <param name="LeftBehind">Files still in the old folder because the new one has another file of that name.</param>
    public sealed record RelocationResult(int Notes, int OtherFiles, IReadOnlyList<string> LeftBehind);

    /// <summary>
    /// Points the app at <paramref name="newRoot"/> and moves every note, project and area folder and their
    /// metadata from the current folder and the default folder into it. Returns the number of notes moved.
    /// </summary>
    public int RelocateStorage(string newRoot, string? defaultRoot = null) => Relocate(newRoot, defaultRoot).Notes;

    /// <summary>
    /// Points the app at <paramref name="newRoot"/>. With <paramref name="move"/>, everything of the notes comes
    /// along from the current folder and the default folder: Inbox, Projects and Areas, the pictures in
    /// <c>attachments</c>, notes at the top of the folder, and folders of notes beside them, with all their
    /// files. Without it, nothing is moved: the folder is used as it is, for one that already holds the notes.
    ///
    /// Everything is copied first, and the old files are removed only after the app has switched over. If a
    /// file cannot be copied, the copies are taken back and nothing changes, so the notes are never left half
    /// in one folder and half in the other.
    /// </summary>
    public RelocationResult Relocate(string newRoot, string? defaultRoot = null, bool move = true)
    {
        var (destination, sources) = RelocationFolders(newRoot, defaultRoot);
        StopWatching();
        try
        {
            var copied = move ? Relocation.Copy(Relocation.Plan(sources), destination) : new Relocation();
            SwitchTo(destination);
            return copied.RemoveSources();
        }
        finally
        {
            // Whatever happened, changes made by other apps are followed again
            if (_enableFileWatcher && !IsWatching) StartWatching();
        }
    }

    /// <summary>
    /// <see cref="Relocate"/> with the copying and removing of files done off the calling thread. If a note is
    /// changed here while the copy runs, nothing is moved and the caller is told to try again.
    /// </summary>
    public async Task<RelocationResult> RelocateAsync(string newRoot, string? defaultRoot = null, bool move = true)
    {
        var (destination, sources) = RelocationFolders(newRoot, defaultRoot);
        StopWatching();
        try
        {
            var version = _version;
            var copied = move
                ? await Task.Run(() => Relocation.Copy(Relocation.Plan(sources), destination))
                : new Relocation();
            if (version != _version)
            {
                await Task.Run(copied.Undo);
                throw new RelocationException("A note was changed while your notes were being moved, so nothing was moved. Try again.");
            }
            SwitchTo(destination);
            return await Task.Run(copied.RemoveSources);
        }
        finally
        {
            if (_enableFileWatcher && !IsWatching) StartWatching();
        }
    }

    /// <summary>How many notes <see cref="Relocate"/> would move into <paramref name="newRoot"/>, without touching anything.</summary>
    public int NotesToRelocate(string newRoot, string? defaultRoot = null)
    {
        var (_, sources) = RelocationFolders(newRoot, defaultRoot);
        return Relocation.Plan(sources).Count(f => f.IsNote);
    }

    /// <summary>The new folder and the folders whose notes move into it: the current one and the default one.</summary>
    private (string Destination, List<string> Sources) RelocationFolders(string newRoot, string? defaultRoot)
    {
        var destination = Path.GetFullPath(newRoot);
        var sources = new List<string> { Path.GetFullPath(RootPath) };
        var fallback = Path.GetFullPath(defaultRoot ?? AppSettings.DefaultNotesDirectory);
        if (!sources.Any(s => SamePath(s, fallback))) sources.Add(fallback);
        sources.RemoveAll(s => SamePath(s, destination));

        if (sources.Any(s => IsInside(destination, s)))
            throw new RelocationException("The new folder can't be inside a folder that currently holds your notes.");
        return (destination, sources);
    }

    private void SwitchTo(string destination)
    {
        Directory.CreateDirectory(destination);
        if (!SamePath(_settings.NotesDirectory, destination))
        {
            // The settings handler reloads and restarts the watcher
            _settings.NotesDirectory = destination;
        }
        else
        {
            LoadAll();
            if (_enableFileWatcher) StartWatching();
        }
    }

    /// <summary>
    /// The files of one move of the notes folder. Uses nothing of the store, so it can run on any thread.
    /// </summary>
    private sealed class Relocation
    {
        private readonly List<(string Source, string Copy, bool IsNote)> _copied = [];
        /// <summary>Originals the new folder already has, to be removed without having been copied.</summary>
        private readonly List<string> _superseded = [];
        private readonly List<string> _leftBehind = [];

        /// <param name="Source">Full path of the file.</param>
        /// <param name="Relative">Where it is in its notes folder, and where it goes in the new one.</param>
        /// <param name="Root">The notes folder it is in now.</param>
        public sealed record PlannedFile(string Source, string Relative, bool IsNote, string Root);

        private static readonly string[] Clutter = [".DS_Store", "desktop.ini", "Thumbs.db"];

        /// <summary>Folders made in the new place and folders walked in the old one, for cleaning up after.</summary>
        private readonly List<string> _madeFolders = [];
        private readonly HashSet<string> _sourceFolders = [];

        /// <summary>Everything of the notes in <paramref name="sources"/>. What is not the app's stays out: other files and folders at the top, such as <c>.obsidian</c>.</summary>
        public static List<PlannedFile> Plan(IEnumerable<string> sources)
        {
            var files = new List<PlannedFile>();
            foreach (var source in sources)
            {
                if (!Directory.Exists(source)) continue;
                var folders = AppFolders.Append(AttachmentsFolder)
                    .Concat(DiscoverLooseFolders(source).Select(f => f.Name))
                    .Distinct(StringComparer.FromComparison(PathComparison));
                foreach (var folder in folders) AddTree(Path.Combine(source, folder), folder, source, files);
                // Notes at the top of the folder, as in an Obsidian vault
                foreach (var file in Directory.EnumerateFiles(source, "*.md").Where(f => !IsHidden(f)))
                    files.Add(new PlannedFile(file, Path.GetFileName(file), true, source));
            }
            return files;
        }

        private static void AddTree(string directory, string relative, string root, List<PlannedFile> files)
        {
            if (!Directory.Exists(directory)) return;
            foreach (var dir in Directory.EnumerateDirectories(directory))
                AddTree(dir, Path.Combine(relative, Path.GetFileName(dir)), root, files);
            foreach (var file in Directory.EnumerateFiles(directory))
            {
                var name = Path.GetFileName(file);
                // Leftovers of a write that was cut short, and what the system scatters, are not worth moving
                if (Clutter.Contains(name) || name.EndsWith(".tmp", StringComparison.OrdinalIgnoreCase)) continue;
                files.Add(new PlannedFile(file, Path.Combine(relative, name), name.EndsWith(".md", StringComparison.OrdinalIgnoreCase), root));
            }
        }

        /// <summary>
        /// Copies the planned files into <paramref name="destination"/> and leaves the originals alone. A note
        /// whose name is taken gets a number. Another file whose name is taken stays where it is, since notes
        /// point at it by name: left out when the one there is the same, reported when it differs. If a copy
        /// fails, the copies made so far are removed and the error is thrown.
        /// </summary>
        public static Relocation Copy(List<PlannedFile> plan, string destination)
        {
            var result = new Relocation();
            try
            {
                result.CopyAll(plan, destination);
                return result;
            }
            catch
            {
                result.Undo();
                throw;
            }
        }

        private void CopyAll(List<PlannedFile> plan, string destination)
        {
            MakeFolder(destination);
            // Fails here, before anything is copied, when the folder cannot be written
            var probe = Path.Combine(destination, $".write-test-{Guid.NewGuid():N}.tmp");
            File.WriteAllBytes(probe, []);
            File.Delete(probe);

            foreach (var file in plan)
            {
                // The file's folder and the folders above it, up to but not the notes folder itself
                for (var folder = Path.GetDirectoryName(file.Source); folder is not null && IsInside(folder, file.Root); folder = Path.GetDirectoryName(folder))
                {
                    if (!_sourceFolders.Add(folder)) break;
                }
                var target = Path.Combine(destination, file.Relative);
                MakeFolder(Path.GetDirectoryName(target)!);
                if (file.IsNote)
                {
                    target = UniqueDestination(Path.GetFileName(target), Path.GetDirectoryName(target)!);
                }
                else if (File.Exists(target))
                {
                    // Project icons already chosen in the new folder win
                    if (Path.GetFileName(target) == MetadataFileName || SameBytes(file.Source, target)) _superseded.Add(file.Source);
                    else _leftBehind.Add(file.Source);
                    continue;
                }
                File.Copy(file.Source, target);
                _copied.Add((file.Source, target, file.IsNote));
            }
        }

        private void MakeFolder(string directory)
        {
            if (Directory.Exists(directory)) return;
            // Each folder that is new, top one first, so Undo can take them away again
            var missing = new List<string>();
            for (var dir = directory; dir is not null && !Directory.Exists(dir); dir = Path.GetDirectoryName(dir)) missing.Add(dir);
            Directory.CreateDirectory(directory);
            missing.Reverse();
            _madeFolders.AddRange(missing);
        }

        private static bool SameBytes(string a, string b)
        {
            if (new FileInfo(a).Length != new FileInfo(b).Length) return false;
            using var first = File.OpenRead(a);
            using var second = File.OpenRead(b);
            return System.Security.Cryptography.SHA256.HashData(first).AsSpan().SequenceEqual(System.Security.Cryptography.SHA256.HashData(second));
        }

        /// <summary>Takes back the copies, so the new folder is as it was. The originals were never touched.</summary>
        public void Undo()
        {
            foreach (var (_, copy, _) in _copied) TryDelete(() => File.Delete(copy));
            foreach (var folder in Enumerable.Reverse(_madeFolders))
                TryDelete(() => { if (!Directory.EnumerateFileSystemEntries(folder).Any()) Directory.Delete(folder); });
            _copied.Clear();
        }

        /// <summary>
        /// Removes the originals once the app uses the new folder, and the folders left with nothing of worth.
        /// An original that cannot be removed stays as a second copy in the old folder, which harms nothing.
        /// </summary>
        public RelocationResult RemoveSources()
        {
            foreach (var (source, _, _) in _copied) TryDelete(() => AtomicFile.WithRetry(() => File.Delete(source), AtomicFile.BriefRetries));
            foreach (var source in _superseded) TryDelete(() => File.Delete(source));
            // Deepest first, so a folder is looked at after the folders inside it
            foreach (var folder in _sourceFolders.OrderByDescending(f => f.Length))
            {
                TryDelete(() =>
                {
                    if (Directory.EnumerateFileSystemEntries(folder).All(e => Clutter.Contains(Path.GetFileName(e))))
                        Directory.Delete(folder, recursive: true);
                });
            }
            return new RelocationResult(_copied.Count(c => c.IsNote), _copied.Count(c => !c.IsNote), _leftBehind);
        }

        private static void TryDelete(Action delete)
        {
            try
            {
                delete();
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                // Left where it is
            }
        }
    }

    private static bool IsInside(string child, string parent)
    {
        var prefix = parent.EndsWith(Path.DirectorySeparatorChar) ? parent : parent + Path.DirectorySeparatorChar;
        return child.StartsWith(prefix, PathComparison);
    }

    private static string UniqueDestination(string fileName, string directory)
    {
        var candidate = Path.Combine(directory, fileName);
        if (!IsTaken(candidate)) return candidate;
        var stem = Path.GetFileNameWithoutExtension(fileName);
        var ext = Path.GetExtension(fileName);
        for (var index = 2; ; index++)
        {
            var next = Path.Combine(directory, $"{stem}_{index}{ext}");
            if (!IsTaken(next)) return next;
        }
    }

    /// <summary>
    /// The name a folder called <paramref name="name"/> already has in <paramref name="parent"/>, whatever its
    /// capital letters, or null when there is none. The exact spelling wins when Linux holds both.
    /// </summary>
    /// <param name="lookFirst">
    /// Look at the names in the folder even when <paramref name="name"/> opens one: on Windows and the Mac
    /// "work" opens "Work", and the caller wants to know it is spelled "Work".
    /// </param>
    internal static string? ExistingSpelling(string parent, string name, bool lookFirst = false)
    {
        var exact = Directory.Exists(Path.Combine(parent, name));
        if (exact && !lookFirst) return name;
        if (!Directory.Exists(parent)) return null;
        string? other = null;
        foreach (var dir in Directory.EnumerateDirectories(parent))
        {
            var found = Path.GetFileName(dir);
            if (string.Equals(found, name, StringComparison.Ordinal)) return found;
            if (other is null && string.Equals(found, name, StringComparison.OrdinalIgnoreCase)) other = found;
        }
        return other ?? (exact ? name : null);
    }

    /// <summary>
    /// Whether a file of this name is there, in any spelling of capital letters, other than
    /// <paramref name="own"/>. Linux lets "Idea.md" and "idea.md" lie side by side; on Windows and the Mac they
    /// are one file, so a sync of such a folder loses one of them or makes a conflict copy.
    /// </summary>
    internal static bool IsTaken(string path, string? own = null)
    {
        if (File.Exists(path) && !SamePath(path, own)) return true;
        // Where the system itself ignores case, the check above has seen every spelling
        if (PathComparison != StringComparison.Ordinal) return false;
        var directory = Path.GetDirectoryName(path);
        if (directory is null || !Directory.Exists(directory)) return false;
        var name = Path.GetFileName(path);
        return Directory.EnumerateFiles(directory)
            .Any(file => string.Equals(Path.GetFileName(file), name, StringComparison.OrdinalIgnoreCase) && !SamePath(file, own));
    }

    // MARK: File watching

    private void StartWatching()
    {
        StopWatching();
        _watchFailed = false;
        try
        {
            var watcher = new FileSystemWatcher(RootPath)
            {
                IncludeSubdirectories = true,
                NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.LastWrite,
                // Room for a sync client writing many files at once; with the default 8 KB such a burst overflows
                InternalBufferSize = 64 * 1024,
            };
            watcher.Error += OnWatcherError;
            watcher.Changed += OnFileEvent;
            watcher.Created += OnFileEvent;
            watcher.Deleted += OnFileEvent;
            watcher.Renamed += OnFileEvent;
            _debounce = new Timer(_ => ReportChanges());
            _watcher = watcher;
            watcher.EnableRaisingEvents = true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException)
        {
            // The folder is not there, or the system has no more watches to give (Linux has a limit per user).
            // The app works without; RetryFolder starts it again
            StopWatching();
        }
    }

    private void StopWatching()
    {
        _watcher?.Dispose();
        _watcher = null;
        _debounce?.Dispose();
        _debounce = null;
        _reportedPaths.Clear();
    }

    /// <summary>
    /// The system dropped events (too many files changed at once) or stopped watching (a network drive went
    /// away). What changed meanwhile is unknown, so the folder is read again, and watching starts afresh once
    /// that read is done (see <see cref="LoadAllAsync"/> and <see cref="RetryFolder"/>).
    /// </summary>
    internal void OnWatcherError(object sender, ErrorEventArgs e)
    {
        _watchFailed = true;
        FilesChangedExternally?.Invoke(this, EventArgs.Empty);
    }

    /// <summary>
    /// Looks whether the folder still is as the app last read it, and reads it again when it is not. For the
    /// moments a change may have gone unnoticed: when the window comes to the front after a while, or on drives
    /// that do not report changes made by other computers (network shares). Nothing happens, and nothing is
    /// redrawn, when nothing changed. The looking is done off the calling thread.
    /// </summary>
    public async Task<bool> ReloadIfFolderChangedAsync()
    {
        var root = RootPath;
        var projects = Projects.Select(p => p.Name).ToHashSet(StringComparer.FromComparison(PathComparison));
        if (!await Task.Run(() => DiffersFromKnown(root, projects))) return false;
        await LoadAllAsync();
        return true;
    }

    private bool DiffersFromKnown(string root, HashSet<string> projects)
    {
        try
        {
            var folders = new List<string> { Path.Combine(root, "Inbox"), root };
            var names = DiscoverFolders(Path.Combine(root, "Projects"), CategoryType.Project).Select(p => p.Name).ToList();
            folders.AddRange(names.Select(n => Path.Combine(root, "Projects", n)));
            var loose = DiscoverLooseFolders(root).Select(p => p.Name).ToList();
            folders.AddRange(loose.Select(n => Path.Combine(root, n)));
            folders.AddRange(DiscoverFolders(Path.Combine(root, "Areas"), CategoryType.Area).Select(a => Path.Combine(root, "Areas", a.Name)));
            // A project made or removed elsewhere
            if (!projects.SetEquals(names.Concat(loose))) return true;

            var seen = 0;
            foreach (var folder in folders.Where(Directory.Exists))
            {
                foreach (var file in Directory.EnumerateFiles(folder))
                {
                    if (!file.EndsWith(".md", StringComparison.OrdinalIgnoreCase) || IsHidden(file)) continue;
                    seen++;
                    if (ChangedSinceKnown(file)) return true;
                }
            }
            // Fewer than were read: one is gone
            return seen != _knownFiles.Count;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // Reading the folder again says what is wrong with it
            return true;
        }
    }

    private void OnFileEvent(object sender, FileSystemEventArgs e)
    {
        var name = Path.GetFileName(e.FullPath);
        // Temporary files from atomic writes are the app's own
        if (name.EndsWith(".tmp", StringComparison.OrdinalIgnoreCase)) return;
        // Hidden folders such as .obsidian and .git change often and hold no notes
        var relative = Path.GetRelativePath(RootPath, e.FullPath);
        if (relative.Split(Path.DirectorySeparatorChar).Any(part => part.StartsWith('.') && part is not "." and not "..")) return;
        _reportedPaths[e.FullPath] = 0;
        // A note renamed or moved elsewhere is gone from its old path
        if (e is RenamedEventArgs renamed) _reportedPaths[renamed.OldFullPath] = 0;
        try
        {
            _debounce?.Change(TimeSpan.FromMilliseconds(400), Timeout.InfiniteTimeSpan);
        }
        catch (ObjectDisposedException)
        {
            // The watcher was stopped while this event was on its way
        }
    }

    /// <summary>
    /// Runs once the events settle. The app's own writes are told apart by what they left on disk, not by when
    /// they happened: a change made elsewhere while the app was saving is still reported.
    /// </summary>
    private void ReportChanges()
    {
        var paths = _reportedPaths.Keys.ToList();
        foreach (var path in paths) _reportedPaths.TryRemove(path, out _);
        if (paths.Any(IsOutsideChange)) FilesChangedExternally?.Invoke(this, EventArgs.Empty);
    }

    /// <summary>Whether a path the watcher reported differs from what the app itself last read or wrote there.</summary>
    internal bool IsOutsideChange(string path)
    {
        if (path.EndsWith(".md", StringComparison.OrdinalIgnoreCase) && !Directory.Exists(path)) return ChangedSinceKnown(path);
        // A folder that was made, renamed or removed changes the projects. Other files (pictures, say) only
        // matter when they go, because what went may have been a folder
        return Directory.Exists(path) || !File.Exists(path);
    }

    // MARK: Helpers

    private static StringComparison PathComparison =>
        OperatingSystem.IsLinux() ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase;

    private static bool SamePath(string? a, string? b) =>
        a is not null && b is not null &&
        string.Equals(Path.GetFullPath(a).TrimEnd(Path.DirectorySeparatorChar), Path.GetFullPath(b).TrimEnd(Path.DirectorySeparatorChar), PathComparison);

    /// <summary>Project and area names become folder names, so they follow the folder name rules.</summary>
    private static string? NormalizedTarget(Note note)
    {
        if (note.CategoryType == CategoryType.Inbox || string.IsNullOrWhiteSpace(note.TargetName)) return note.TargetName;
        var folder = FileNames.SanitizeFolderName(note.TargetName);
        return folder.Length == 0 ? null : folder;
    }

    /// <summary>Whether a note in <paramref name="directory"/> belongs where it is, so saving it keeps the file in place.</summary>
    private bool IsHomeFolder(string? directory, CategoryType category, string? targetName)
    {
        if (SamePath(directory, TargetDirectory(category, targetName))) return true;
        var name = string.IsNullOrWhiteSpace(targetName) ? "General" : targetName.Trim();
        return category switch
        {
            CategoryType.Inbox => SamePath(directory, RootPath),
            CategoryType.Project => _looseFolders.Contains(name) && SamePath(directory, Path.Combine(RootPath, name)),
            _ => false,
        };
    }

    private string TargetDirectory(CategoryType category, string? targetName)
    {
        var name = string.IsNullOrWhiteSpace(targetName) ? "General" : targetName.Trim();
        // A note that names its project "work" belongs in the folder "Work" when that is the one there: a second
        // folder differing only in capital letters is one folder on Windows and the Mac
        return category switch
        {
            // A note moved into a loose folder's project goes into that folder, unless Projects/ has one too
            CategoryType.Project when ExistingSpelling(ProjectsPath, name) is null && _looseFolders.Contains(name) =>
                Path.Combine(RootPath, ExistingSpelling(RootPath, name) ?? name),
            CategoryType.Project => Path.Combine(ProjectsPath, ExistingSpelling(ProjectsPath, name) ?? name),
            CategoryType.Area => Path.Combine(AreasPath, ExistingSpelling(AreasPath, name) ?? name),
            _ => InboxPath,
        };
    }

    /// <summary>
    /// A file name no other note uses. Clashing titles get the first 6 characters of the ID, as on the Mac;
    /// if even that is taken, the whole ID, so a new note can never overwrite another note's file.
    /// </summary>
    private static string UniqueFilePath(Note note, string directory)
    {
        foreach (var suffix in new[] { 0, 6, 36 })
        {
            var candidate = Path.Combine(directory, FileNames.NoteFileName(note, suffix));
            if (!IsTaken(candidate, own: note.FilePath)) return candidate;
        }
        throw new IOException($"A file named after note {note.IdString} already exists in {directory}.");
    }

    private void SortNotes() =>
        _notes = _notes.OrderByDescending(n => n.IsPinned).ThenByDescending(n => n.UpdatedAt).ToList();
}
