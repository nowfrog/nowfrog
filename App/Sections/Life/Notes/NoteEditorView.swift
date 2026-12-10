import SwiftUI
import PhotosUI
import QuickLook
import UniformTypeIdentifiers
import NowfrogCore

/// One note: the rich-text editor, behind Face ID when the note is locked. A new note (no file yet) is written on its
/// first character and dropped if it is left empty.
struct NoteEditorView: View {
    let noteID: UUID
    /// For a new note: the folder it goes in.
    var folder: String?
    var isNew = false

    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var document: NoteDocument?
    @State private var controller = NoteEditorController()
    @State private var pending: NoteDocument?
    @State private var saveTask: Task<Void, Never>?
    @State private var showPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showCamera = false
    @State private var showFiles = false
    @State private var showMove = false
    @State private var preview: URL?
    @State private var asking = false

    private var model: NotesModel { env.notes }
    private var note: Note? { model.note(noteID) }
    private var isLockedAway: Bool { (note?.locked ?? false) && !model.lockedNotesOpen }
    private var isDeleted: Bool { note?.deletedAt != nil }

    var body: some View {
        Group {
            if isLockedAway {
                lockedView
            } else if let document {
                NoteTextView(initial: document, controller: controller,
                             attachmentURL: { model.attachmentURL(noteID, $0) },
                             onChange: changed, onOpenAttachment: open, onPasteImage: { img in Task { await addImage(img) } },
                             startEditing: isNew)
                    .ignoresSafeArea(.container, edges: .bottom)
                    .disabled(isDeleted)
            } else {
                ProgressView()
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .task(id: isLockedAway) { await load() }
        .onDisappear { close() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { flush() }
            if phase == .background { model.relock() }
        }
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 10, matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task { for item in items { if let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) { await addImage(img) } } }
        }
        .fullScreenCover(isPresented: $showCamera) {
            BookCameraPicker { image in
                showCamera = false
                if let image { Task { await addImage(image) } }
            }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { for url in urls { await addFile(url) } }
        }
        .quickLookPreview($preview)
        .sheet(isPresented: $showMove) {
            if let note { NoteMoveSheet(note: note) }
        }
    }

    // MARK: Locked

