import Foundation
import CryptoKit

/// Checkpoints keep current text plus a compact conflict token, never a second
/// full copy of the original on every keystroke. Legacy checkpoints still decode.
struct MarkdownDraft: Codable {
    var text: String
    var originalHash: Data
    var hasOriginalBOM: Bool
    var url: URL?
    var bookmark: Data?
    var isNew: Bool

    static func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
    init(text: String, original: Data, url: URL?, bookmark: Data?, isNew: Bool) {
        self.text = text
        originalHash = Self.digest(original)
        hasOriginalBOM = original.starts(with: [0xef, 0xbb, 0xbf])
        self.url = url; self.bookmark = bookmark; self.isNew = isNew
    }
    private enum CodingKeys: String, CodingKey { case text, originalHash, hasOriginalBOM, original, url, bookmark, isNew }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        text = try values.decode(String.self, forKey: .text)
        url = try values.decodeIfPresent(URL.self, forKey: .url)
        bookmark = try values.decodeIfPresent(Data.self, forKey: .bookmark)
        isNew = try values.decode(Bool.self, forKey: .isNew)
        if let hash = try values.decodeIfPresent(Data.self, forKey: .originalHash) {
            guard hash.count == 32 else { throw DecodingError.dataCorruptedError(forKey: .originalHash, in: values, debugDescription: "Invalid original-document fingerprint") }
            originalHash = hash
            hasOriginalBOM = try values.decode(Bool.self, forKey: .hasOriginalBOM)
        } else {
            let original = try values.decode(Data.self, forKey: .original)
            originalHash = Self.digest(original)
            hasOriginalBOM = original.starts(with: [0xef, 0xbb, 0xbf])
        }
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(text, forKey: .text)
        try values.encode(originalHash, forKey: .originalHash)
        try values.encode(hasOriginalBOM, forKey: .hasOriginalBOM)
        try values.encodeIfPresent(url, forKey: .url)
        try values.encodeIfPresent(bookmark, forKey: .bookmark)
        try values.encode(isNew, forKey: .isNew)
    }
}

final class MarkdownSession {
    static let maximumBytes = 5_000_000
    let draftURL: URL
    private(set) var draft: MarkdownDraft
    private var activeURL: URL?
    var text: String { draft.text }
    var url: URL? { draft.url }
    var documentData: Data {
        let bytes = Data(draft.text.utf8)
        let bom = Data([0xef, 0xbb, 0xbf])
        // String(data:encoding:) consumes the original signature. A leading
        // U+FEFF still present in text is document content and must survive too.
        // New leading FEFF content also needs a separate encoding signature,
        // otherwise a future UTF-8 decode would consume that content character.
        return signatureByteCount(for: draft.text) == 3 ? bom + bytes : bytes
    }
    var isDirty: Bool { draft.isNew ? !draft.text.isEmpty : MarkdownDraft.digest(documentData) != draft.originalHash }
    private func signatureByteCount(for text: String) -> Int {
        let signature: [UInt8] = [0xef, 0xbb, 0xbf]
        return draft.hasOriginalBOM || text.utf8.starts(with: signature) ? 3 : 0
    }

