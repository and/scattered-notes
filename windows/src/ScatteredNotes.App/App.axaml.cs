using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Markup.Xaml;
using Avalonia.Threading;
using ScatteredNotes.App.Platform;
using ScatteredNotes.App.Views;
using ScatteredNotes.Core.Storage;

namespace ScatteredNotes.App;

public partial class App : Application
{
    private AppState? _state;
    private MainWindow? _main;
    private QuickCaptureWindow? _capture;
    private GlobalHotKeys? _hotKeys;
    private NativeMenuItem? _captureItem;
    private NativeMenuItem? _searchItem;
    private Updater? _updater;
    private DispatcherTimer? _updateTimer;
    private DispatcherTimer? _unsavedTimer;
    /// <summary>Where notes that could not be written by the time the app quits are kept until the next start; beside the settings.</summary>
    private string _unsavedDirectory = "";

    public override void Initialize() => AvaloniaXamlLoader.Load(this);

    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            // --settings and --notes-folder point a development build at test data instead of the real notes
            var args = desktop.Args ?? [];
            string? Arg(string name) => Array.IndexOf(args, name) is var i and >= 0 && i + 1 < args.Length ? args[i + 1] : null;
            var settingsPath = Arg("--settings") ?? AppSettings.DefaultSettingsPath;
            var settings = new AppSettings(settingsPath, Arg("--notes-folder"));
            // The window shows first and the notes are read after, off the UI thread (see LoadNotesAsync)
            var store = new NoteStore(settings, loadNow: false) { MoveToTrash = Trash.ForThisSystem };
            _unsavedDirectory = Path.Combine(Path.GetDirectoryName(Path.GetFullPath(settingsPath))!, "Unsaved");
            _state = new AppState(settings, store) { ShowMainWindow = ShowMain, Quit = Quit };
            _main = new MainWindow(_state);
            _state.FlushEditor = _main.FlushEditor;
            _ = LoadNotesAsync(store, Arg("--open-note"));

            // A note that could not be written is tried again until it is on disk
            _unsavedTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
            _unsavedTimer.Tick += (_, _) =>
            {
                // A notes folder that could not be read (a drive not connected yet, say) is read again first
                if ((store.LoadError is not null || !store.IsWatching) && !store.RetryFolder()) return;
                if (_unsavedCopiesWaiting) RecoverUnsavedCopies(store);
                if (store.UnsavedCount > 0) store.RetryUnsaved();
                _main.TellAboutUnsavedNotes();
            };
            _unsavedTimer.Start();

            store.Changed += (_, _) => ShowFolderError();

            // A file or folder error nothing else caught is shown, not left to end the app with unsaved text.
            // Other errors still end it, after the notes not yet on disk are kept for the next start
            Dispatcher.UIThread.UnhandledException += (_, e) =>
            {
                if (e.Exception is IOException or UnauthorizedAccessException)
                {
                    e.Handled = true;
                    _ = Dialogs.ShowMessageAsync(_main is { IsVisible: true } ? _main : null, "Something went wrong with a file", e.Exception.Message);
                    return;
                }
                KeepUnsavedBeforeCrash();
            };

            SetUpTrayIcon();
            _hotKeys = new GlobalHotKeys();
            _hotKeys.Pressed += action => Dispatcher.UIThread.Post(() => OnHotKey(action));
            SettingsWindow.ReapplyHotKeys = RegisterHotKeysAsync;
            _ = RegisterHotKeysAsync();
            SingleInstance.CommandReceived += command => Dispatcher.UIThread.Post(() => OnCommand(command));

            _updater = new Updater(settings);
            SettingsWindow.CheckForUpdates = () => CheckForUpdatesAsync(userInitiated: true);
            // A few seconds after launch, then hourly; each check only runs when a day has passed
            _updateTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
            _updateTimer.Tick += (_, _) =>
            {
                _updateTimer.Interval = TimeSpan.FromHours(1);
                if (_updater.IsCheckDue) _ = CheckForUpdatesAsync(userInitiated: false);
            };
            _updateTimer.Start();

