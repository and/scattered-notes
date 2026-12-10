using System.Globalization;
using System.Runtime.InteropServices;
using System.Text;

namespace ScatteredNotes.Core.Storage;

/// <summary>
/// Moves a file or folder to where the system keeps deleted things, so a delete can be undone there: the
/// Recycle Bin on Windows, the Trash on Linux desktops.
/// </summary>
public static class Trash
{
    /// <summary>The system's way to move something to its trash, or null where the app has none (a Mac development build).</summary>
    public static Func<string, bool>? ForThisSystem =>
        OperatingSystem.IsWindows() ? MoveToRecycleBin :
        OperatingSystem.IsLinux() ? path => MoveToFreedesktopTrash(path, HomeTrash) :
        null;

    /// <summary>What the place is called, for messages: "Recycle Bin" or "Trash".</summary>
    public static string Name => OperatingSystem.IsWindows() ? "Recycle Bin" : "Trash";

    // MARK: Windows

    private const uint FoDelete = 3;
    private const ushort FofSilent = 0x0004;
    private const ushort FofNoConfirmation = 0x0010;
    private const ushort FofAllowUndo = 0x0040;
    private const ushort FofNoErrorUi = 0x0400;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct ShFileOpStruct
    {
        public IntPtr Hwnd;
        public uint Func;
        public string From;
        public string? To;
        public ushort Flags;
        [MarshalAs(UnmanagedType.Bool)] public bool AnyOperationsAborted;
        public IntPtr NameMappings;
        public string? ProgressTitle;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, EntryPoint = "SHFileOperationW")]
    private static extern int SHFileOperation(ref ShFileOpStruct operation);

    /// <summary>
    /// False when Windows did not take it, with the file still in place. A drive without a Recycle Bin (a network
    /// share, some USB sticks) is such a case: Windows would delete for good there, so it is not asked to.
    /// </summary>
    private static bool MoveToRecycleBin(string path)
    {
        if (!OperatingSystem.IsWindows()) return false;
        var full = Path.GetFullPath(path);
        if (!HasRecycleBin(full)) return false;
        try
        {
            // The list of paths ends with two null characters; the marshaller adds the second
            var operation = new ShFileOpStruct
            {
                Func = FoDelete,
                From = full + "\0",
                Flags = FofAllowUndo | FofNoConfirmation | FofSilent | FofNoErrorUi,
            };
            return SHFileOperation(ref operation) == 0 && !operation.AnyOperationsAborted && !File.Exists(full) && !Directory.Exists(full);
        }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException)
        {
            return false;
        }
    }

    /// <summary>Only fixed drives are trusted to have a Recycle Bin. Elsewhere Windows may delete at once.</summary>
    private static bool HasRecycleBin(string fullPath)
    {
        try
        {
            return Path.GetPathRoot(fullPath) is { Length: > 0 } root && new DriveInfo(root).DriveType == DriveType.Fixed;
        }
        catch (Exception e) when (e is ArgumentException or IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    // MARK: Linux

    /// <summary>The user's trash folder as the freedesktop.org Trash specification places it.</summary>
    private static string HomeTrash
    {
        get
        {
            var data = Environment.GetEnvironmentVariable("XDG_DATA_HOME");
            if (string.IsNullOrEmpty(data))
                data = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "share");
            return Path.Combine(data, "Trash");
        }
    }

    /// <summary>
    /// Moves <paramref name="path"/> into a trash folder laid out as the freedesktop.org Trash specification
    /// says, which GNOME Files, Dolphin and the others read: the thing itself under <c>files/</c> and a
    /// <c>.trashinfo</c> file under <c>info/</c> saying where it was and when it went. False when it could not
    /// be moved there, with the original still in place.
    /// </summary>
    internal static bool MoveToFreedesktopTrash(string path, string trashFolder)
    {
        var full = Path.GetFullPath(path);
        var isFolder = Directory.Exists(full);
        if (!isFolder && !File.Exists(full)) return false;
        string? info = null;
        try
        {
            var files = Path.Combine(trashFolder, "files");
            var infos = Path.Combine(trashFolder, "info");
            Directory.CreateDirectory(files);
            Directory.CreateDirectory(infos);

            // The info file is made first and must be new: it reserves the name
            var name = Path.GetFileName(full.TrimEnd(Path.DirectorySeparatorChar));
            var stem = Path.GetFileNameWithoutExtension(name);
            var extension = Path.GetExtension(name);
            var text = "[Trash Info]\n"
                + $"Path={EscapedPath(full)}\n"
                + $"DeletionDate={DateTime.Now.ToString("yyyy-MM-ddTHH:mm:ss", CultureInfo.InvariantCulture)}\n";
            string target;
            for (var number = 1; ; number++)
            {
                var candidate = number == 1 ? name : $"{stem}.{number}{extension}";
                target = Path.Combine(files, candidate);
                info = Path.Combine(infos, candidate + ".trashinfo");
                if (File.Exists(target) || Directory.Exists(target)) continue;
                try
                {
                    using var stream = new FileStream(info, FileMode.CreateNew, FileAccess.Write);
                    stream.Write(new UTF8Encoding(false).GetBytes(text));
                    break;
                }
                catch (IOException) when (File.Exists(info) && number < 10000)
                {
                    // Taken a moment ago by something else; the next name
                }
            }

            if (isFolder) Directory.Move(full, target);
            else File.Move(full, target);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // A folder on another drive than the trash cannot be moved there in one step. Nothing is left half done
            if (info is not null && (File.Exists(full) || Directory.Exists(full)))
            {
                try
                {
                    File.Delete(info);
                }
                catch (Exception cleanup) when (cleanup is IOException or UnauthorizedAccessException)
                {
                    // An info file without its file is ignored by file managers
                }
            }
            return false;
        }
    }

    /// <summary>A path as the specification wants it: each part percent-encoded as in a URL, the slashes kept.</summary>
    private static string EscapedPath(string fullPath) =>
        string.Join('/', fullPath.Split(Path.DirectorySeparatorChar).Select(Uri.EscapeDataString));
}
