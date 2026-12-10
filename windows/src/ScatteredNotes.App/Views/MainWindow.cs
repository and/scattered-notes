using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using FluentIcons.Common;

namespace ScatteredNotes.App.Views;

/// <summary>
/// Sidebar, note list and editor; on the Dashboard the list is hidden. Closing the window hides it, and the
/// app keeps running in the notification area so the global shortcuts still work.
/// </summary>
internal sealed class MainWindow : Window
{
    private readonly AppState _state;
    private readonly Grid _grid;
    private readonly NoteListView _list;
    private readonly SidebarView _sidebar;
    private readonly ContentControl _detail = new();
    private readonly GridSplitter _listSplitter;

    public bool AllowClose { get; set; }

    public MainWindow(AppState state)
    {
        _state = state;
        Title = "Scattered Notes";
        Width = 1200;
        Height = 760;
        MinWidth = 720;
        MinHeight = 420;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Icon = new WindowIcon(Avalonia.Platform.AssetLoader.Open(new Uri("avares://ScatteredNotes/Assets/AppIcon.ico")));
        // Mica on Windows 11, plain background elsewhere
        TransparencyLevelHint = [WindowTransparencyLevel.Mica, WindowTransparencyLevel.None];

        var sidebar = _sidebar = new SidebarView(state);
        _list = new NoteListView(state);
        _grid = new Grid { ColumnDefinitions = new ColumnDefinitions("230,1,300,1,*") };
        Grid.SetColumn(sidebar, 0);
        Grid.SetColumn(_list, 2);
        Grid.SetColumn(_detail, 4);
        var sidebarSplitter = new GridSplitter { ResizeDirection = GridResizeDirection.Columns }.Themed(GridSplitter.BackgroundProperty, "CardBorder");
        Grid.SetColumn(sidebarSplitter, 1);
        _listSplitter = new GridSplitter { ResizeDirection = GridResizeDirection.Columns }.Themed(GridSplitter.BackgroundProperty, "CardBorder");
        Grid.SetColumn(_listSplitter, 3);
        _grid.Children.Add(sidebar);
        _grid.Children.Add(sidebarSplitter);
        _grid.Children.Add(_list);
        _grid.Children.Add(_listSplitter);
        _grid.Children.Add(_detail);
        Content = _grid;
        this.Themed(BackgroundProperty, "CardBackground");

        _state.SelectionChanged += ApplySelectionLayout;
        _state.FocusRequested += OnFocusRequested;
        _state.SelectedNoteChanged += UpdateDetail;
        _state.Store.Changed += (_, _) => UpdateDetail();
        // Most failed saves are a file held for a moment by a sync client or antivirus, and the retry a few
        // seconds later works. The editor says "Not saved yet"; a message comes only when the retry fails too
        _state.Store.SaveFailed += (_, error) => _saveError = error;
        // Coming back to the app is when a change made elsewhere matters, and not every drive reports them
        // (a network share, a watcher that lost track). A look costs little and redraws nothing when all is as it was
        var lastLook = DateTime.MinValue;
        Activated += (_, _) =>
        {
            if (DateTime.UtcNow - lastLook < TimeSpan.FromSeconds(3) || _state.Store.LoadError is not null) return;
            lastLook = DateTime.UtcNow;
            _ = _state.Store.ReloadIfFolderChangedAsync();
        };
        _state.Store.DeleteFailed += (_, error) =>
            _ = Dialogs.ShowMessageAsync(IsVisible ? this : null, "Couldn't delete the note", error.Message);
        _state.Store.ProjectChangeFailed += (_, error) =>
            _ = Dialogs.ShowMessageAsync(IsVisible ? this : null, "Couldn't change the project", error.Message);

        KeyDown += OnKeyDown;

        Closing += (_, e) =>
        {
            if (AllowClose) return;
            // Hide rather than close so the window comes back as it was
            e.Cancel = true;
            FlushEditor();
            Hide();
        };
        ApplySelectionLayout();
    }

    private bool _saveFailureShown;
    private Exception? _saveError;
    private bool _saveFailureTold;

    /// <summary>
    /// Called after the notes whose save failed were tried again. Says once that notes still cannot be saved,
    /// and again only after everything has been saved in between.
    /// </summary>
    public void TellAboutUnsavedNotes()
    {
        if (_state.Store.UnsavedCount == 0)
        {
            _saveFailureTold = false;
            _saveError = null;
            return;
        }
        if (_saveFailureTold || _saveError is null) return;
        _saveFailureTold = true;
        ShowSaveFailure(_saveError);
    }

    /// <summary>
    /// Says a note could not be written. One message at a time, and on its own when this window is hidden in the
    /// notification area: a dialog cannot belong to a window that is not showing.
    /// </summary>
    private async void ShowSaveFailure(Exception error)
    {
        if (_saveFailureShown) return;
        _saveFailureShown = true;
        try
        {
            await Dialogs.ShowMessageAsync(IsVisible ? this : null, "Couldn't save the note",
                $"Your text is kept, and Scattered Notes keeps trying to save it until the notes folder can be written.\n\n{error.Message}");
        }
        finally
        {
            _saveFailureShown = false;
        }
    }

