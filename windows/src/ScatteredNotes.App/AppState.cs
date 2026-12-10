using Avalonia.Threading;
using ScatteredNotes.Core.Models;
using ScatteredNotes.Core.Storage;

namespace ScatteredNotes.App;

public enum SidebarKind
{
    Dashboard,
    All,
    Inbox,
    Project,
    Person,
    Tag,
}

/// <summary>What the sidebar has selected.</summary>
public sealed record SidebarSelection(SidebarKind Kind, string? Name = null)
{
    public static readonly SidebarSelection Dashboard = new(SidebarKind.Dashboard);
    public static readonly SidebarSelection All = new(SidebarKind.All);
    public static readonly SidebarSelection Inbox = new(SidebarKind.Inbox);

    public string Title => Kind switch
    {
        SidebarKind.Dashboard => "Dashboard",
        SidebarKind.All => "All Notes",
        SidebarKind.Inbox => "Inbox",
        SidebarKind.Person => "@" + Name,
        SidebarKind.Tag => "#" + Name,
        _ => Name ?? "",
    };

    public bool Includes(Note note) => Kind switch
    {
        SidebarKind.Inbox => note.CategoryType == CategoryType.Inbox,
        SidebarKind.Project => note.CategoryType == CategoryType.Project && note.TargetName == Name,
        SidebarKind.Person => note.People.Contains(Name ?? "", StringComparer.OrdinalIgnoreCase),
        SidebarKind.Tag => note.Tags.Contains(Name ?? "", StringComparer.OrdinalIgnoreCase),
        _ => true,
    };
}

/// <summary>
/// Where the keyboard goes when moving between panes: the sidebar, or the pane right of it, which is the notes
/// list, or the Dashboard's items when the Dashboard is open.
/// </summary>
public enum FocusTarget
{
    Sidebar,
    Content,
}

/// <summary>A request to put the cursor in a note's text: after the searched word, or at the end.</summary>
public sealed record EditorFocusRequest(Guid NoteId, IReadOnlyList<string> Terms);

/// <summary>State shared by every window: the store, settings, and what is selected.</summary>
public sealed class AppState
{
    public AppSettings Settings { get; }
    public NoteStore Store { get; }

    private SidebarSelection _selection = SidebarSelection.Dashboard;
    private Guid? _selectedNoteId;

    /// <summary>Brings the main window forward; set by the app.</summary>
    public Action? ShowMainWindow { get; set; }

    /// <summary>Writes the open note's unsaved text now; set by the app.</summary>
    public Action? FlushEditor { get; set; }

    /// <summary>Saves and quits the app (Ctrl+Q); set by the app.</summary>
    public Action? Quit { get; set; }

    public event Action? SelectionChanged;
    public event Action? SelectedNoteChanged;
    public event Action<EditorFocusRequest>? FocusEditorRequested;
    public event Action<FocusTarget>? FocusRequested;

    /// <summary>Moves the keyboard to a pane of the main window.</summary>
    public void RequestFocus(FocusTarget target) => FocusRequested?.Invoke(target);

    public AppState(AppSettings settings, NoteStore store)
    {
        Settings = settings;
        Store = store;
        // Changes made by other apps (or the Mac app over sync) arrive on a watcher thread
        // and the folder is read off the UI thread, so a large folder or a slow drive never freezes the window
        Store.FilesChangedExternally += (_, _) => Dispatcher.UIThread.Post(() => _ = Store.LoadAllAsync());
        Store.Changed += (_, _) => _notesVersion++;
    }

    /// <summary>The notes as they were at one moment, with what links them. Not changed once made.</summary>
    public sealed record NoteIndexes(IReadOnlyList<Note> Notes, NoteLinkIndex Links, RelatedIndex Related);

    private int _notesVersion;
    private (int Version, Task<NoteIndexes> Indexes)? _indexes;

    /// <summary>
    /// The links between all notes and what relates them. Working these out reads every note's text, so it is
    /// done off the UI thread, once for each state of the notes, and shared by whoever asks.
    /// </summary>
    public Task<NoteIndexes> IndexesAsync()
    {
        if (_indexes is { } made && made.Version == _notesVersion) return made.Indexes;
        // Notes are never changed in place, so a copy of the list is a safe picture of this moment
        var notes = Store.Notes.ToList();
        var indexes = Task.Run(() => new NoteIndexes(notes, new NoteLinkIndex(notes), new RelatedIndex(notes)));
        _indexes = (_notesVersion, indexes);
        return indexes;
    }

    public SidebarSelection Selection
    {
        get => _selection;
        set
        {
            if (_selection == value) return;
            _selection = value;
            // An open note that isn't in the new place is closed, so the editor doesn't keep showing a note the list doesn't
            if (SelectedNote is { } open && !value.Includes(open)) _selectedNoteId = null;
            SelectionChanged?.Invoke();
            if (_selectedNoteId is null) SelectedNoteChanged?.Invoke();
        }
    }

    public Note? SelectedNote => _selectedNoteId is { } id ? Store.Notes.FirstOrDefault(n => n.Id == id) : null;

    public void SelectNote(Note? note)
    {
        if (_selectedNoteId == note?.Id) return;
        _selectedNoteId = note?.Id;
        // The dashboard has no editor, so opening a note leaves it
        if (note is not null && Selection.Kind == SidebarKind.Dashboard) Selection = SidebarSelection.All;
        SelectedNoteChanged?.Invoke();
    }

    /// <summary>Shows the note in the editor and puts the cursor in it.</summary>
    public void OpenNote(Note note, IReadOnlyList<string>? terms = null)
    {
        if (Selection.Kind == SidebarKind.Dashboard || !Selection.Includes(note)) Selection = SidebarSelection.All;
        SelectNote(note);
        FocusEditorRequested?.Invoke(new EditorFocusRequest(note.Id, terms ?? []));
    }

    public Note CreateNoteInCurrentSelection()
    {
        var (category, target) = Selection.Kind == SidebarKind.Project
            ? (CategoryType.Project, Selection.Name)
            : (CategoryType.Inbox, (string?)null);
        // A note made while a person or tag is open starts with its mark, so it is listed there
        var content = Selection.Kind switch
        {
            SidebarKind.Person => $"@{Selection.Name} ",
            SidebarKind.Tag => $"#{Selection.Name} ",
            _ => "",
        };
        var note = Store.CreateNote("Untitled Note", content, category, target, Mentions.Names(Mentions.Kind.Tag, content));
        OpenNote(note);
        return note;
    }
}
