using System.Text.Json;
using ScatteredNotes.Core.Updates;

namespace ScatteredNotes.Core.Tests;

public class UpdateTests
{
    private static AppVersion V(string text) => AppVersion.Parse(text)!;

    private static Release R(string tag, string[]? assets = null, bool draft = false, bool prerelease = false, string body = "Notes") =>
        Release.FromJson(JsonSerializer.Serialize(new
        {
            tag_name = tag,
            body,
            html_url = $"https://github.com/and/scattered-notes/releases/tag/{tag}",
            draft,
            prerelease,
            assets = (assets ?? ["ScatteredNotes-1.1.1-mac.zip", "ScatteredNotes-1.1.1-windows.exe"])
                .Select(name => new { name, size = 10, browser_download_url = $"https://example.invalid/{name}" }),
        }))!;

    [Fact]
    public void VersionsCompareNumberByNumber()
    {
        Assert.True(V("1.1.1") > V("1.1.0"));
        Assert.True(V("1.10.0") > V("v1.9.0"));
        Assert.Equal(V("1.1"), V("1.1.0"));
        Assert.Null(AppVersion.Parse("1.2.0-beta"));
        Assert.Null(AppVersion.Parse("latest"));
        Assert.Null(AppVersion.Parse(""));
    }

    [Fact]
    public void ALinuxAppIsOfferedOnlyAReleaseWithADownloadForIt()
    {
        var installed = V("1.1.0");
        string[] linux =
        [
            "ScatteredNotes-1.1.1-mac.zip", "ScatteredNotes-1.1.1-linux-x64.tar.gz", "ScatteredNotes-1.1.1-linux-arm64.tar.gz",
            "scattered-notes_1.1.1_amd64.deb", "scattered-notes_1.1.1_arm64.deb", "SHA256SUMS",
        ];
        // A release with a Windows file and none for Linux is nothing a Linux user can install
        Assert.False(R("v1.1.1").IsUpdate(installed, null, UpdateTarget.LinuxX64));
        Assert.False(R("v1.1.1", ["ScatteredNotes-1.1.1-linux-x64.tar.gz"]).IsUpdate(installed, null, UpdateTarget.LinuxArm64));
        Assert.True(R("v1.1.1", linux).IsUpdate(installed, null, UpdateTarget.LinuxX64));
        Assert.True(R("v1.1.1", linux).IsUpdate(installed, null, UpdateTarget.LinuxArm64));
        Assert.False(R("v1.1.1", linux).IsUpdate(installed, null, UpdateTarget.Windows));
        Assert.False(R("v1.1.1", linux).IsUpdate(installed, "v1.1.1", UpdateTarget.LinuxX64));
        Assert.False(R("v1.1.0", linux).IsUpdate(installed, null, UpdateTarget.LinuxX64));
    }

    [Fact]
    public void TheDownloadIsTheOneForTheProcessorAndTheWayTheAppWasInstalled()
    {
        var release = R("v1.1.1",
        [
            "ScatteredNotes-1.1.1-windows.exe", "ScatteredNotes-1.1.1-linux-x64.tar.gz", "ScatteredNotes-1.1.1-linux-arm64.tar.gz",
            "scattered-notes_1.1.1_amd64.deb", "scattered-notes_1.1.1_arm64.deb",
        ]);
        Assert.Equal("ScatteredNotes-1.1.1-windows.exe", release.AssetFor(UpdateTarget.Windows)?.Name);
        Assert.Equal("ScatteredNotes-1.1.1-linux-x64.tar.gz", release.AssetFor(UpdateTarget.LinuxX64)?.Name);
        Assert.Equal("scattered-notes_1.1.1_amd64.deb", release.AssetFor(UpdateTarget.LinuxX64, package: true)?.Name);
        Assert.Equal("ScatteredNotes-1.1.1-linux-arm64.tar.gz", release.AssetFor(UpdateTarget.LinuxArm64)?.Name);
        Assert.Equal("scattered-notes_1.1.1_arm64.deb", release.AssetFor(UpdateTarget.LinuxArm64, package: true)?.Name);
        // Without a package in the release, the other kind is better than nothing
        Assert.Equal("ScatteredNotes-1.1.1-linux-x64.tar.gz",
            R("v1.1.1", ["ScatteredNotes-1.1.1-linux-x64.tar.gz"]).AssetFor(UpdateTarget.LinuxX64, package: true)?.Name);
    }