    init(draftURL: URL) throws {
        self.draftURL = draftURL
        if FileManager.default.fileExists(atPath: draftURL.path) {
            // Corrupt drafts must never be silently overwritten.
            draft = try JSONDecoder().decode(MarkdownDraft.self, from: Data(contentsOf: draftURL))
        } else {
            draft = MarkdownDraft(text: "", original: Data(), url: nil, bookmark: nil, isNew: false)
        }
    }
    private init(draftURL: URL, initial: MarkdownDraft) {
        self.draftURL = draftURL
        self.draft = initial
    }
    static func preserveDamagedDraft(at url: URL, archiveDirectory: URL) throws -> (session: MarkdownSession, archiveURL: URL) {
        try FileManager.default.createDirectory(at: archiveDirectory, withIntermediateDirectories: true)
        let archive = archiveDirectory.appendingPathComponent("Damaged draft " + UUID().uuidString + ".json")
        try FileManager.default.copyItem(at: url, to: archive)
        guard try Data(contentsOf: archive) == Data(contentsOf: url) else { throw problem("The damaged draft could not be preserved. Editing stays disabled.") }
        let empty = MarkdownDraft(text: "", original: Data(), url: nil, bookmark: nil, isNew: false)
        let session = MarkdownSession(draftURL: url, initial: empty)
        // Only replace the checkpoint after an exact independent archive exists.
        try session.persist(empty)
        return (session, archive)
    }
    static func problem(_ message: String) -> NSError {
        NSError(domain: "Clearleaf.Editing", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private func persist(_ next: MarkdownDraft) throws {
        try FileManager.default.createDirectory(at: draftURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: draftURL, options: .atomic)
        draft = next
    }
    func open(text: String, bytes: Data, url: URL, bookmark: Data?) throws {
        try persist(MarkdownDraft(text: text, original: bytes, url: url, bookmark: bookmark, isNew: false))
        activeURL = url
    }
    func newDocument() throws {
        try persist(MarkdownDraft(text: "", original: Data(), url: nil, bookmark: nil, isNew: true))
        activeURL = nil
    }
    func update(_ text: String) throws {
        let signatureBytes = signatureByteCount(for: text)
        guard text.utf8.count + signatureBytes <= Self.maximumBytes else { throw Self.problem("Markdown files must stay smaller than 5 MB.") }
        var next = draft
        next.text = text
        try persist(next)
    }
    func resolvedURL() throws -> URL? {
        // A file URL selected in this process is authoritative. Re-resolving an
        // inode-based bookmark after atomic replacement can return a stale path.
        if let url = activeURL { return url }
        if let data = draft.bookmark {
            var stale = false
            let url = try URL(resolvingBookmarkData: data, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
            if stale {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let bookmark = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
                    var refreshed = draft
                    refreshed.url = url
                    refreshed.bookmark = bookmark
                    try? persist(refreshed)
                }
            }
            activeURL = url
            return url
        }
        return draft.url
    }
    func save() throws {
        guard let url = try resolvedURL() else { throw Self.problem("Choose Save Copy to save this new document in Files.") }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            result = Result {
                let values = try target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else { throw Self.problem("The original file is unavailable. Use Save Copy to keep your draft.") }
                guard (values.fileSize ?? Self.maximumBytes + 1) <= Self.maximumBytes else { throw Self.problem("This file changed outside Clearleaf. Your draft is safe. Use Save Copy to keep both versions.") }
                guard try MarkdownDraft.digest(Data(contentsOf: target)) == self.draft.originalHash else {
                    throw Self.problem("This file changed outside Clearleaf. Your draft is safe. Use Save Copy to keep both versions, then reopen the original.")
                }
                if self.isDirty { try self.documentData.write(to: target, options: .atomic) }
            }
        }
        if let error = coordinationError { throw error }
        guard let result = result else { throw Self.problem("The file provider could not save. Your draft is safe.") }
        try result.get()
        var saved = draft
        let bytes = documentData
        saved.originalHash = MarkdownDraft.digest(bytes)
        saved.hasOriginalBOM = bytes.starts(with: [0xef, 0xbb, 0xbf])
        saved.url = url
        saved.bookmark = (try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)) ?? draft.bookmark
        saved.isNew = false
        // If checkpointing fails after the file write, retain the old checkpoint;
        // a later attempt detects the changed file instead of overwriting it.
        try persist(saved)
    }
}

#if canImport(UIKit)
import UIKit
import UniformTypeIdentifiers