    /// <summary>Writes the open note's unsaved text, e.g. before quitting.</summary>
    public void FlushEditor() => (_detail.Content as EditorView)?.FlushPendingSave();

    public void ShowAndActivate()
    {
        Show();
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
    }

    private void ApplySelectionLayout()
    {
        var onDashboard = _state.Selection.Kind == SidebarKind.Dashboard;
        _list.IsVisible = !onDashboard;
        _listSplitter.IsVisible = !onDashboard;
        _grid.ColumnDefinitions[2].Width = onDashboard ? new GridLength(0) : new GridLength(300);
        _grid.ColumnDefinitions[3].Width = onDashboard ? new GridLength(0) : new GridLength(1);
        Title = WindowTitle();
        UpdateDetail();
    }

    private void UpdateDetail()
    {
        Title = WindowTitle();
        if (_state.Selection.Kind == SidebarKind.Dashboard)
        {
            if (_detail.Content is not DashboardView) _detail.Content = new DashboardView(_state);
            return;
        }
        if (_state.SelectedNote is { } note)
        {
            if (_detail.Content is not EditorView editor || editor.NoteId != note.Id) _detail.Content = new EditorView(_state, note);
            return;
        }
        if (_detail.Content is EditorView or DashboardView or null) _detail.Content = Placeholder();
    }

    private string WindowTitle() =>
        _state.Selection.Kind != SidebarKind.Dashboard && _state.SelectedNote is { } note
            ? $"{note.DisplayTitle} — {_state.Selection.Title}"
            : _state.Selection.Title;

    private Control Placeholder()
    {
        var stack = new StackPanel { Spacing = 12, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        stack.Children.Add(Ui.Icon(Symbol.Compose, 44, "WcagSecondaryText"));
        stack.Children.Add(Ui.Text("Select a note to view or edit", 18, brushKey: "WcagSecondaryText"));
        stack.Children.Add(Ui.Text($"Press {_state.Settings.QuickCaptureShortcut.DisplayString} anywhere to capture a quick note", 13, brushKey: "WcagSecondaryText"));
        foreach (var child in stack.Children) child.HorizontalAlignment = HorizontalAlignment.Center;
        return stack;
    }

    private int _focusRequest;

    /// <summary>
    /// Moves the keyboard to a pane. A window that has just been activated, such as this one when a palette closes,
    /// puts the keyboard back where it was a moment later, which would undo the move. So the pane is asked again
    /// for a short while, until it has the keyboard. A newer request cancels the older one.
    /// </summary>
    private void OnFocusRequested(FocusTarget target)
    {
        var request = ++_focusRequest;
        foreach (var delay in new[] { 0, 60, 150, 300, 600 })
        {
            Avalonia.Threading.DispatcherTimer.RunOnce(() =>
            {
                if (request == _focusRequest && !HasFocus(target)) ApplyFocus(target);
            }, TimeSpan.FromMilliseconds(delay), Avalonia.Threading.DispatcherPriority.Background);
        }
    }

    private bool HasFocus(FocusTarget target) =>
        target == FocusTarget.Sidebar ? _sidebar.IsKeyboardFocusWithin
        : _state.Selection.Kind == SidebarKind.Dashboard ? _detail.Content is DashboardView { IsKeyboardFocusWithin: true }
        : _list.ListHasFocus; // not the search box, which is in the same pane

    private void ApplyFocus(FocusTarget target)
    {
        if (target == FocusTarget.Sidebar) _sidebar.FocusSelection();
        else if (_state.Selection.Kind == SidebarKind.Dashboard) (_detail.Content as DashboardView)?.FocusFirstItem();
        else _list.FocusList();
    }

    private void OnKeyDown(object? sender, KeyEventArgs e)
    {
        var ctrl = e.KeyModifiers.HasFlag(OperatingSystem.IsMacOS() ? KeyModifiers.Meta : KeyModifiers.Control);
        switch (e.Key)
        {
            case Key.Escape:
                // Esc goes back to the dashboard; on the dashboard it hides the window
                if (_state.Selection.Kind != SidebarKind.Dashboard)
                {
                    FlushEditor();
                    _state.Selection = SidebarSelection.Dashboard;
                }
                else
                {
                    Hide();
                }
                e.Handled = true;
                break;
            case Key.N when ctrl:
                _state.CreateNoteInCurrentSelection();
                e.Handled = true;
                break;
            case Key.K when ctrl:
                SearchPalette.Show(_state, this);
                e.Handled = true;
                break;
            case Key.F when ctrl && _state.Selection.Kind != SidebarKind.Dashboard:
                _list.FocusSearch();
                e.Handled = true;
                break;
            case Key.O when ctrl:
                FlushEditor();
                GoToPalette.Show(_state, this);
                e.Handled = true;
                break;
            case Key.Q when ctrl:
                _state.Quit?.Invoke();
                e.Handled = true;
                break;
            case Key.OemComma when ctrl:
                SettingsWindow.Show(_state, this);
                e.Handled = true;
                break;
        }
    }
}
