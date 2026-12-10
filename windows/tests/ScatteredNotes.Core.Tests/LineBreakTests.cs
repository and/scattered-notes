using ScatteredNotes.Core.Text;

namespace ScatteredNotes.Core.Tests;

/// <summary>Text pasted from another program takes the line ending of the note it goes into.</summary>
public class LineBreakTests
{
    [Fact]
    public void TextFromTheWindowsClipboardTakesTheNotesLineEnding()
    {
        Assert.Equal("one\ntwo\n\nthree", LineText.WithBreak("one\r\ntwo\r\n\r\nthree", "\n"));
        // An old Mac ending and a mix are also made one kind
        Assert.Equal("one\ntwo\nthree\n", LineText.WithBreak("one\rtwo\r\nthree\n", "\n"));
    }

    [Fact]
    public void TextGoingIntoANoteWithWindowsEndingsGetsThem()
    {
        Assert.Equal("one\r\ntwo\r\nthree", LineText.WithBreak("one\ntwo\r\nthree", "\r\n"));
    }

    [Fact]
    public void TextThatAlreadyFitsIsLeftAsItIs()
    {
        const string lf = "one\ntwo";
        Assert.Same(lf, LineText.WithBreak(lf, "\n"));
        const string none = "one line";
        Assert.Same(none, LineText.WithBreak(none, "\r\n"));
        Assert.Equal("", LineText.WithBreak("", "\n"));
    }

    [Fact]
    public void APastedBlockKeepsANoteInOneKindOfLineEnding()
    {
        const string note = "- [ ] first\n- [ ] second\n";
        var pasted = LineText.WithBreak("from\r\nWindows\r\n", LineText.DominantBreak(note));
        Assert.DoesNotContain('\r', note + pasted);
    }
}