            // Keep the Run entry pointing at this copy of the app, which may have moved
            if (settings.StartAtLogin) StartAtLogin.Apply(true);

            desktop.ShutdownRequested += (_, _) => SaveEverything();
            desktop.Exit += (_, _) =>
            {
                _hotKeys.Dispose();
                store.Dispose();
            };

            // A GNOME shortcut that started the app opens Quick Capture or search straight away
            var command = SingleInstance.CommandFor(args);
            if (command != InstanceCommand.Show) OnCommand(command);
            else if (!args.Contains(StartAtLogin.BackgroundArgument)) ShowMain();
        }
        base.OnFrameworkInitializationCompleted();
    }

    private void ShowMain() => _main?.ShowAndActivate();

    private void ShowCapture()
    {
        if (_state is null) return;
        _capture ??= new QuickCaptureWindow(_state);
        _capture.ShowAndFocus();
    }

    private void ShowSearch()
    {
        if (_state is null) return;
        SearchPalette.Show(_state, _main);
    }

    private void OnCommand(InstanceCommand command)
    {
        if (command == InstanceCommand.QuickCapture) ShowCapture();
        else if (command == InstanceCommand.Search) ShowSearch();
        else ShowMain();
    }

    private void OnHotKey(HotKeyAction action)
    {
        if (action == HotKeyAction.QuickCapture) ShowCapture();
        else ShowSearch();
    }

    private async Task RegisterHotKeysAsync()
    {
        if (_hotKeys is null || _state is null) return;
        var settings = _state.Settings;
        SettingsWindow.RegistrationResults[HotKeyAction.QuickCapture] = await _hotKeys.RegisterAsync(HotKeyAction.QuickCapture, settings.QuickCaptureShortcut);
        SettingsWindow.RegistrationResults[HotKeyAction.Search] = await _hotKeys.RegisterAsync(HotKeyAction.Search, settings.SearchShortcut);
        if (_captureItem is not null) _captureItem.Header = $"Quick Capture\t{settings.QuickCaptureShortcut.DisplayString}";
        if (_searchItem is not null) _searchItem.Header = $"Search All Notes\t{settings.SearchShortcut.DisplayString}";
    }

    /// <summary>Automatic checks stay quiet unless there is something new; a check the user asked for always answers.</summary>
    private async Task CheckForUpdatesAsync(bool userInitiated)
    {
        if (_updater is null || _state is null) return;
        try
        {
            var release = await _updater.CheckAsync(userInitiated);
            if (release is not null || userInitiated) UpdateWindow.Show(_state, _updater, release, null, Quit, asked: userInitiated);
        }
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException)
        {
            if (userInitiated)
                UpdateWindow.Show(_state, _updater, null, "GitHub couldn't be reached. Check your internet connection and try again.", Quit, asked: true);
        }
    }

    private void SetUpTrayIcon()
    {
        _captureItem = new NativeMenuItem("Quick Capture");
        _captureItem.Click += (_, _) => ShowCapture();
        _searchItem = new NativeMenuItem("Search All Notes");
        _searchItem.Click += (_, _) => ShowSearch();
        var open = new NativeMenuItem("Open Scattered Notes");
        open.Click += (_, _) => ShowMain();
        var settings = new NativeMenuItem("Settings…");
        settings.Click += (_, _) =>
        {
            if (_state is not null) SettingsWindow.Show(_state, _main);
        };
        var updates = new NativeMenuItem("Check for Updates…");
        updates.Click += (_, _) => _ = CheckForUpdatesAsync(userInitiated: true);
        var quit = new NativeMenuItem("Quit Scattered Notes");
        quit.Click += (_, _) => Quit();

        var menu = new NativeMenu();
        menu.Items.Add(open);
        menu.Items.Add(_captureItem);
        menu.Items.Add(_searchItem);
        menu.Items.Add(new NativeMenuItemSeparator());
        menu.Items.Add(settings);
        menu.Items.Add(updates);
        menu.Items.Add(new NativeMenuItemSeparator());
        menu.Items.Add(quit);

        var tray = new TrayIcon
        {
            Icon = new WindowIcon(Avalonia.Platform.AssetLoader.Open(new Uri("avares://ScatteredNotes/Assets/AppIcon.ico"))),
            ToolTipText = "Scattered Notes",
            Menu = menu,
        };
        tray.Clicked += (_, _) => ShowMain();
        TrayIcon.SetIcons(this, [tray]);
    }

    /// <summary>
    /// Writes the open note and any note still waiting to be written. What the notes folder will not take is
    /// copied beside the settings and put back at the next start. False when even that could not be written.
    /// </summary>
    private bool SaveEverything()
    {
        _main?.FlushEditor();
        if (_state is null || _state.Store.RetryUnsaved() == 0) return true;
        return _state.Store.WriteUnsavedCopies(_unsavedDirectory);
    }

    /// <summary>Reads the notes folder for the first time, then puts back notes that could not be saved before the last quit.</summary>
    /// <param name="openTitle">Development aid for screenshots: open a note whose title contains the text.</param>
    private async Task LoadNotesAsync(NoteStore store, string? openTitle)
    {
        await store.LoadAllAsync();
        RecoverUnsavedCopies(store);
        if (openTitle is not null && store.Notes.FirstOrDefault(n => n.DisplayTitle.Contains(openTitle, StringComparison.OrdinalIgnoreCase)) is { } note)
            _state?.OpenNote(note);
    }

    /// <summary>Notes that could not be saved before the last quit still wait beside the settings.</summary>
    private bool _unsavedCopiesWaiting = true;

    /// <summary>Puts those notes back. Only once the folder has been read: a copy is compared with the note it belongs to.</summary>
    private void RecoverUnsavedCopies(NoteStore store)
    {
        if (store.LoadError is not null) return;
        _unsavedCopiesWaiting = false;
        var recovered = store.RecoverUnsavedCopies(_unsavedDirectory);
        if (recovered > 0)
        {
            _ = Dialogs.ShowMessageAsync(_main is { IsVisible: true } ? _main : null, "Unsaved notes are back",
                $"{recovered} note{(recovered == 1 ? "" : "s")} could not be saved when Scattered Notes last quit. {(recovered == 1 ? "It is" : "They are")} in your notes now.");
        }
    }

    private bool _folderErrorShown;

    /// <summary>Says once that the notes folder cannot be read, and again only after it has been readable in between.</summary>
    private void ShowFolderError()
    {
        if (_state is null) return;
        if (_state.Store.LoadError is not { } error)
        {
            _folderErrorShown = false;
            return;
        }
        if (_folderErrorShown) return;
        _folderErrorShown = true;
        _ = Dialogs.ShowMessageAsync(_main is { IsVisible: true } ? _main : null, "Couldn't open your notes folder",
            $"{_state.Settings.NotesDirectory}\n\n{error.Message}\n\nScattered Notes keeps trying, and shows your notes when the folder is back. If it is on a drive or network share, connect it. You can also choose another folder in Settings.");
    }

    /// <summary>Last chance before an error ends the app: the open note and anything not yet on disk are written, or kept beside the settings.</summary>
    internal void KeepUnsavedBeforeCrash()
    {
        try
        {
            SaveEverything();
        }
        catch (Exception)
        {
            // Nothing more can be done here
        }
    }

    private void Quit()
    {
        if (!SaveEverything() && _state is not null)
        {
            // Quitting now would lose the text, so the app stays open
            var count = _state.Store.UnsavedCount;
            _ = Dialogs.ShowMessageAsync(_main, "Couldn't save your notes",
                $"{count} note{(count == 1 ? "" : "s")} could not be written to the notes folder or kept beside the settings, so Scattered Notes stays open. Check that the notes folder can be reached, or copy the text somewhere else, then quit again.");
            return;
        }
        if (_main is not null) _main.AllowClose = true;
        (ApplicationLifetime as IClassicDesktopStyleApplicationLifetime)?.Shutdown();
    }
}