    [Fact]
    public void OnlyNewerPublishedReleasesWithAWindowsDownloadAreOffered()
    {
        var installed = V("1.1.0");
        Assert.True(R("v1.1.1").IsUpdate(installed, null));
        Assert.False(R("v1.1.0").IsUpdate(installed, null));
        Assert.False(R("v1.0.9").IsUpdate(installed, null));
        Assert.False(R("v1.1.1", draft: true).IsUpdate(installed, null));
        Assert.False(R("v1.1.1", prerelease: true).IsUpdate(installed, null));
        Assert.False(R("v1.1.1", ["ScatteredNotes-1.1.1-mac.zip"]).IsUpdate(installed, null));
        Assert.Equal("ScatteredNotes-1.1.1-windows.exe", R("v1.1.1").WindowsAsset?.Name);
    }

    [Fact]
    public void SkippedVersionIsNotOfferedButALaterOneIs()
    {
        Assert.False(R("v1.1.1").IsUpdate(V("1.1.0"), "v1.1.1"));
        Assert.True(R("v1.2.0").IsUpdate(V("1.1.0"), "v1.1.1"));
    }

    [Fact]
    public void NotesDropTheDownloadTable()
    {
        Assert.Equal("Intro\n\n\n### Fixed\n- Sync", R("v1.1.1", body: "Intro\r\n\r\n| A | B |\r\n|---|---|\r\n\r\n### Fixed\r\n- Sync").Notes);
    }

    [Fact]
    public void BadJsonIsNotARelease()
    {
        Assert.Null(Release.FromJson("{ nope"));
    }

    [Fact]
    public void ADownloadIsCheckedAgainstTheSizeAndChecksumOfTheRelease()
    {
        var path = Path.Combine(Path.GetTempPath(), "sn-update-" + Guid.NewGuid().ToString("N"));
        try
        {
            File.WriteAllText(path, "the new version");
            var sha = Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(path)));
            Release.Asset Asset(long size, string? digest) => new() { Name = "ScatteredNotes-1.2.0-windows.exe", Size = size, Digest = digest };

            Assert.True(Asset(15, "sha256:" + sha).IsIntact(path));
            Assert.True(Asset(15, "SHA256:" + sha.ToUpperInvariant()).IsIntact(path));
            // Cut short, or the right size with other bytes
            Assert.False(Asset(16, "sha256:" + sha).IsIntact(path));
            Assert.False(Asset(15, "sha256:" + new string('0', 64)).IsIntact(path));
            // A release from before GitHub recorded checksums, or a kind this app does not know: size only
            Assert.True(Asset(15, null).IsIntact(path));
            Assert.True(Asset(15, "sha512:abcd").IsIntact(path));
            Assert.False(Asset(14, null).IsIntact(path));
        }
        finally
        {
            File.Delete(path);
        }
    }

    [Fact]
    public void TheChecksumIsReadFromTheReleaseJson()
    {
        var sha = new string('a', 64);
        var release = Release.FromJson($$"""{"tag_name":"v1.2.0","assets":[{"name":"ScatteredNotes-1.2.0-windows.exe","size":10,"browser_download_url":"https://example.invalid/x","digest":"sha256:{{sha}}"}]}""")!;
        Assert.Equal(sha, release.WindowsAsset!.Sha256);
        Assert.Null(R("v1.1.1").WindowsAsset!.Sha256);
    }
}
