using System.Diagnostics;
using System.Net.Http.Headers;
using System.Runtime.InteropServices;
using ScatteredNotes.Core.Storage;
using ScatteredNotes.Core.Updates;

namespace ScatteredNotes.App.Platform;

/// <summary>
/// Looks for a newer release on GitHub and, when the user agrees, replaces this exe with the new one and
/// restarts. Windows lets a running exe be renamed, so the old file is moved aside to <c>.old</c>, the
/// download takes its place, and the old file is deleted at the next start.
/// </summary>
internal sealed class Updater
{
    public const string ReleasesApi = "https://api.github.com/repos/and/scattered-notes/releases/latest";
    public const string ReleasesPage = "https://github.com/and/scattered-notes/releases/latest";

    /// <summary>Passed to the new exe so it waits for this copy to quit before taking over.</summary>
    public const string WaitForArgument = "--wait-for";

    /// <summary>
    /// Passed to a downloaded exe before it replaces this one: it starts, answers with
    /// <see cref="SelfCheckExitCode"/> and quits, without opening a window or touching notes or settings.
    /// </summary>
    public const string SelfCheckArgument = "--self-check";
    public const int SelfCheckExitCode = 17;

    private static readonly HttpClient Http = CreateClient();
    private readonly AppSettings _settings;

    public Updater(AppSettings settings) => _settings = settings;

    public static AppVersion CurrentVersion =>
        AppVersion.Parse(typeof(Updater).Assembly.GetName().Version?.ToString(3)) ?? AppVersion.Parse("0")!;

