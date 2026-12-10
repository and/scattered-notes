import SwiftUI

/// The height of the bar at the top of the note list and of the note, so the line under each sits at the same height
enum PaneHeader {
    static let height: CGFloat = 48
}

public enum NoteSortOption: String, CaseIterable {
    case dateUpdated = "Date Modified"
    case dateCreated = "Date Created"
    case title = "Title"
}

public struct NoteListView: View {
    @ObservedObject var storageManager = NoteStorageManager.shared
    @ObservedObject private var highlight = NoteHighlight.shared
    
    var selectedCategory: SidebarSelection
    @Binding var selectedNote: Note?
    /// Set to `.list` to move keyboard focus here; cleared once it has
    @Binding var focusRequest: MainPane?
    /// Left arrow: back to the project list
    var onMoveLeft: () -> Void = {}
    /// While the project list has the keyboard, the selected note is drawn muted, as the project is when the notes have it
    var sidebarHasFocus: Bool = false
    /// The Dashboard has no use for the list: it is squeezed to nothing and hidden, but stays in the window,
    /// so the window's layout does not change when a note is opened
    var isCollapsed: Bool = false
    
    @State private var searchText: String = ""
    @State private var sortOption: NoteSortOption = .dateUpdated
    @FocusState private var listFocused: Bool
    /// The cursor is in the note's text, so the selected row is drawn gray, like it is when the project list has the keyboard
    @State private var editorHasFocus = false
    @FocusState private var searchFocused: Bool
    
    public init(
        selectedCategory: SidebarSelection,
        selectedNote: Binding<Note?>,
        focusRequest: Binding<MainPane?> = .constant(nil),
        sidebarHasFocus: Bool = false,
        isCollapsed: Bool = false,
        onMoveLeft: @escaping () -> Void = {}
    ) {
        self.selectedCategory = selectedCategory
        self._selectedNote = selectedNote
        self._focusRequest = focusRequest
        self.sidebarHasFocus = sidebarHasFocus
        self.isCollapsed = isCollapsed
        self.onMoveLeft = onMoveLeft
    }
    
    private var isProject: Bool {
        if case .project = selectedCategory { return true }
        return false
    }

    public var filteredNotes: [Note] {
        // 1. Filter by category/project
        var result = storageManager.notes.filter(selectedCategory.contains)
        
        // 2. Filter by search text
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !query.isEmpty {
            result = result.filter { note in
                note.title.lowercased().contains(query) ||
                note.content.lowercased().contains(query) ||
                note.tags.contains { $0.lowercased().contains(query) } ||
                (note.targetName?.lowercased().contains(query) ?? false)
            }
        }
        
        // 3. Sort
        result.sort { n1, n2 in
            if n1.isPinned != n2.isPinned {
                return n1.isPinned && !n2.isPinned
            }
            switch sortOption {
            case .dateUpdated:
                return n1.updatedAt > n2.updatedAt
            case .dateCreated:
                return n1.createdAt > n2.createdAt
            case .title:
                return n1.displayTitle.localizedCaseInsensitiveCompare(n2.displayTitle) == .orderedAscending
            }
        }
        
        return result
    }
    
