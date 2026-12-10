using ScatteredNotes.Core.Models;

namespace ScatteredNotes.Core.Tests;

/// <summary>
/// A note without a title is named from its first line by the Mac app's rules, so the same note has the same
/// title on every device, and a title written to the file here is the one the Mac would have written.
/// </summary>
public class TitleTests
{
    [Fact]
    public void AProjectMarkIsNotPartOfATitle()
    {
        Assert.Equal("Call the bank about the loan", new Note { Content = "Call the bank +Home about the loan" }.DisplayTitle);
        Assert.Equal("Draft", new Note { Content = "# +Website Draft\nmore" }.DisplayTitle);
        // People and tags stay: they say what the note is about
        Assert.Equal("Ask @sam about #tax", new Note { Content = "Ask @sam about #tax +Home" }.DisplayTitle);
        // A line that is only a project mark names nothing; the next line does
        Assert.Equal("Second line", new Note { Content = "+Home\nSecond line" }.DisplayTitle);
        // "+" in the middle of a word or before a number is not a project
        Assert.Equal("2+2 and C++ and +1", new Note { Content = "2+2 and C++ and +1" }.DisplayTitle);
    }

    [Fact]
    public void ALongFirstLineIsCutAtAWholeWord()
    {
        var line = "Remember to ask the landlord about the heating before the winter comes and it is too late";
        var title = new Note { Content = line }.DisplayTitle;
        Assert.Equal("Remember to ask the landlord about the heating before the", title);
        Assert.True(title.Length <= Note.MaxTitleLength);

        // Sixty characters or fewer stay whole
        var sixty = new string('a', 29) + " " + new string('b', 30);
        Assert.Equal(sixty, Note.Concise(sixty));
        // One very long word is cut at sixty, not at a space near the start
        var word = "See " + new string('x', 100);
        Assert.Equal(word[..60], Note.Concise(word));
        // Characters are counted as seen: sixty-one emoji are cut to sixty, never through one
        var emoji = string.Concat(Enumerable.Repeat("📅", 61));
        Assert.Equal(string.Concat(Enumerable.Repeat("📅", 60)), Note.Concise(emoji));
    }

    [Fact]
    public void AQuickCaptureNoteGetsAShortTitleWithoutItsProject()
    {
        // As Quick Capture writes it: an empty title, the text as the body
        var raw = "---\nid: 6F9619FF-8B86-D011-B42D-00C04FC964FF\ntitle: \"\"\ntype: project\ntarget: \"Home\"\n---\n\n"
            + "+Home call the plumber about the kitchen tap that has been dripping since the weekend\n";
        var note = NoteFormat.Parse(raw, "/notes/Projects/Home/2026-12-10_x.md");
        Assert.Equal("call the plumber about the kitchen tap that has been", note.Title);
        // The title goes into the file at the next save, so this is what every device then shows
        Assert.Contains("title: \"call the plumber about the kitchen tap that has been\"\n", NoteFormat.Serialize(note));
    }

    [Fact]
    public void ATitleLineWithNothingAfterTheColonNamesTheNoteByItsFile()
    {
        var bare = NoteFormat.Parse("---\ntitle:\ntags: [a]\n---\n\nfirst line\n", "/notes/Inbox/Shopping list.md");
        Assert.Equal("Shopping list", bare.Title);
        // An empty title that is written out is a title: the first line names the note
        var empty = NoteFormat.Parse("---\ntitle: \"\"\n---\n\nfirst line\n", "/notes/Inbox/Shopping list.md");
        Assert.Equal("first line", empty.Title);
    }

    [Fact]
    public void ATargetLineWithNothingAfterTheColonIsNoTarget()
    {
        var note = NoteFormat.Parse("---\ntitle: \"T\"\ntype: project\ntarget:\n---\n\ntext\n");
        Assert.Null(note.TargetName);
    }
}
