import SwiftUI

public struct MarkdownRendererView: View {
    @Binding var content: String
    /// Follows the text size chosen for notes (View ▸ Make Text Bigger); 14 pt is the size this view was drawn for
    @ObservedObject private var settings = AppSettings.shared
    private func size(_ base: CGFloat) -> CGFloat { base * CGFloat(settings.editorFontSize) / 14 }
    var onToggleChecklist: ((Int) -> Void)?
    /// The notes folder, which picture links are read from (see `Attachments`)
    var attachmentRoot: URL?
    /// The note's own folder, where a link is also looked for
    var noteFolder: URL?
    
    public init(content: Binding<String>, attachmentRoot: URL? = nil, noteFolder: URL? = nil,
                onToggleChecklist: ((Int) -> Void)? = nil) {
        self._content = content
        self.attachmentRoot = attachmentRoot
        self.noteFolder = noteFolder
        self.onToggleChecklist = onToggleChecklist
    }
    
    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                let lines = content.components(separatedBy: .newlines)
                ForEach(0..<lines.count, id: \.self) { index in
                    renderLine(lines[index], lineIndex: index)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    
    @ViewBuilder
    private func renderLine(_ line: String, lineIndex: Int) -> some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        
        if let root = attachmentRoot, let link = Attachments.link(onlyIn: trimmed),
           let url = Attachments.fileURL(for: link.path, root: root, noteFolder: noteFolder) {
            AttachmentImageView(url: url)
                .frame(maxWidth: 560, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
                .onTapGesture { NSWorkspace.shared.open(url) }
                .help("Click to open \(url.lastPathComponent)")
        } else if trimmed.hasPrefix("# ") {
            Text(trimmed.dropFirst(2))
                .font(.system(size: size(24), weight: .bold))
                .padding(.top, 8)
        } else if trimmed.hasPrefix("## ") {
            Text(trimmed.dropFirst(3))
                .font(.system(size: size(20), weight: .bold))
                .padding(.top, 6)
        } else if trimmed.hasPrefix("### ") {
            Text(trimmed.dropFirst(4))
                .font(.system(size: size(16), weight: .semibold))
                .padding(.top, 4)
        } else if isChecklist(trimmed) {
            renderChecklistLine(line, lineIndex: lineIndex)
        } else if trimmed.hasPrefix("> ") {
            HStack(spacing: 8) {
                Rectangle()
                    .fill(Color.wcagBlue)
                    .frame(width: 4)
                Text(trimmed.dropFirst(2))
                    .italic()
                    .foregroundColor(.wcagSecondaryText)
            }
            .padding(.vertical, 2)
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            HStack(alignment: .top, spacing: 6) {
                Text("•")
                    .font(.system(size: size(13)))
                    .foregroundColor(.wcagBlue)
                Text(trimmed.dropFirst(2))
                    .font(.system(size: size(13)))
            }
        } else if trimmed.hasPrefix("```") {
            Text(trimmed)
                .font(.system(size: size(10), design: .monospaced))
                .foregroundColor(.wcagSecondaryText)
        } else if !trimmed.isEmpty {
            // Standard line with inline markdown formatting support
            Text(parseInlineMarkdown(trimmed))
                .font(.system(size: size(14)))
                .lineSpacing(4)
        } else {
            Spacer().frame(height: 6)
        }
    }
    
    private func isChecklist(_ line: String) -> Bool {
        return line.hasPrefix("- [ ]") || line.hasPrefix("- [x]") || line.hasPrefix("- [X]") ||
               line.hasPrefix("* [ ]") || line.hasPrefix("* [x]") || line.hasPrefix("* [X]")
    }
    
    @ViewBuilder
    private func renderChecklistLine(_ line: String, lineIndex: Int) -> some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let isChecked = trimmed.hasPrefix("- [x]") || trimmed.hasPrefix("- [X]") ||
                        trimmed.hasPrefix("* [x]") || trimmed.hasPrefix("* [X]")
        let textIndex = trimmed.index(trimmed.startIndex, offsetBy: 5)
        let taskText = String(trimmed[textIndex...]).trimmingCharacters(in: .whitespaces)
        
        HStack(spacing: 8) {
            Button(action: {
                toggleLineCheck(lineIndex: lineIndex)
            }) {
                Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                    .foregroundColor(isChecked ? .wcagBlue : .wcagSecondaryText)
                    .font(.system(size: size(15)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isChecked ? "Mark \(taskText) as not done" : "Mark \(taskText) as done")
            
            Text(parseInlineMarkdown(taskText))
                .font(.system(size: size(14)))
                .strikethrough(isChecked, color: .wcagSecondaryText)
                .foregroundColor(isChecked ? .wcagSecondaryText : .primary)
        }
        .padding(.vertical, 1)
    }
    
    private func toggleLineCheck(lineIndex: Int) {
        content = Note.togglingChecklistLine(lineIndex, in: content)
        onToggleChecklist?(lineIndex)
    }
    
    private func parseInlineMarkdown(_ string: String) -> AttributedString {
        if let attr = try? AttributedString(markdown: string) {
            return attr
        }
        return AttributedString(string)
    }
}
