using ScatteredNotes.Core.Models;

namespace ScatteredNotes.Core.Tests;

/// <summary>Pictures the Mac, iPhone and Android apps put in notes: read by the same rules here.</summary>
public class AttachmentsTests
{
    [Fact]
    public void PictureLinksAreFound()
    {
        var links = Attachments.Links("see ![receipt](attachments/2026-12-03-101500-a1b2.jpg) and ![](<attachments/my scan.png>)");
        Assert.Equal(["attachments/2026-12-03-101500-a1b2.jpg", "attachments/my scan.png"], links.Select(l => l.Path));
        Assert.Equal("receipt", links[0].Alt);
        // Web pictures and links to other kinds of files are not pictures kept with the notes
        Assert.Empty(Attachments.Links("![logo](https://example.com/logo.png) ![doc](attachments/notes.txt) [not a picture](attachments/a.jpg)"));
    }

    [Fact]
    public void AListPreviewShowsAPictureSignNotTheLink()
    {
        var note = new Note { Title = "Receipts", Content = "![](attachments/2026-12-03-101500-a1b2.jpg)\nLunch with ![bill](attachments/b.png) attached" };
        Assert.Equal("🖼 Lunch with 🖼 attached", note.PreviewExcerpt);
        Assert.Equal("plain text", new Note { Title = "T", Content = "plain text" }.PreviewExcerpt);
    }

    [Fact]
    public void APictureIsLookedForInTheNotesFolderOnly()
    {
        using var temp = new TempStore();
        var attachments = Path.Combine(temp.Root, "attachments");
        Directory.CreateDirectory(attachments);
        var picture = Path.Combine(attachments, "my scan.png");
        File.WriteAllText(picture, "png");
        var project = Path.Combine(temp.Root, "Projects", "Trip");
        Directory.CreateDirectory(project);
        var beside = Path.Combine(project, "map.jpg");
        File.WriteAllText(beside, "jpg");
        var outside = Path.Combine(Path.GetDirectoryName(temp.Root)!, "outside-" + Guid.NewGuid().ToString("N") + ".png");
        File.WriteAllText(outside, "png");
        try
        {
            Assert.Equal(picture, Attachments.FilePath("attachments/my scan.png", temp.Root));
            Assert.Equal(picture, Attachments.FilePath("attachments/my%20scan.png", temp.Root));
            // Beside the note, as Obsidian allows
            Assert.Null(Attachments.FilePath("map.jpg", temp.Root));
            Assert.Equal(beside, Attachments.FilePath("map.jpg", temp.Root, project));
            // Never outside the notes folder, and never a missing file
            Assert.Null(Attachments.FilePath("../" + Path.GetFileName(outside), temp.Root));
            Assert.Null(Attachments.FilePath(outside, temp.Root));
            Assert.Null(Attachments.FilePath("attachments/gone.png", temp.Root));
        }
        finally
        {
            File.Delete(outside);
        }
    }
}