    public var body: some View {
        VStack(spacing: 0) {
            // Header / Search Bar
            VStack(spacing: 8) {
                HStack {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.wcagSecondaryText)
                        TextField("Search notes or #tags...", text: $searchText)
                            .onSubmit { openFirstMatch() }
                            .focused($searchFocused)
                            // Esc clears the search and goes back to the list; only the next Esc leaves the window
                            .onExitCommand { searchText = ""; searchFocused = false; listFocused = true }
                            .onChange(of: searchFocused) { _, focused in EscapeToClose.searchFieldHasFocus = focused }
                            .onKeyPress(.downArrow) {
                                // Back into the list: the dashboard row when there is one, else the first note
                                listFocused = true
                                if !selectedCategory.opensOnDashboard, selectedNote == nil { selectedNote = filteredNotes.first }
                                return .handled
                            }
                            .textFieldStyle(.plain)
                        if !searchText.isEmpty {
                            Button(action: { searchText = "" }) {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.wcagSecondaryText)
                            }
                            .buttonStyle(.plain)
                            .help("Clear Search")
                            .accessibilityLabel("Clear Search")
                        }
                    }
                    .padding(6)
                    .background(Color(NSColor.controlBackgroundColor))
                    .cornerRadius(8)
                    
                    Menu {
                        ForEach(NoteSortOption.allCases, id: \.self) { option in
                            Button(action: { sortOption = option }) {
                                HStack {
                                    Text(option.rawValue)
                                    if sortOption == option {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 13))
                            .foregroundColor(.wcagSecondaryText)
                    }
                    .menuStyle(.borderlessButton)
                    // The arrow icon says it is a menu; the extra chevron was drawn over it in a 24 pt frame
                    .menuIndicator(.hidden)
                    .frame(width: 24)
                    .help("Sort by")
                    .accessibilityLabel("Sort by")
                    
                    Button(action: { createNewNoteInCurrentCategory() }) {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(.wcagBlue)
                    }
                    .buttonStyle(.plain)
                    .help("New Note (⌘N)")
                    .accessibilityLabel("New Note")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: PaneHeader.height)
            
            if selectedCategory.opensOnDashboard {
                dashboardRow
            }
            
            Divider()
            
            // Notes List
            if filteredNotes.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "note.text")
                        .font(.system(size: 36))
                        .foregroundColor(.wcagSecondaryText.opacity(0.6))
                    Text(searchText.isEmpty ? "No notes yet" : "No notes found")
                        .font(.headline)
                        .foregroundColor(.wcagSecondaryText)
                    if searchText.isEmpty {
                        Button("Create Note") {
                            createNewNoteInCurrentCategory()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Selection is drawn by the rows themselves (not by List) so the colors stay WCAG compliant
                // whatever the system accent color or focus state is
                ScrollViewReader { proxy in
                    List {
                        ForEach(filteredNotes) { note in
                            let isSelected = note.id == selectedNote?.id
                            NoteCardRow(note: note, showDestination: selectedCategory == .all, showProject: !isProject, isSelected: isSelected, isDimmed: sidebarHasFocus || editorHasFocus,
                                        isHighlighted: note.id == highlight.noteID)
                                .id(note.id)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectedNote = note
                                    listFocused = true
                                }
                                // Not `.draggable`: on a List row next to the tap gesture it never started a drag
                                .onDrag { NSItemProvider(object: NoteDrag.payload(for: note) as NSString) }
                                .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
                                .listRowSeparator(.hidden)
                                .contextMenu {
                                    noteContextMenu(for: note)
                                }
                        }
                    }
                    .listStyle(.plain)
                    .focusable()
                    .focusEffectDisabled()
                    .focused($listFocused)
                    .onKeyPress(.downArrow) { moveSelection(by: 1, proxy: proxy); return .handled }
                    .onKeyPress(.upArrow) { moveSelection(by: -1, proxy: proxy); return .handled }
                    .onKeyPress(.leftArrow) { onMoveLeft(); return .handled }
                    .onChange(of: focusRequest) { _, request in
                        guard request == .list else { return }
                        listFocused = true
                        focusRequest = nil
                        // With no dashboard row to land on, the keyboard lands on the first note,
                        // unless a note of this list is already selected
                        if !selectedCategory.opensOnDashboard, !filteredNotes.contains(where: { $0.id == selectedNote?.id }),
                           let first = filteredNotes.first {
                            selectedNote = first
                            proxy.scrollTo(first.id)
                        }
                    }
                    // Return and the right arrow both go on into the note's text
                    .onKeyPress(keys: [.return, .rightArrow]) { _ in
                        guard let note = selectedNote else { return .ignored }
                        EditorFocus.request(noteID: note.id, terms: NoteSearch.terms(in: searchText))
                        return .handled
                    }
                }
            }
        }
        .frame(minWidth: isCollapsed ? 0 : 260, maxWidth: isCollapsed ? 0 : .infinity)
        .clipped()
        .opacity(isCollapsed ? 0 : 1)
        .allowsHitTesting(!isCollapsed)
        .accessibilityHidden(isCollapsed)
        .focusedSceneValue(\.newNoteAction, createNewNoteInCurrentCategory)
        .background(EditorFocusWatcher(hasFocus: $editorHasFocus))
    }
    
    /// Opens the project's or area's dashboard, which shows whenever no note is selected
    private var dashboardRow: some View {
        // Not drawn as selected while the cursor is in the search box, so it does not look like it has the focus
        let isSelected = selectedNote == nil && !searchFocused
        let isMuted = sidebarHasFocus || editorHasFocus
        return Button(action: { selectedNote = nil }) {
            Label(selectedCategory == .dashboard ? "Dashboard" : "\(selectedCategory.title) Dashboard", systemImage: "square.grid.2x2")
                .font(.callout.weight(.medium))
                .foregroundColor(isSelected && !isMuted ? .white : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isSelected ? (isMuted ? Color.gray.opacity(0.22) : Color.wcagBlue) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
        .help(selectedCategory == .dashboard ? "To-dos and dates from every note" : "To-dos and dates from the notes in \(selectedCategory.title)")
    }
    
    @ViewBuilder
    private func noteContextMenu(for note: Note) -> some View {
        Button(action: { storageManager.togglePin(note: note) }) {
            Label(note.isPinned ? "Unpin Note" : "Pin Note", systemImage: note.isPinned ? "pin.slash" : "pin")
        }
        
        Button(action: { FloatingNotePanel.present(note: note) }) {
            Label("Float Note", systemImage: "pip.enter")
        }
        
        Divider()
        
        Menu("Move to") {
            Button("Inbox") {
                storageManager.move(note: note, to: .inbox, targetName: nil)
            }
            
            if !storageManager.projects.isEmpty {
                Divider()
                Section("Projects") {
                    ForEach(storageManager.projects) { proj in
                        Button(proj.name) {
                            storageManager.move(note: note, to: .project, targetName: proj.name)
                        }
                    }
                }
            }
        }
        
        if let path = note.filePath {
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([path])
            }
        }
        
        Divider()
        
        Button(role: .destructive, action: {
            if selectedNote?.id == note.id {
                selectedNote = nil
            }
            storageManager.delete(note: note)
        }) {
            Label("Delete Note", systemImage: "trash")
        }
    }
    
    private func moveSelection(by step: Int, proxy: ScrollViewProxy) {
        let notes = filteredNotes
        guard !notes.isEmpty else { return }
        let current = notes.firstIndex { $0.id == selectedNote?.id } ?? (step > 0 || selectedCategory.opensOnDashboard ? -1 : notes.count)
        // Up from the first note goes to the dashboard row above the list, and up again to the search box
        if step < 0, current <= 0 {
            if selectedCategory.opensOnDashboard, selectedNote != nil {
                selectedNote = nil
            } else {
                searchFocused = true
            }
            return
        }
        let next = notes[min(max(current + step, 0), notes.count - 1)]
        selectedNote = next
        proxy.scrollTo(next.id)
    }
    
    /// Return in the search box opens the selected note if it matches, otherwise the first match
    private func openFirstMatch() {
        let matches = filteredNotes
        guard let note = matches.first(where: { $0.id == selectedNote?.id }) ?? matches.first else { return }
        selectedNote = note
        EditorFocus.request(noteID: note.id, terms: NoteSearch.terms(in: searchText))
    }
    
    /// The ✎ button and File ▸ New Note (⌘N) both come here, so a note starts in the open
    /// project, person or tag either way.
    private func createNewNoteInCurrentCategory() {
        let draft = NewNoteDraft(for: selectedCategory)
        let newNote = storageManager.createNote(
            title: "Untitled Note",
            content: draft.content,
            category: draft.category,
            targetName: draft.targetName,
            tags: Note.tags(in: draft.content)
        )
        selectedNote = newNote
        // The cursor goes into the note so typing can start at once, after any @person or #tag the draft begins with
        EditorFocus.request(noteID: newNote.id)
    }
}