    private var lockedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("This note is locked.").font(.title3.bold())
            Button("View Note") { Task { await unlock() } }
                .buttonStyle(.glassProminent)
                .disabled(asking)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { if scenePhase == .active { await unlock() } }
    }

    private func unlock() async {
        guard !asking else { return }
        asking = true
        _ = await model.unlockLockedNotes()
        asking = false
    }

    // MARK: Loading and saving

    private func load() async {
        guard !isLockedAway, document == nil else { return }
        document = await model.document(noteID) ?? NoteDocument()
    }

    private func changed(_ doc: NoteDocument) {
        pending = doc
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            flush()
        }
    }

    private func flush() {
        guard let doc = pending, !isDeleted else { return }
        pending = nil
        let id = noteID
        let folder = self.folder
        let model = self.model
        Task { await model.save(id, document: doc, folder: folder) }
    }

    private func close() {
        saveTask?.cancel()
        let doc = pending
        pending = nil
        let id = noteID
        let folder = self.folder
        let model = self.model
        Task {
            if let doc { await model.save(id, document: doc, folder: folder) }
            await model.editorClosed(id)
        }
    }

    // MARK: Attachments

    private func addImage(_ image: UIImage) async {
        let scaled = Self.downscaled(image, max: 2048)
        guard let data = scaled.jpegData(compressionQuality: 0.85) else { return }
        // The file goes in first; inserting it changes the text, which saves (and creates) the note.
        guard let name = await model.addAttachment(noteID, data: data, name: "Image.jpg") else { return }
        controller.insertAttachment(name, image: true)
    }

    private func addFile(_ url: URL) async {
        guard let name = await model.addAttachment(noteID, copying: url) else { return }
        let isImage = UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .image) ?? false
        controller.insertAttachment(name, image: isImage)
    }

    private func open(_ name: String) {
        preview = model.attachmentURL(noteID, name)
    }

    static func downscaled(_ image: UIImage, max side: CGFloat) -> UIImage {
        let big = Swift.max(image.size.width, image.size.height)
        guard big > side else { return image }
        let s = side / big
        let size = CGSize(width: image.size.width * s, height: image.size.height * s)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if !isLockedAway, document != nil, !isDeleted {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if controller.isEditing {
                    Button("Done") { controller.endEditing() }
                }
                moreMenu
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button { controller.toggleChecklist() } label: {
                    Image(systemName: controller.currentKind == .checklist ? "checklist.checked" : "checklist")
                }
                .accessibilityLabel("Checklist")
                Spacer()
                formatMenu
                Spacer()
                attachMenu
                Spacer()
                Button { controller.beginEditing() } label: { Image(systemName: "square.and.pencil") }
                    .accessibilityLabel("Edit")
            }
        } else if isDeleted, let note {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Recover") { model.restore(note) }
            }
        }
    }

    private var formatMenu: some View {
        Menu {
            Section {
                Button { controller.toggle(.bold) } label: { Label("Bold", systemImage: controller.bold ? "checkmark" : "bold") }
                Button { controller.toggle(.italic) } label: { Label("Italic", systemImage: controller.italic ? "checkmark" : "italic") }
                Button { controller.toggle(.underline) } label: { Label("Underline", systemImage: controller.underline ? "checkmark" : "underline") }
                Button { controller.toggle(.strike) } label: { Label("Strikethrough", systemImage: controller.strike ? "checkmark" : "strikethrough") }
            }
            Section {
                ForEach(Self.paragraphKinds) { o in
                    Button { controller.setKind(o.kind) } label: {
                        Label(o.label, systemImage: controller.currentKind == o.kind ? "checkmark" : o.symbol)
                    }
                }
            }
            Section {
                Button { controller.indent(1) } label: { Label("Indent", systemImage: "increase.indent") }
                Button { controller.indent(-1) } label: { Label("Outdent", systemImage: "decrease.indent") }
            }
        } label: {
            Image(systemName: "textformat")
        }
        .accessibilityLabel("Format")
    }

    struct ParagraphOption: Identifiable {
        let kind: NoteBlockKind
        let label: String
        let symbol: String
        var id: String { kind.rawValue }
    }

    static let paragraphKinds: [ParagraphOption] = [
        ParagraphOption(kind: .title, label: "Title", symbol: "textformat.size.larger"),
        ParagraphOption(kind: .heading, label: "Heading", symbol: "textformat.size"),
        ParagraphOption(kind: .subheading, label: "Subheading", symbol: "textformat.size.smaller"),
        ParagraphOption(kind: .body, label: "Body", symbol: "text.alignleft"),
        ParagraphOption(kind: .monospaced, label: "Monospaced", symbol: "chevron.left.forwardslash.chevron.right"),
        ParagraphOption(kind: .bulleted, label: "Bulleted List", symbol: "list.bullet"),
        ParagraphOption(kind: .numbered, label: "Numbered List", symbol: "list.number"),
        ParagraphOption(kind: .checklist, label: "Checklist", symbol: "checklist"),
        ParagraphOption(kind: .quote, label: "Block Quote", symbol: "text.quote"),
    ]

    private var attachMenu: some View {
        Menu {
            Button { showPhotos = true } label: { Label("Choose Photo", systemImage: "photo.on.rectangle") }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { showCamera = true } label: { Label("Take Photo", systemImage: "camera") }
            }
            Button { showFiles = true } label: { Label("Attach File", systemImage: "paperclip") }
        } label: {
            Image(systemName: "paperclip")
        }
        .accessibilityLabel("Attach")
    }

    private var moreMenu: some View {
        Menu {
            if let note {
                Button { model.setPinned(note, !note.pinned) } label: {
                    Label(note.pinned ? "Unpin Note" : "Pin Note", systemImage: note.pinned ? "pin.slash" : "pin")
                }
                Button { Task { await model.setLocked(note, !note.locked) } } label: {
                    Label(note.locked ? "Remove Lock" : "Lock Note", systemImage: note.locked ? "lock.open" : "lock")
                }
                Button { showMove = true } label: { Label("Move Note", systemImage: "folder") }
                Menu {
                    Button("Share as Text", systemImage: "doc.plaintext") { share(.text) }
                    Button("Share as PDF", systemImage: "doc.richtext") { share(.pdf) }
                    Button("Share Markdown File", systemImage: "doc.text") { share(.markdown) }
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                Button(role: .destructive) {
                    model.delete(note)
                    dismiss()
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }

    private func share(_ kind: NoteExport.Kind) {
        flush()
        guard let note else { return }
        let doc = controller.coordinator?.document ?? document ?? NoteDocument()
        let id = noteID
        let model = self.model
        Task {
            let file = await model.fileURL(id)
            NoteExport.share(kind, note: note, document: doc,
                             format: NoteTextFormat(attachmentURL: { model.attachmentURL(id, $0) }), markdownFile: file)
        }
    }
}

/// Choose the folder a note goes to.
struct NoteMoveSheet: View {
    let note: Note
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                row(nil, "Notes")
                ForEach(env.notes.snapshot.folders, id: \.self) { row($0, $0) }
            }
            .navigationTitle("Move to Folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ folder: String?, _ title: String) -> some View {
        Button {
            env.notes.move(note, to: folder)
            dismiss()
        } label: {
            HStack {
                Label(title, systemImage: "folder")
                Spacer()
                if note.folder == folder { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
        }
        .foregroundStyle(.primary)
    }
}
