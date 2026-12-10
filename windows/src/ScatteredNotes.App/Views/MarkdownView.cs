using System.Diagnostics;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Documents;
using Avalonia.Layout;
using Avalonia.Media;
using Markdig;
using Markdig.Extensions.Tables;
using Markdig.Extensions.TaskLists;
using Markdig.Syntax;
using Markdig.Syntax.Inlines;

namespace ScatteredNotes.App.Views;

/// <summary>
/// Read-only Markdown preview built from native controls, so checkboxes can be clicked to tick items.
/// </summary>
internal sealed class MarkdownView : UserControl
{
    private static readonly MarkdownPipeline Pipeline = new MarkdownPipelineBuilder()
        .UseTaskLists()
        .UseAutoLinks()
        .UseEmphasisExtras()
        .UsePipeTables()
        .Build();

    private readonly Action<int> _onToggleLine;

    /// <summary>
    /// Finds the file of a picture link, e.g. <c>attachments/x.jpg</c>, or says null when there is none. Without
    /// it, pictures show by name only.
    /// </summary>
    public Func<string, string?>? PictureFile { get; set; }
    private readonly StackPanel _panel = new() { Spacing = 10, Margin = new Thickness(24, 16) };
    private string? _rendered;

    /// <param name="onToggleLine">Called with the source line of a checkbox that was clicked.</param>
    public MarkdownView(Action<int> onToggleLine)
    {
        _onToggleLine = onToggleLine;
        Content = new ScrollViewer { Content = _panel };
    }

    public void Render(string markdown)
    {
        if (markdown == _rendered) return;
        _rendered = markdown;
        _panel.Children.Clear();
        foreach (var block in Markdown.Parse(markdown, Pipeline)) _panel.Children.Add(BlockView(block));
    }

    private Control BlockView(Block block)
    {
        switch (block)
        {
            case HeadingBlock heading:
                var size = heading.Level switch { 1 => 26, 2 => 21, 3 => 17, _ => 15 };
                return Inlines(heading.Inline, size, FontWeight.SemiBold);
            case ParagraphBlock paragraph:
                return Inlines(paragraph.Inline);
            case ListBlock list:
                return ListView(list);
            case FencedCodeBlock or CodeBlock:
                var code = string.Join("\n", ((LeafBlock)block).Lines.Lines.Take(((LeafBlock)block).Lines.Count).Select(l => l.ToString()));
                return new Border
                {
                    Classes = { "badge" },
                    CornerRadius = new CornerRadius(6),
                    Padding = new Thickness(12, 8),
                    Child = new SelectableTextBlock { Text = code, FontFamily = new FontFamily("Cascadia Mono, Consolas, Menlo, monospace"), FontSize = 13, TextWrapping = TextWrapping.Wrap },
                };
            case QuoteBlock quote:
                var inner = new StackPanel { Spacing = 6 };
                foreach (var child in quote) inner.Children.Add(BlockView(child));
                return new Border { BorderThickness = new Thickness(3, 0, 0, 0), Padding = new Thickness(12, 2), Child = inner }
                    .Themed(Border.BorderBrushProperty, "WcagBorder");
            case Table table:
                return TableView(table);
            case ThematicBreakBlock:
                return new Border { Height = 1, Margin = new Thickness(0, 4) }.Themed(Border.BackgroundProperty, "CardBorder");
            case ContainerBlock container:
                var stack = new StackPanel { Spacing = 6 };
                foreach (var child in container) stack.Children.Add(BlockView(child));
                return stack;
            case LeafBlock leaf when leaf.Inline is not null:
                return Inlines(leaf.Inline);
            default:
                return new Border();
        }
    }

    /// <summary>A pipe table as a grid with cell borders, a bold shaded header row and the columns' alignment, as Obsidian draws it.</summary>
    private Control TableView(Table table)
    {
        var rows = table.OfType<TableRow>().ToList();
        var columns = rows.Count == 0 ? 0 : rows.Max(r => r.Count);
        var grid = new Grid { HorizontalAlignment = HorizontalAlignment.Left };
        for (var c = 0; c < columns; c++) grid.ColumnDefinitions.Add(new ColumnDefinition(GridLength.Auto) { MaxWidth = 360 });
        for (var r = 0; r < rows.Count; r++)
        {
            grid.RowDefinitions.Add(new RowDefinition(GridLength.Auto));
            var cells = rows[r].OfType<TableCell>().ToList();
            for (var c = 0; c < cells.Count; c++)
            {
                var cell = cells[c];
                var text = Inlines((cell.FirstOrDefault() as LeafBlock)?.Inline, 14, rows[r].IsHeader ? FontWeight.SemiBold : FontWeight.Normal);
                var alignment = c < table.ColumnDefinitions.Count ? table.ColumnDefinitions[c].Alignment : null;
                text.TextAlignment = alignment switch
                {
                    TableColumnAlign.Center => TextAlignment.Center,
                    TableColumnAlign.Right => TextAlignment.Right,
                    _ => TextAlignment.Left,
                };
                var box = new Border
                {
                    BorderThickness = new Thickness(c == 0 ? 1 : 0, r == 0 ? 1 : 0, 1, 1),
                    Padding = new Thickness(10, 6),
                    Child = text,
                }.Themed(Border.BorderBrushProperty, "WcagBorder");
                if (rows[r].IsHeader) box.Themed(Border.BackgroundProperty, "WcagBadgeBackground");
                Grid.SetRow(box, r);
                Grid.SetColumn(box, c);
                grid.Children.Add(box);
            }
        }
        return new ScrollViewer { HorizontalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Auto, VerticalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Disabled, Content = grid };
    }

