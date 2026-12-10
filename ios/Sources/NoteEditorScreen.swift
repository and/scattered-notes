import SwiftUI

/// Plain Markdown editing of one note. Changes are saved a moment after typing stops and when leaving.
/// With no `noteID` it writes a new note, which is only created once something is typed.
struct NoteEditorScreen: View {
    @ObservedObject private var storage = NoteStorageManager.shared
    @Environment(\.dismiss) private var dismiss
    let noteID: Note.ID?
    /// The folder, person or tag a new note is started from, which decides where it is filed
    var startsIn: NoteBrowse.Place?

    @State private var title = ""
    @State private var content = ""
    @State private var loaded = false
    /// The title and text last loaded from or saved to the note. While the fields still match them,
    /// nothing was typed since, so nothing is saved and a newer version from another device shows
    @State private var syncedTitle = ""
    @State private var syncedContent = ""
    /// The note as it was stored when the fields were last loaded from it or saved to it. When the stored
    /// note differs from this, it was changed on another device or in another app.
    @State private var storedTitle = ""
    @State private var storedContent = ""
    /// A version saved elsewhere came in while something typed here was not saved yet. Nothing is saved
    /// until the person picks one, so neither is overwritten unseen.
    @State private var newerVersionWaiting = false
    /// The note made from what was typed, when this screen started without one
    @State private var createdID: Note.ID?
    @State private var confirmingDelete = false
    @State private var namingProject = false
    @State private var newProjectName = ""
    @FocusState private var editorFocused: Bool

    private var note: Note? { (noteID ?? createdID).flatMap { id in storage.notes.first { $0.id == id } } }
    private var isNew: Bool { noteID == nil && createdID == nil }
    private var isEdited: Bool { title != syncedTitle || content != syncedContent }

