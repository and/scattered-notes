using Avalonia;

namespace ScatteredNotes.App;

internal static class Program
{
    // Don't use Avalonia or anything that needs a SynchronizationContext before AppMain is called
    [STAThread]
    public static int Main(string[] args)
    {
        // An update asks the downloaded exe to prove it starts on this PC before it replaces the working one.
        // Nothing else runs: no window, no notes, no settings
        if (Array.IndexOf(args, Platform.Updater.SelfCheckArgument) >= 0) return Platform.Updater.SelfCheckExitCode;

        // After an update the new exe waits for the old one to quit, which also releases the single-instance lock
        if (Array.IndexOf(args, Platform.Updater.WaitForArgument) is var i and >= 0 && i + 1 < args.Length &&
            int.TryParse(args[i + 1], out var pid))
        {
            try
            {
                System.Diagnostics.Process.GetProcessById(pid).WaitForExit(15000);
            }
            catch (ArgumentException)
            {
                // Already gone
            }
        }
        Platform.Updater.CleanUpAfterUpdate();

        using var instance = SingleInstance.TryStart(args);
        if (instance is null) return 0;
        try
        {
            BuildAvaloniaApp().StartWithClassicDesktopLifetime(args, Avalonia.Controls.ShutdownMode.OnExplicitShutdown);
        }
        catch (Exception e)
        {
            // The error still ends the app, but leaves a record of what it was for a bug report
            WriteCrashLog(e);
            throw;
        }
        return 0;
    }

    private static void WriteCrashLog(Exception error)
    {
        try
        {
            var path = Path.Combine(Path.GetDirectoryName(ScatteredNotes.Core.Storage.AppSettings.DefaultSettingsPath)!, "crash.log");
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, $"{DateTimeOffset.Now:u}\n{error}\n");
        }
        catch (Exception)
        {
            // No log is better than a second error on the way out
        }
    }

    // Also used by the visual designer
    public static AppBuilder BuildAvaloniaApp() =>
        AppBuilder.Configure<App>()
            .UsePlatformDetect()
            .WithInterFont()
            .LogToTrace();
}
