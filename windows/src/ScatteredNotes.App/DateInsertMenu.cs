using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using ScatteredNotes.Core.Text;

namespace ScatteredNotes.App;

/// <summary>
/// Today's date, or the date and the time, written where the cursor is in a text box: from the menu a right-click
/// shows, or with Ctrl+Shift+D (date) and Ctrl+Alt+Shift+D (date and time), the keys the Mac app uses with ⌘.
/// </summary>
internal static class DateInsertMenu
{
    public static T InsertsDates<T>(this T box) where T : TextBox
    {
        box.AddHandler(InputElement.KeyDownEvent, (_, e) =>
        {
            var keys = e.KeyModifiers;
            if (e.Key != Key.D || !keys.HasFlag(KeyModifiers.Control) || !keys.HasFlag(KeyModifiers.Shift) || keys.HasFlag(KeyModifiers.Meta)) return;
            Insert(box, withTime: keys.HasFlag(KeyModifiers.Alt));
            e.Handled = true;
        }, RoutingStrategies.Tunnel);

        var cut = new MenuItem { Header = "Cut", InputGesture = new KeyGesture(Key.X, KeyModifiers.Control) };
        cut.Click += (_, _) => box.Cut();
        var copy = new MenuItem { Header = "Copy", InputGesture = new KeyGesture(Key.C, KeyModifiers.Control) };
        copy.Click += (_, _) => box.Copy();
        var paste = new MenuItem { Header = "Paste", InputGesture = new KeyGesture(Key.V, KeyModifiers.Control) };
        paste.Click += (_, _) => box.Paste();
        var date = new MenuItem { Header = "Insert Today's Date", InputGesture = new KeyGesture(Key.D, KeyModifiers.Control | KeyModifiers.Shift) };
        date.Click += (_, _) => Insert(box, withTime: false);
        var dateAndTime = new MenuItem
        {
            Header = "Insert Date and Time",
            InputGesture = new KeyGesture(Key.D, KeyModifiers.Control | KeyModifiers.Alt | KeyModifiers.Shift),
        };
        dateAndTime.Click += (_, _) => Insert(box, withTime: true);

        var menu = new ContextMenu { Items = { cut, copy, paste, new Separator(), date, dateAndTime } };
        menu.Opening += (_, _) =>
        {
            cut.IsEnabled = box.CanCut;
            copy.IsEnabled = box.CanCopy;
            paste.IsEnabled = box.CanPaste;
            date.IsEnabled = dateAndTime.IsEnabled = !box.IsReadOnly;
        };
        // In place of the text box's own Cut, Copy and Paste menu, which has no room for more items
        box.ContextFlyout = null;
        box.ContextMenu = menu;
        return box;
    }

    /// <summary>Typed as text input, so it replaces a selection, the note is saved, and Undo takes it back</summary>
    private static void Insert(TextBox box, bool withTime)
    {
        if (box.IsReadOnly) return;
        box.Focus();
        box.RaiseEvent(new TextInputEventArgs
        {
            RoutedEvent = InputElement.TextInputEvent,
            Text = DateInsert.Text(DateTime.Now, withTime),
        });
    }
}