    var body: some View {
        // One editor for a new note and an existing one, so the keyboard stays up when typing
        // creates the note
        if isNew || note != nil {
            fields
                .navigationTitle(note.map { $0.targetName ?? $0.categoryType.displayName } ?? "New Note")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        AddPictureMenu { links in content = Attachments.appending(links, to: content) }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        if let note {
                            Menu {
                                Button {
                                    storage.togglePin(note: note)
                                } label: {
                                    Label(note.isPinned ? "Unpin" : "Pin", systemImage: note.isPinned ? "pin.slash" : "pin")
                                }
                                Menu {
                                    Button { move(to: .inbox, nil) } label: { Label("Inbox", systemImage: "tray") }
                                        .disabled(note.categoryType == .inbox)
                                    ForEach(storage.projects) { project in
                                        Button { move(to: .project, project.name) } label: {
                                            Label(project.name, systemImage: project.iconName)
                                        }
                                        .disabled(note.categoryType == .project && note.targetName?.caseInsensitiveCompare(project.name) == .orderedSame)
                                    }
                                    Divider()
                                    Button { newProjectName = ""; namingProject = true } label: {
                                        Label("New Project…", systemImage: "folder.badge.plus")
                                    }
                                } label: {
                                    Label("Move to", systemImage: "folder")
                                }
                                Button(role: .destructive) { confirmingDelete = true } label: {
                                    Label("Delete Note", systemImage: "trash")
                                }
                            } label: {
                                Label("More", systemImage: "ellipsis.circle")
                            }
                        }
                    }
                }
                .confirmationDialog("Delete this note?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) {
                        if let note { storage.delete(note: note) }
                        dismiss()
                    }
                }
                .alert("New Project", isPresented: $namingProject) {
                    TextField("Name", text: $newProjectName)
                    Button("Create and Move") {
                        if let made = storage.createProject(name: newProjectName) { move(to: .project, made) }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("The note moves into the new project.")
                }
                .onAppear {
                    guard !loaded else { return }
                    if let note { load(note) } else if let starter = startsIn?.starterText { content = starter }
                    loaded = true
                    if isNew || content.isEmpty { editorFocused = true }
                }
                .onChange(of: [note?.title, note?.content]) { _, _ in
                    // A version saved on another device shows unless something was typed here
                    // Date markers the app wrote into the text being typed are not worth moving the cursor for
                    guard let note else { return }
                    if !isEdited {
                        if note.title != title || !AgendaExtractor.sameIgnoringMarkers(note.content, content) {
                            load(note)
                        } else {
                            storedTitle = note.title
                            storedContent = note.content
                        }
                    } else if note.title != storedTitle || note.content != storedContent {
                        newerVersionWaiting = true
                    }
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if newerVersionWaiting { newerVersionBar }
                }
                .task(id: [title, content]) {
                    try? await Task.sleep(for: .milliseconds(800))
                    guard !Task.isCancelled else { return }
                    save(leaving: false)
                }
                .onDisappear { save(leaving: true) }
        } else {
            ContentUnavailableView("Note not found", systemImage: "questionmark.folder",
                                   description: Text("It may have been deleted on another device."))
        }
    }

    /// Files the note in the Inbox or a project. What was typed is saved first, so the move takes it along.
    private func move(to category: CategoryType, _ project: String?) {
        save(leaving: false)
        guard let note else { return }
        storage.move(note: note, to: category, targetName: project)
    }

    private var fields: some View {
        VStack(spacing: 0) {
            TextField("Title", text: $title)
                .font(.title2.weight(.semibold))
                .padding(.horizontal)
                .padding(.top, 8)
            if LogLines.isLog(title: title, content: content) {
                // A note that starts with "Log -" is a log book: each line starts with its time
                LogTextEditor(text: $content, focused: $editorFocused)
                    .padding(.horizontal, 4)
            } else {
                TextEditor(text: $content)
                    .font(.body)
                    .padding(.horizontal, 12)
                    .focused($editorFocused)
            }
            let links = Attachments.links(in: content)
            if !links.isEmpty {
                Divider()
                AttachmentRow(links: links, noteFolder: note?.filePath?.deletingLastPathComponent()) { link in
                    content = Attachments.removing(link, from: content)
                }
            }
        }
    }

    private func load(_ note: Note) {
        title = note.title
        content = note.content
        syncedTitle = note.title
        syncedContent = note.content
        storedTitle = note.title
        storedContent = note.content
    }

    private var newerVersionBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("This note changed on another device while you were typing.", systemImage: "arrow.triangle.2.circlepath")
                .font(.footnote)
            HStack {
                Button("Show Newer") {
                    newerVersionWaiting = false
                    if let note { load(note) }
                }
                .accessibilityHint("What you typed here is dropped")
                Spacer()
                Button("Keep Mine") {
                    newerVersionWaiting = false
                    // Take the newer version as the base, so the save replaces it with the typing here
                    if let note {
                        storedTitle = note.title
                        storedContent = note.content
                    }
                    save(leaving: false)
                }
                .accessibilityHint("Saves what you typed here over the newer version")
            }
            .font(.footnote.weight(.semibold))
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.15))
        .accessibilityIdentifier("newerVersionBar")
    }

    /// Leaving a note whose newer version is still waiting: the newer version stays in the note, and what
    /// was typed here is saved beside it as a copy in the same place, so nothing is lost
    private func keepTypingAsCopy(of note: Note) {
        newerVersionWaiting = false
        let base = title.isEmpty ? Note(title: "", content: content, createdAt: Date(), updatedAt: Date()).displayTitle : title
        storage.createNote(title: base + " (conflicting copy)", content: content,
                           category: note.categoryType, targetName: note.targetName, tags: Note.tags(in: content))
        syncedTitle = title
        syncedContent = content
    }

    /// Saves what was typed. Nothing is written when nothing was typed, so leaving a note never
    /// puts back an older version over one saved on another device. A note emptied here is
    /// removed when leaving it rather than kept as a blank file.
    private func save(leaving: Bool) {
        guard loaded else { return }
        // The mark a note under a person or tag begins with is not something typed
        let starter = startsIn?.starterText?.trimmingCharacters(in: .whitespaces)
        let typed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let isBlank = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (typed.isEmpty || typed == starter)
        if isNew {
            guard !isBlank else { return }
            let destination = startsIn?.destination
            let made = storage.createNote(title: title, content: content, category: destination?.category ?? .inbox,
                                          targetName: destination?.targetName, tags: Note.tags(in: content))
            // A note that could not be written stays a new note, so the next save makes it again
            guard storage.isStored(made) else {
                if leaving { storage.keepUnsaved(title: title, content: content, noteID: made.id) }
                return
            }
            createdID = made.id
            syncedTitle = title
            syncedContent = content
            storedTitle = made.title
            storedContent = made.content
            return
        }
        guard var updated = note else { return }
        if isBlank {
            if leaving { storage.delete(note: updated) }
            return
        }
        guard isEdited else { return }
        // Read a version saved elsewhere that has not been brought in yet, so it is not saved over
        if !newerVersionWaiting { storage.reloadIfChanged(noteID: updated.id) }
        guard let current = note else { return }
        if newerVersionWaiting || current.title != storedTitle || current.content != storedContent {
            if leaving { keepTypingAsCopy(of: current) } else { newerVersionWaiting = true }
            return
        }
        updated = current
        updated.title = title
        updated.content = content
        updated.tags = current.tags(afterEditingTo: content)
        switch storage.save(note: updated) {
        case .changedElsewhere:
            if leaving, let newer = note { keepTypingAsCopy(of: newer) } else { newerVersionWaiting = true }
            return
        case .failed:
            // The text stays typed-and-not-saved, so the next change tries again; leaving keeps it in a file
            if leaving { storage.keepUnsaved(title: title, content: content, noteID: updated.id) }
            return
        case .saved, .unchanged:
            break
        }
        syncedTitle = title
        syncedContent = content
        if let saved = note {
            storedTitle = saved.title
            storedContent = saved.content
        }
    }
}