    /// <summary>Whether this copy can replace itself; otherwise the download page is opened.</summary>
    public static bool CanInstallInPlace =>
        OperatingSystem.IsWindows() && Environment.ProcessPath is { } exe &&
        exe.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) && IsWritable(Path.GetDirectoryName(exe)!);

    /// <summary>
    /// Which download is for this copy, or null on a system no release has one for (Linux on another processor).
    /// A development build on a Mac counts as Windows, as before.
    /// </summary>
    public static UpdateTarget? Target =>
        !OperatingSystem.IsLinux() ? UpdateTarget.Windows :
        RuntimeInformation.ProcessArchitecture switch
        {
            Architecture.X64 => UpdateTarget.LinuxX64,
            Architecture.Arm64 => UpdateTarget.LinuxArm64,
            _ => null,
        };

    /// <summary>Whether this copy came from the .deb package, which installs to /opt; otherwise from the tar.gz.</summary>
    public static bool InstalledFromPackage =>
        OperatingSystem.IsLinux() && (Environment.ProcessPath ?? "").StartsWith("/opt/", StringComparison.Ordinal);

    /// <summary>The file of <paramref name="release"/> for this copy.</summary>
    public static Release.Asset? AssetFor(Release release) =>
        Target is { } target ? release.AssetFor(target, InstalledFromPackage) : null;

    private static HttpClient CreateClient()
    {
        var client = new HttpClient { Timeout = TimeSpan.FromMinutes(5) };
        // GitHub rejects API requests without a User-Agent
        client.DefaultRequestHeaders.UserAgent.Add(new ProductInfoHeaderValue("ScatteredNotes", CurrentVersion.ToString()));
        client.DefaultRequestHeaders.Accept.Add(new MediaTypeWithQualityHeaderValue("application/vnd.github+json"));
        return client;
    }

    /// <summary>Whether an automatic check is due: the setting is on and a day has passed.</summary>
    public bool IsCheckDue =>
        _settings.CheckForUpdates &&
        (_settings.LastUpdateCheck is not { } last || DateTimeOffset.UtcNow - last > TimeSpan.FromHours(20));

    /// <summary>The newer release to offer, or null. A user-initiated check ignores a skipped version. Throws when GitHub can't be reached.</summary>
    public async Task<Release?> CheckAsync(bool userInitiated)
    {
        var json = await Http.GetStringAsync(ReleasesApi);
        _settings.LastUpdateCheck = DateTimeOffset.UtcNow;
        var release = Release.FromJson(json);
        var skipped = userInitiated ? null : _settings.SkippedVersion;
        return release is not null && Target is { } target && release.IsUpdate(CurrentVersion, skipped, target) ? release : null;
    }

    public void Skip(Release release) => _settings.SkippedVersion = release.TagName;

    /// <summary>
    /// Downloads the new exe next to this one, swaps them, and starts the new one. The caller then quits.
    /// Returns false when this copy can't replace itself and the download page was opened instead.
    /// </summary>
    public static async Task<bool> InstallAsync(Release release, IProgress<double>? progress = null)
    {
        if (!CanInstallInPlace || release.WindowsAsset is not { } asset)
        {
            // On Linux the browser downloads the file for this computer; the person installs it
            // (see UpdateWindow for the words). Elsewhere the release's page is all there is to show
            var file = OperatingSystem.IsLinux() ? AssetFor(release)?.DownloadUrl : null;
            OpenInBrowser(file is { Length: > 0 } ? file : release.HtmlUrl.Length > 0 ? release.HtmlUrl : ReleasesPage);
            return false;
        }
        var exe = Environment.ProcessPath!;
        // Kept as an .exe so it can be started for the check below
        var download = DownloadPath(exe);
        var old = exe + ".old";

        using (var response = await Http.GetAsync(asset.DownloadUrl, HttpCompletionOption.ResponseHeadersRead))
        {
            response.EnsureSuccessStatusCode();
            await using var source = await response.Content.ReadAsStreamAsync();
            await using var target = new FileStream(download, FileMode.Create, FileAccess.Write, FileShare.None, 1 << 16, FileOptions.WriteThrough);
            var buffer = new byte[1 << 16];
            long written = 0;
            int read;
            while ((read = await source.ReadAsync(buffer)) > 0)
            {
                await target.WriteAsync(buffer.AsMemory(0, read));
                written += read;
                progress?.Report(asset.Size > 0 ? (double)written / asset.Size : 0);
            }
            await target.FlushAsync();
        }
        if (!asset.IsIntact(download))
        {
            File.Delete(download);
            throw new IOException("The download was incomplete or damaged. Try again.");
        }
        // The working app is replaced only by a file that is known to start on this PC
        if (!await StartsAsync(download))
        {
            File.Delete(download);
            throw new IOException("The new version did not start on this PC, so the version you have was kept. You can download it from the releases page instead.");
        }

        if (File.Exists(old)) File.Delete(old);
        File.Move(exe, old);
        try
        {
            File.Move(download, exe);
            Process.Start(new ProcessStartInfo(exe, $"{WaitForArgument} {Environment.ProcessId}") { UseShellExecute = false })?.Dispose();
        }
        catch (Exception e)
        {
            // Put the working copy back rather than leave no app, or one that will not start
            if (File.Exists(exe)) File.Delete(exe);
            File.Move(old, exe);
            if (e is not (IOException or UnauthorizedAccessException or System.ComponentModel.Win32Exception)) throw;
            throw new IOException($"The new version could not be started, so the version you have was kept. {e.Message}", e);
        }
        return true;
    }

    private static string DownloadPath(string exe) => Path.ChangeExtension(exe, ".new.exe");

    /// <summary>Whether the downloaded exe starts and answers the self-check within a minute.</summary>
    private static async Task<bool> StartsAsync(string path)
    {
        try
        {
            using var process = Process.Start(new ProcessStartInfo(path, SelfCheckArgument) { UseShellExecute = false, CreateNoWindow = true });
            if (process is null) return false;
            using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(1));
            try
            {
                await process.WaitForExitAsync(timeout.Token);
            }
            catch (OperationCanceledException)
            {
                process.Kill(entireProcessTree: true);
                return false;
            }
            return process.ExitCode == SelfCheckExitCode;
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException or IOException or UnauthorizedAccessException)
        {
            // Not a program Windows will run, or blocked from running
            return false;
        }
    }

    /// <summary>Removes the previous exe left by an update. Called at startup.</summary>
    public static void CleanUpAfterUpdate()
    {
        if (Environment.ProcessPath is not { } exe) return;
        try
        {
            if (File.Exists(exe + ".old")) File.Delete(exe + ".old");
            if (File.Exists(exe + ".download")) File.Delete(exe + ".download");
            if (File.Exists(DownloadPath(exe))) File.Delete(DownloadPath(exe));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // Still in use; tried again next start
        }
    }

    /// <summary>Opens a web page in the default browser. False when the system has nothing to open it with.</summary>
    public static bool OpenInBrowser(string url)
    {
        try
        {
            Process.Start(new ProcessStartInfo(url) { UseShellExecute = true })?.Dispose();
            return true;
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException or IOException)
        {
            return false;
        }
    }

    private static bool IsWritable(string directory)
    {
        try
        {
            var probe = Path.Combine(directory, $".write-test-{Guid.NewGuid():N}");
            File.WriteAllBytes(probe, []);
            File.Delete(probe);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }
}
