using ScatteredNotes.Core.Models;
using ScatteredNotes.Core.Storage;

namespace ScatteredNotes.Core.Tests;

/// <summary>
/// Linux lets "work" lie beside "Work", and "Idea.md" beside "idea.md". Windows and the Mac hold one of each,
/// so a notes folder with such pairs cannot sync to them whole. The app never makes such a pair, on any system.
/// </summary>
public class CaseOnlyNamesTests
{
    [Fact]
    public void AProjectNamedAsAnotherInOtherCapitalsIsThatProject()
    {
        using var temp = new TempStore();
        Assert.Equal("Work", temp.Store.CreateProject("Work"));

        Assert.Equal("Work", temp.Store.CreateProject("work"));

        Assert.Equal(["Work"], temp.Store.Projects.Select(p => p.Name));
        Assert.Equal(["Work"], Directory.GetDirectories(temp.Store.ProjectsPath).Select(Path.GetFileName));
    }

    [Fact]
    public void ANoteThatSpellsItsProjectInOtherCapitalsStaysInTheProjectsFolder()
    {
        using var temp = new TempStore();
        temp.Store.CreateProject("Work");
        var path = Path.Combine(temp.Store.ProjectsPath, "Work", "2026-12-10_Plan.md");
        File.WriteAllText(path, "---\nid: 6F9619FF-8B86-D011-B42D-00C04FC964FF\ntitle: \"Plan\"\ntype: project\ntarget: \"work\"\n---\n\ntext\n");
        temp.Store.LoadAll();
        var note = temp.Store.Notes.Single();

        Assert.True(temp.Store.Save(note with { Content = "text\nmore\n" }));

        Assert.Equal(["Work"], Directory.GetDirectories(temp.Store.ProjectsPath).Select(Path.GetFileName));
        var saved = temp.Store.Notes.Single();
        Assert.Equal(Path.Combine(temp.Store.ProjectsPath, "Work"), Path.GetDirectoryName(saved.FilePath));
        Assert.Contains("more", File.ReadAllText(saved.FilePath!));
    }

    [Fact]
    public void ANoteMovedToAProjectSpelledInOtherCapitalsGoesIntoTheFolderThatIsThere()
    {
        using var temp = new TempStore();
        temp.Store.CreateProject("Work");
        var note = temp.Store.CreateNote("Plan", "text");

        Assert.True(temp.Store.Move(note, CategoryType.Project, "WORK"));

        Assert.Equal(["Work"], Directory.GetDirectories(temp.Store.ProjectsPath).Select(Path.GetFileName));
        Assert.Single(Directory.GetFiles(Path.Combine(temp.Store.ProjectsPath, "Work"), "*.md"));
    }

    [Fact]
    public void TwoNotesOfOneDayNamedAlikeButForCapitalsGetDifferentFiles()
    {
        using var temp = new TempStore();
        var first = temp.Store.CreateNote("Idea", "first");
        var second = temp.Store.CreateNote("idea", "second");

        var names = new[] { first, second }.Select(n => Path.GetFileName(n.FilePath!)).ToList();
        Assert.Equal(2, names.Distinct(StringComparer.OrdinalIgnoreCase).Count());
        Assert.Equal(2, Directory.GetFiles(temp.Store.InboxPath, "*.md").Length);
        Assert.Contains("first", File.ReadAllText(first.FilePath!));
        Assert.Contains("second", File.ReadAllText(second.FilePath!));
    }

    [Fact]
    public void ANoteRenamedOnlyInItsCapitalsKeepsOneFile()
    {
        using var temp = new TempStore();
        var note = temp.Store.CreateNote("idea", "text");

        Assert.True(temp.Store.Save(note with { Title = "Idea" }));

        var file = Assert.Single(Directory.GetFiles(temp.Store.InboxPath, "*.md"));
        Assert.Contains("title: \"Idea\"", File.ReadAllText(file));
        Assert.Single(temp.Store.Notes);
    }

    [Fact]
    public void TheSpellingOfAFolderThatIsThereIsFound()
    {
        using var temp = new TempStore();
        Directory.CreateDirectory(Path.Combine(temp.Root, "Projects", "Work"));
        var projects = Path.Combine(temp.Root, "Projects");

        Assert.Equal("Work", NoteStore.ExistingSpelling(projects, "Work"));
        Assert.Equal("Work", NoteStore.ExistingSpelling(projects, "work", lookFirst: true));
        Assert.Equal("Work", NoteStore.ExistingSpelling(projects, "WORK", lookFirst: true));
        Assert.Null(NoteStore.ExistingSpelling(projects, "Home"));
        Assert.Null(NoteStore.ExistingSpelling(Path.Combine(temp.Root, "nowhere"), "Work"));
    }

    [Fact]
    public void AFileNameUsedInOtherCapitalsIsTaken()
    {
        using var temp = new TempStore();
        var file = Path.Combine(temp.Root, "Idea.md");
        File.WriteAllText(file, "x");

        Assert.True(NoteStore.IsTaken(file));
        Assert.True(NoteStore.IsTaken(Path.Combine(temp.Root, "idea.md")));
        Assert.False(NoteStore.IsTaken(Path.Combine(temp.Root, "Other.md")));
        // A note's own file does not stand in its own way
        Assert.False(NoteStore.IsTaken(file, own: file));
    }
}