    private Control ListView(ListBlock list)
    {
        var stack = new StackPanel { Spacing = 4 };
        var number = int.TryParse(list.OrderedStart, out var start) ? start : 1;
        foreach (var item in list.OfType<ListItemBlock>())
        {
            var task = (item.FirstOrDefault() as ParagraphBlock)?.Inline?.FirstChild as TaskList;
            Control marker;
            if (task is not null)
            {
                var line = item.Line;
                var box = new CheckBox { IsChecked = task.Checked, MinWidth = 0, Padding = new Thickness(0), VerticalAlignment = VerticalAlignment.Top };
                box.Click += (_, _) => _onToggleLine(line);
                marker = box;
            }
            else
            {
                marker = new TextBlock { Text = list.IsOrdered ? $"{number}." : "•", MinWidth = 18, Classes = { "WcagSecondaryText" } };
            }
            number++;

            var content = new StackPanel { Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
            foreach (var child in item) content.Children.Add(BlockView(child));
            if (task is { Checked: true }) content.Opacity = 0.7;

            var row = new DockPanel();
            DockPanel.SetDock(marker, Dock.Left);
            marker.Margin = new Thickness(0, 0, 8, 0);
            row.Children.Add(marker);
            row.Children.Add(content);
            stack.Children.Add(row);
        }
        return stack;
    }

    private SelectableTextBlock Inlines(ContainerInline? container, double size = 15, FontWeight weight = FontWeight.Normal)
    {
        var block = new SelectableTextBlock { FontSize = size, FontWeight = weight, TextWrapping = TextWrapping.Wrap, LineHeight = size * 1.45 };
        if (container is not null) AddInlines(block.Inlines!, container, null);
        return block;
    }

    private void AddInlines(InlineCollection target, ContainerInline container, Func<Run, Run>? style)
    {
        foreach (var inline in container)
        {
            switch (inline)
            {
                case TaskList:
                    break;
                case LiteralInline literal:
                    target.Add(Styled(new Run(literal.Content.ToString()), style));
                    break;
                case CodeInline code:
                    target.Add(Styled(new Run(code.Content) { FontFamily = new FontFamily("Cascadia Mono, Consolas, Menlo, monospace") }, style));
                    break;
                case LineBreakInline:
                    target.Add(new LineBreak());
                    break;
                case EmphasisInline emphasis:
                    Func<Run, Run> emphasised = emphasis.DelimiterChar == '~'
                        ? run => { run.TextDecorations = TextDecorations.Strikethrough; return run; }
                        : emphasis.DelimiterCount >= 2
                            ? run => { run.FontWeight = FontWeight.Bold; return run; }
                            : run => { run.FontStyle = FontStyle.Italic; return run; };
                    AddInlines(target, emphasis, run => emphasised(style?.Invoke(run) ?? run));
                    break;
                case LinkInline { IsImage: true } picture:
                    target.Add(new InlineUIContainer(PictureView(picture)));
                    break;
                case LinkInline link:
                    var text = new TextBlock { TextDecorations = TextDecorations.Underline, Classes = { "WcagBlue" } };
                    AddInlines(text.Inlines!, link, style);
                    if (text.Inlines!.Count == 0) text.Text = link.Url;
                    var url = link.Url;
                    var words = string.Concat(link.Descendants<LiteralInline>().Select(l => l.Content.ToString()));
                    if (url is not null && Uri.TryCreate(url, UriKind.Absolute, out var uri) && uri.Scheme is "http" or "https" or "mailto")
                        ActsAsLink(text, words.Length > 0 ? words : url, () => Open(uri.ToString()));
                    target.Add(new InlineUIContainer(text));
                    break;
                case AutolinkInline autolink:
                    target.Add(Styled(new Run(autolink.Url), style));
                    break;
                case HtmlInline html:
                    target.Add(Styled(new Run(html.Tag), style));
                    break;
                case ContainerInline nested:
                    AddInlines(target, nested, style);
                    break;
            }
        }
    }

    private static Run Styled(Run run, Func<Run, Run>? style) => style?.Invoke(run) ?? run;

    /// <summary>
    /// A picture link. A picture kept with the notes is drawn, scaled down to fit; a click opens the file. One
    /// that cannot be drawn here (a PDF, a HEIC photo, a file that is missing) shows as a picture sign and its
    /// name, not as a link that goes nowhere.
    /// </summary>
    private Control PictureView(LinkInline picture)
    {
        var url = picture.Url ?? "";
        var alt = string.Concat(picture.Descendants<LiteralInline>().Select(l => l.Content.ToString()));
        var isWeb = Uri.TryCreate(url, UriKind.Absolute, out var uri) && uri.Scheme is "http" or "https";
        var file = isWeb ? null : PictureFile?.Invoke(url);
        var name = alt.Length > 0 ? alt : isWeb ? url : Path.GetFileName(Uri.UnescapeDataString(url));

        Control view;
        if (file is not null && Pictures.Load(file) is { } bitmap)
        {
            view = new Image
            {
                Source = bitmap,
                MaxWidth = Math.Min(560, bitmap.PixelSize.Width),
                Stretch = Stretch.Uniform,
                StretchDirection = StretchDirection.DownOnly,
                HorizontalAlignment = HorizontalAlignment.Left,
                Margin = new Thickness(0, 4),
            };
            Avalonia.Automation.AutomationProperties.SetName(view, alt.Length > 0 ? $"Picture: {alt}" : "Picture");
        }
        else
        {
            var label = new TextBlock { Text = $"🖼 {name}", Classes = { file is not null || isWeb ? "WcagBlue" : "WcagSecondaryText" } };
            if (file is null && !isWeb) ToolTip.SetTip(label, "This picture's file is not in the notes folder on this computer.");
            view = label;
        }
        if (file is null && !isWeb) return view;

        if (view is Image)
        {
            ToolTip.SetTip(view, "Open the picture");
            // A picture has no background to show the keyboard focus with, so a frame around it does
            view = new Border { Child = view, BorderThickness = new Thickness(2), HorizontalAlignment = HorizontalAlignment.Left };
        }
        ActsAsLink(view, alt.Length > 0 ? $"Picture: {alt}" : $"Picture: {name}", () => Open(file ?? uri!.ToString()));
        return view;
    }

    /// <summary>
    /// Makes a piece of the preview work as a link: a click opens it, and so do Enter and Space once Tab has
    /// brought the keyboard to it. A screen reader is told it is a link and what it is called.
    /// </summary>
    private static void ActsAsLink(Control view, string name, Action open)
    {
        view.Classes.Add("previewLink");
        view.Cursor = new Avalonia.Input.Cursor(Avalonia.Input.StandardCursorType.Hand);
        view.Focusable = true;
        Avalonia.Automation.AutomationProperties.SetName(view, name);
        Avalonia.Automation.AutomationProperties.SetControlTypeOverride(view, Avalonia.Automation.Peers.AutomationControlType.Hyperlink);
        view.PointerPressed += (_, _) => open();
        view.KeyDown += (_, e) =>
        {
            if (e.Key is not (Avalonia.Input.Key.Enter or Avalonia.Input.Key.Space) || e.KeyModifiers != Avalonia.Input.KeyModifiers.None) return;
            e.Handled = true;
            open();
        };
    }

    private static void Open(string target)
    {
        try
        {
            Process.Start(new ProcessStartInfo(target) { UseShellExecute = true })?.Dispose();
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException or IOException)
        {
            // Nothing on this system opens it
        }
    }

    /// <summary>Pictures as drawn, kept so the preview does not read and scale every file again each time it is drawn.</summary>
    private static class Pictures
    {
        private const int Kept = 24;
        /// <summary>Wide enough for the preview on a high-resolution screen.</summary>
        private const int Width = 1120;
        private static readonly HashSet<string> Drawable = new(StringComparer.OrdinalIgnoreCase) { ".jpg", ".jpeg", ".png", ".gif", ".webp", ".bmp" };
        private static readonly Dictionary<string, (DateTime Modified, Avalonia.Media.Imaging.Bitmap? Bitmap)> Loaded = new(StringComparer.Ordinal);
        private static readonly Queue<string> Order = new();

        public static Avalonia.Media.Imaging.Bitmap? Load(string file)
        {
            if (!Drawable.Contains(Path.GetExtension(file))) return null;
            try
            {
                var modified = File.GetLastWriteTimeUtc(file);
                if (Loaded.TryGetValue(file, out var kept) && kept.Modified == modified) return kept.Bitmap;
                Avalonia.Media.Imaging.Bitmap? bitmap;
                try
                {
                    using var stream = File.OpenRead(file);
                    bitmap = Avalonia.Media.Imaging.Bitmap.DecodeToWidth(stream, Width);
                }
                catch (Exception e) when (e is not (IOException or UnauthorizedAccessException or OutOfMemoryException))
                {
                    // Not a picture this app can draw, whatever its name says
                    bitmap = null;
                }
                if (!Loaded.ContainsKey(file)) Order.Enqueue(file);
                Loaded[file] = (modified, bitmap);
                // The oldest are let go; one still on screen stays alive there
                while (Order.Count > Kept) Loaded.Remove(Order.Dequeue());
                return bitmap;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                return null;
            }
        }
    }
}