public struct NoteCardRow: View {
    let note: Note
    let showDestination: Bool
    /// False under a project, where every note is in that project and naming it on each row only adds noise
    var showProject: Bool = true
    /// A selected row sits on `wcagSelection`, so every color in it switches to white
    var isSelected: Bool = false
    /// The selection is not where the keyboard is: drawn gray with the normal text colors
    var isDimmed: Bool = false
    /// Marks the note whose text the pointer is over in a dashboard's notes log
    var isHighlighted: Bool = false
    /// The pointer is over the row
    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
    private var onAccent: Bool { isSelected && !isDimmed }
    private var secondaryColor: Color { onAccent ? .white : .wcagSecondaryText }
    
    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if note.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 10))
                        .foregroundColor(onAccent ? .white : .wcagOrange)
                }
                
                Text(note.displayTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(onAccent ? .white : .primary)
                    .lineLimit(1)
                
                Spacer()
                
                Text(note.updatedAt.formatted(date: .numeric, time: .omitted))
                    .font(.system(size: 11))
                    .foregroundColor(secondaryColor)
            }
            
            if !note.previewExcerpt.isEmpty {
                Text(note.previewExcerpt)
                    .font(.system(size: 12))
                    .foregroundColor(secondaryColor)
                    .lineLimit(2)
            }
            
            HStack(spacing: 6) {
                if showDestination || (showProject && note.categoryType != .inbox) {
                    HStack(spacing: 3) {
                        Image(systemName: destinationIcon)
                        Text(note.destinationDisplay)
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(onAccent ? Color.black.opacity(0.22) : badgeColor.opacity(0.15))
                    .foregroundColor(onAccent ? .white : badgeColor)
                    .cornerRadius(4)
                }
                
                if let stats = note.checklistStats {
                    HStack(spacing: 2) {
                        Image(systemName: "checkmark.circle")
                        Text("\(stats.completed)/\(stats.total)")
                    }
                    .font(.system(size: 10))
                    .foregroundColor(onAccent ? .white : (stats.completed == stats.total ? .wcagGreen : .wcagSecondaryText))
                }
                
                Spacer()
                
                if let firstTag = note.tags.first {
                    Text("#\(firstTag)")
                        .font(.system(size: 10))
                        .foregroundColor(secondaryColor)
                }
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? (isDimmed ? Color.gray.opacity(0.22) : Color.wcagSelection)
                      : isHighlighted ? Color.wcagSelection.opacity(0.15)
                      : isHovering ? Color(nsColor: .quaternaryLabelColor).opacity(0.5) : Color.clear)
        )
        // The row is as tall as its text needs. Without this, a row whose text grew from one line to two (a log
        // note getting its second entry) kept its old height and the tag at its bottom was cut off.
        .fixedSize(horizontal: false, vertical: true)
        .id(layoutKey)
        .onHover { isHovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovering)
    }

    /// Changes whenever something that sets the row's height does, so the list measures it again
    private var layoutKey: String {
        "\(note.displayTitle)|\(note.previewExcerpt)|\(note.checklistStats != nil)|\(note.tags.first ?? "")|\(note.isPinned)"
    }
    
    private var destinationIcon: String {
        switch note.categoryType {
        case .inbox: return "tray.fill"
        case .project:
            return NoteStorageManager.shared.projects.first(where: { $0.name == note.targetName })?.iconName ?? "folder.fill"
        case .area: return "tray.fill"
        }
    }
    
    private var badgeColor: Color {
        switch note.categoryType {
        case .inbox: return .wcagOrange
        case .project: return .wcagPurple
        case .area: return .wcagOrange
        }
    }
}

/// Reports whether the cursor is in a note's text: the window's first responder is an editable text view that
/// is not the field editor of a search box. Watches the window, since the editor is a separate pane.
private struct EditorFocusWatcher: NSViewRepresentable {
    @Binding var hasFocus: Bool

    func makeNSView(context: Context) -> WatcherView { WatcherView() }

    func updateNSView(_ view: WatcherView, context: Context) {
        view.onChange = { focused in
            if hasFocus != focused { hasFocus = focused }
        }
    }

    final class WatcherView: NSView {
        var onChange: (Bool) -> Void = { _ in }
        private var observation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            observation = window?.observe(\.firstResponder, options: [.initial, .new]) { [weak self] window, _ in
                let responder = window.firstResponder as? NSTextView
                let inEditor = responder.map { $0.isEditable && !$0.isFieldEditor } ?? false
                DispatchQueue.main.async { self?.onChange(inEditor) }
            }
        }
    }
}