extension ReaderController {
    func configureEditing() {
        editor.delegate = self
        editor.autocorrectionType = .no
        editor.smartQuotesType = .no
        editor.smartDashesType = .no
        editor.smartInsertDeleteType = .no
        editor.alwaysBounceVertical = true
        editor.accessibilityIdentifier = "markdownEditor"
        editor.accessibilityLabel = "Markdown source"
        editor.textContainerInset = UIEdgeInsets(top: 24, left: 18, bottom: 24, right: 18)
        editor.translatesAutoresizingMaskIntoConstraints = false
        editor.isHidden = true
        view.addSubview(editor)
        NSLayoutConstraint.activate([
            editor.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            editor.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            editor.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            editor.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        ])
        editItem = UIBarButtonItem(title: "Edit", style: .plain, target: self, action: #selector(toggleEditor))
        editItem.accessibilityIdentifier = "toggleMarkdownEditor"
        documentItem = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), style: .plain, target: nil, action: nil)
        documentItem.accessibilityLabel = "Document actions"
        documentItem.accessibilityIdentifier = "documentActions"
        navigationItem.rightBarButtonItems = [documentItem, editItem] + (navigationItem.rightBarButtonItems ?? [])
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        do {
            editingSession = try MarkdownSession(draftURL: directory.appendingPathComponent("Markdown/draft.json"))
            if let session = editingSession, session.isDirty {
                source = session.text
                currentURL = try? session.resolvedURL()
                if currentURL != nil, let bookmark = session.draft.bookmark { UserDefaults.standard.set(bookmark, forKey: "lastDocument") }
                editor.text = source
                setEditorVisible(true)
            }
        } catch {
            editItem.isEnabled = false
            // Reading remains available. Never overwrite a checkpoint we cannot decode.
            let draftURL = directory.appendingPathComponent("Markdown/draft.json")
            DispatchQueue.main.async { self.offerDamagedDraftRecovery(at: draftURL, error: error) }
        }
        refreshDocumentActions()
        applyEditorTheme()
    }
    func offerDamagedDraftRecovery(at url: URL, error: Error) {
        let alert = UIAlertController(title: "Saved draft needs attention", message: "Editing is disabled to protect this draft. You can keep reading, or preserve an exact copy in Clearleaf’s Recovered Drafts folder in Files and start fresh. " + error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Keep Reading", style: .cancel))
        alert.addAction(UIAlertAction(title: "Keep Damaged Draft and Start Fresh", style: .default) { [weak self, weak alert] _ in
            guard let self = self else { return }
            alert?.dismiss(animated: false)
            do {
                let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                let result = try MarkdownSession.preserveDamagedDraft(at: url, archiveDirectory: documents.appendingPathComponent("Recovered Drafts"))
                self.editingSession = result.session
                self.editItem.isEnabled = true
                self.newMarkdown()
            } catch { self.showError("The damaged draft is still preserved. Editing stays disabled. " + error.localizedDescription) }
        })
        present(alert, animated: true)
    }
    func refreshDocumentActions() {
        let available = editingSession != nil
        let dirty = editingSession?.isDirty == true
        let isNew = editingSession?.draft.isNew == true
        documentItem.menu = UIMenu(children: [
            UIAction(title: "New Markdown", image: UIImage(systemName: "square.and.pencil"), attributes: available ? [] : .disabled) { [weak self] _ in self?.newMarkdown() },
            UIAction(title: "Save", image: UIImage(systemName: "square.and.arrow.down"), attributes: available && (dirty || isNew) ? [] : .disabled) { [weak self] _ in self?.saveMarkdown() },
            UIAction(title: "Save Copy…", image: UIImage(systemName: "doc.on.doc"), attributes: available && (currentURL != nil || dirty || isNew) ? [] : .disabled) { [weak self] _ in self?.exportMarkdown(adopt: false) }
        ])
        let name = currentURL?.lastPathComponent ?? (isNew || dirty ? "Untitled.md" : "Clearleaf")
        title = name + (dirty ? " •" : "")
        navigationItem.prompt = showingEditor || dirty ? name + " • " + (dirty ? "Draft on this device" : (isNew ? "New document" : "Saved")) : nil
        editItem.accessibilityValue = dirty ? "Unsaved changes; draft kept on this device" : (isNew ? "New document; not saved to a file" : "Saved")
    }
    func guardBeforeReplacing(_ action: @escaping () -> Void) {
        guard editingSession?.isDirty == true else { action(); return }
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: "Unsaved Markdown", message: "Your draft is kept on this device. Save it from Document actions before opening another document, or discard it to continue.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Keep Editing", style: .cancel))
        alert.addAction(UIAlertAction(title: "Discard Changes", style: .destructive) { _ in action() })
        present(alert, animated: true)
    }
    func newMarkdown() {
        guard !exporting, editingSession != nil else { return }
        guardBeforeReplacing { [weak self] in
            guard let self = self else { return }
            do {
                try self.editingSession?.newDocument()
                self.source = ""
                self.currentURL = nil
                self.editor.text = ""
                self.editor.undoManager?.removeAllActions()
                self.setEditorVisible(true)
                self.editor.becomeFirstResponder()
            } catch { self.showError(error.localizedDescription) }
        }
    }
    @objc func toggleEditor() {
        guard editingSession != nil, !exporting else { return }
        if !showingEditor, currentURL == nil, editingSession?.draft.isNew != true, editingSession?.isDirty != true { newMarkdown(); return }
        setEditorVisible(!showingEditor)
    }
    func setEditorVisible(_ visible: Bool) {
        showingEditor = visible
        editor.isHidden = !visible
        web.isHidden = visible
        editItem.title = visible ? "Preview" : "Edit"
        if !visible { editor.resignFirstResponder(); render() }
        applyEditorTheme()
        refreshDocumentActions()
    }
    func textViewDidChange(_ textView: UITextView) {
        guard let session = editingSession else { return }
        do {
            // Checkpoint synchronously after every native edit, including undo/redo,
            // before exposing it as a saved draft or previewing it.
            try session.update(textView.text)
            source = session.text
            refreshDocumentActions()
        } catch {
            textView.text = session.text
            textView.undoManager?.removeAllActions()
            source = session.text
            showError("The latest edit could not be kept and was undone. \(error.localizedDescription)")
        }
    }
    func saveMarkdown() {
        guard let session = editingSession, !exporting else { return }
        guard session.url != nil else { exportMarkdown(adopt: true); return }
        do {
            try session.save()
            currentURL = session.url
            if let bookmark = session.draft.bookmark { UserDefaults.standard.set(bookmark, forKey: "lastDocument") }
            refreshDocumentActions()
        }
        catch { showError(error.localizedDescription) }
    }
    /// A copy gets its own name, so saving it beside the original does not offer to replace the original.
    func exportName(adopt: Bool) -> String {
        guard let name = currentURL?.lastPathComponent else { return "Untitled.md" }
        return adopt ? name : (name as NSString).deletingPathExtension + " copy.md"
    }
    func exportMarkdown(adopt: Bool) {
        guard let session = editingSession, !exporting, presentedViewController == nil else { return }
        do {
            // Unique staging names prevent a repeated picker from overwriting an
            // earlier export still owned by a file provider. Never write beside a source.
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(exportName(adopt: adopt))
            try session.documentData.write(to: file, options: .atomic)
            let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
            picker.delegate = self
            picker.isModalInPresentation = true
            picker.presentationController?.delegate = self
            exportedText = session.text
            exportedBytes = session.documentData
            exportAdoptsDocument = adopt
            exporting = true
            exportPicker = picker
            present(picker, animated: true)
            picker.presentationController?.delegate = self
        } catch { showError(error.localizedDescription) }
    }
    func resetExportState() {
        exporting = false
        exportPicker = nil
        exportedText = nil
        exportedBytes = nil
        exportAdoptsDocument = false
    }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if exporting { resetExportState() }
    }
    func finishExport(_ url: URL?, exported: String?, expectedBytes: Data?, adopts: Bool) {
        resetExportState()
        guard let url = url, let text = exported else { return }
        if adopts {
            do {
                let bytes = try readDocumentBytes(url)
                guard bytes == expectedBytes, editingSession?.text == text else {
                    throw readerError("The exported copy could not be verified. Your draft is still safe on this device.")
                }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let bookmark = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
                try editingSession?.open(text: text, bytes: bytes, url: url, bookmark: bookmark)
                currentURL = url
                if let bookmark = bookmark { UserDefaults.standard.set(bookmark, forKey: "lastDocument") }
                else { UserDefaults.standard.removeObject(forKey: "lastDocument") }
                reopenItem.isEnabled = true
                refreshDocumentActions()
            } catch { showError("A copy was exported, but Clearleaf could not reopen it. Your draft remains on this device. \(error.localizedDescription)") }
        } else {
            showError("Copy exported. Your current document and its unsaved draft are still open.")
        }
    }
    func applyEditorTheme() {
        let theme = ReaderTheme.selected
        let colors: [ReaderTheme: (UInt32, UInt32)] = [
            .paper: (0xfaf8f1, 0x292e29), .midnight: (0x202629, 0xe9eeee),
            .woodland: (0xf4f0e3, 0x263f30), .plum: (0x2d2232, 0xf4e9df)
        ]
        func color(_ rgb: UInt32) -> UIColor {
            UIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        if let palette = colors[theme] { editor.backgroundColor = color(palette.0); editor.textColor = color(palette.1) }
        else { editor.backgroundColor = .systemBackground; editor.textColor = .label }
        editor.font = .monospacedSystemFont(ofSize: 17 * textScale, weight: .regular)
        editor.keyboardAppearance = theme == .system ? .default : (theme.isDark ? .dark : .light)
        editor.tintColor = theme.isDark ? .systemMint : .systemGreen
    }
}
#endif
