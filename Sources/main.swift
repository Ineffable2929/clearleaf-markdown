import AppKit
import WebKit
import JavaScriptCore
import UniformTypeIdentifiers

final class Renderer {
    let context = JSContext()!
    let css: String
    init() {
        let resources = Bundle.main.resourceURL!
        css = try! String(contentsOf: resources.appendingPathComponent("style.css"), encoding: .utf8)
        for name in ["marked.umd.js", "render.js"] {
            context.evaluateScript(try! String(contentsOf: resources.appendingPathComponent(name), encoding: .utf8))
        }
    }
    func body(_ source: String) throws -> String {
        context.exception = nil
        let result = context.objectForKeyedSubscript("renderMarkdown")!.call(withArguments: [source])
        guard context.exception == nil, let html = result?.toString() else { throw NSError(domain: "Clearleaf", code: 1, userInfo: [NSLocalizedDescriptionKey: "This Markdown could not be rendered."]) }
        return html
    }
    func page(_ source: String) throws -> String {
        return "<!doctype html><html data-theme='\(ReaderTheme.selected.rawValue.lowercased())'><head><meta charset='utf-8'><meta name='viewport' content='width=device-width,initial-scale=1'><meta http-equiv='Content-Security-Policy' content=\"default-src 'none'; style-src 'unsafe-inline'; script-src 'none'; img-src 'none'; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'\"><style>\(css)</style></head><body><main>\(try body(source))</main></body></html>"
    }
}

final class DropView: NSView {
    var receive: ((URL) -> Void)?
    override init(frame: NSRect) { super.init(frame: frame); registerForDraggedTypes([.fileURL]) }
    required init?(coder: NSCoder) { fatalError() }
    func file(_ sender: NSDraggingInfo) -> URL? {
        (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { file(sender) == nil ? [] : .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { guard let url = file(sender) else { return false }; receive?(url); return true }
}

enum EditorMode: Int, CaseIterable {
    case preview, edit, split
    var title: String { ["Preview", "Edit", "Split"][rawValue] }
}

let markdownExtensions = ["md", "markdown"]

func clearleafProblem(_ message: String) -> NSError {
    NSError(domain: "Clearleaf", code: 10, userInfo: [NSLocalizedDescriptionKey: message])
}

/// True when two file URLs name the same file, even through a different path spelling.
func sameFile(_ a: URL, _ b: URL) -> Bool {
    if a.standardizedFileURL.resolvingSymlinksInPath().path == b.standardizedFileURL.resolvingSymlinksInPath().path { return true }
    if let x = try? a.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
       let y = try? b.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier { return x.isEqual(y) }
    return false
}

final class Reader: NSObject, WKNavigationDelegate, NSWindowDelegate, NSTextViewDelegate, NSMenuItemValidation {
    let window: NSWindow
    let web: WKWebView
    let renderer: Renderer
    let themePicker = NSPopUpButton(frame: .zero, pullsDown: false)
    let modePicker = NSSegmentedControl(labels: EditorMode.allCases.map { $0.title }, trackingMode: .selectOne, target: nil, action: nil)
    let label = NSTextField(labelWithString: "A little room to read")
    let saveButton = NSButton(title: "Save", target: nil, action: nil)
    let editorScroll: NSScrollView
    let editor: NSTextView
    var source = ""
    var fileURL: URL?
    var ready: (() -> Void)?
    /// nil only while a damaged draft is waiting for the reader's decision. Reading still works.
    var session: MarkdownSession?
    var draftProblem: Error?
    var documentOpen = false
    var recoveredDraft = false
    var mode: EditorMode = .preview
    var usesCRLF = false
    var safeRenderingReady = false
    var normalizingInsert = false
    var renderWork: DispatchWorkItem?
    var restoreScroll: Double?
    // Test hooks. When set, messages and decisions skip the sheet.
    var messageSink: ((String) -> Void)?
    var choiceHook: ((String) -> Int)?

    static let welcome = "# A little room to read\n\nOpen a Markdown file and let the words breathe.\n\nUse **Open…**, press **⌘O**, or drop a `.md` file onto this window’s top bar.\n\n> Nothing in your file changes until you choose **Save**.\n\nPress **Edit** (⌘2) to write, **Split** (⌘3) to write with a live preview, or **New** (⌘N) to start a fresh page.\n\nUse **A−** and **A+** to find your comfortable reading size."

    static var supportFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.example.clearleaf", isDirectory: true)
    }
    var draftURL: URL { Self.supportFolder.appendingPathComponent("Markdown/draft.json") }
    var recoveryFolder: URL { Self.supportFolder.appendingPathComponent("Recovered Drafts", isDirectory: true) }

    init(renderer: Renderer) {
        self.renderer = renderer
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        web = WKWebView(frame: .zero, configuration: config)
        editorScroll = NSTextView.scrollableTextView()
        editor = editorScroll.documentView as! NSTextView
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 820), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Clearleaf"
        window.minSize = NSSize(width: 680, height: 420)
        window.isReleasedWhenClosed = false
        window.delegate = self
        let root = DropView(frame: window.contentView!.bounds)
        root.receive = { [weak self] url in self?.requestOpen(url) }
        let bar = NSStackView()
        bar.orientation = .horizontal
        bar.spacing = 10
        let open = NSButton(title: "Open…", target: self, action: #selector(choose))
        let new = NSButton(title: "New", target: self, action: #selector(newDocumentAction))
        saveButton.target = self; saveButton.action = #selector(saveAction)
        open.toolTip = "Open a Markdown file (⌘O)"; new.toolTip = "New Markdown document (⌘N)"; saveButton.toolTip = "Save to the file (⌘S)"
        let smaller = NSButton(title: "A−", target: self, action: #selector(shrink))
        let larger = NSButton(title: "A+", target: self, action: #selector(grow))
        smaller.toolTip = "Smaller text (⌘−)"; larger.toolTip = "Larger text (⌘+)"
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        modePicker.target = self; modePicker.action = #selector(modeChanged)
        modePicker.selectedSegment = 0
        modePicker.setAccessibilityLabel("View mode")
        modePicker.toolTip = "Preview (⌘1), Edit (⌘2), or Split with live preview (⌘3)"
        themePicker.addItems(withTitles: ReaderTheme.allCases.map { $0.rawValue })
        themePicker.selectItem(withTitle: ReaderTheme.selected.rawValue)
        themePicker.target = self; themePicker.action = #selector(changeTheme)
        themePicker.setAccessibilityLabel("Reading theme")
        themePicker.toolTip = "Reading theme; System follows your Mac appearance"
        for v in [open, new, saveButton, label, modePicker, themePicker, smaller, larger] { bar.addArrangedSubview(v) }

        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticDataDetectionEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
        editor.smartInsertDeleteEnabled = false
        editor.usesFindBar = true
        editor.isIncrementalSearchingEnabled = true
        editor.textContainerInset = NSSize(width: 18, height: 20)
        editor.delegate = self
        for name in [NSNotification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(undoRedoChanged(_:)), name: name, object: nil)
        }
        editor.setAccessibilityLabel("Markdown source")
        editor.setAccessibilityIdentifier("markdownEditor")
        editorScroll.hasVerticalScroller = true

        let content = NSStackView(views: [editorScroll, web])
        content.orientation = .horizontal
        content.distribution = .fillEqually
        content.spacing = 1
        for v in [bar, content] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            bar.heightAnchor.constraint(equalToConstant: 32),
            content.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 12),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        window.contentView = root
        web.navigationDelegate = self
        web.pageZoom = UserDefaults.standard.object(forKey: "readerZoom") as? Double ?? 1
        applyThemeAppearance()

        do { session = try MarkdownSession(draftURL: draftURL) } catch { draftProblem = error }
        if let restored = session, restored.isDirty {
            // A draft that was never saved survives quitting, crashes and power loss.
            load(text: restored.text, url: try? restored.resolvedURL())
            recoveredDraft = true
            mode = .edit
        } else {
            source = Self.welcome
        }
        applyMode()
        refreshState()

        // Native content blocking covers subresources as well as top-level navigation.
        // Nothing renders until it is in place.
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "Clearleaf-NoResources-v1", encodedContentRuleList: "[{\"trigger\":{\"url-filter\":\".*\"},\"action\":{\"type\":\"block\"}}]") { [weak self] rule, error in
            guard let self = self else { return }
            guard let rule = rule, error == nil else { self.label.stringValue = "Unable to enable safe rendering"; return }
            self.web.configuration.userContentController.add(rule)
            self.safeRenderingReady = true
            self.render()
        }
        window.center(); window.makeKeyAndOrderFront(nil)
    }

    // MARK: Opening

    func readDocument(_ url: URL) throws -> (String, Data) {
        guard url.isFileURL, markdownExtensions.contains(url.pathExtension.lowercased()) else { throw clearleafProblem("Choose a .md or .markdown file.") }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, (values.fileSize ?? 0) <= MarkdownSession.maximumBytes else { throw clearleafProblem("Choose a regular Markdown file smaller than 5 MB.") }
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else { throw clearleafProblem("This file is not UTF-8 text.") }
        return (text, data)
    }
    /// Opens without asking. Use requestOpen for anything a person starts.
    func open(_ url: URL) {
        do {
            let (text, data) = try readDocument(url)
            // Reading never writes the file. Only the private draft checkpoint is replaced.
            try session?.open(text: text, bytes: data, url: url, bookmark: nil)
            load(text: text, url: url)
            recoveredDraft = false
            refreshState()
            render(); window.makeKeyAndOrderFront(nil)
        } catch { showMessage(error.localizedDescription) }
    }
    func requestOpen(_ url: URL) {
        if let current = session?.url, session?.isDirty == true, sameFile(current, url) {
            // Same file as the unsaved draft: keep the draft instead of discarding it.
            window.makeKeyAndOrderFront(nil); return
        }
        confirmReplacing { [weak self] in self?.open(url) }
    }
    func load(text: String, url: URL?) {
        source = text
        fileURL = url
        documentOpen = true
        usesCRLF = text.contains("\r\n")
        editor.string = text
        editor.undoManager?.removeAllActions()
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        applyEditorTheme()
    }
    func showWelcome() {
        source = Self.welcome
        fileURL = nil
        documentOpen = false
        recoveredDraft = false
        usesCRLF = false
        editor.string = ""
        editor.undoManager?.removeAllActions()
        mode = .preview
        applyMode()
        refreshState()
        render()
    }
    @discardableResult func newDocumentCore() -> Bool {
        guard let session = session else { offerDraftRecovery(); return false }
        do { try session.newDocument() } catch { showMessage(error.localizedDescription); return false }
        load(text: "", url: nil)
        recoveredDraft = false
        refreshState()
        render()
        window.makeKeyAndOrderFront(nil) // The window may have been closed; never start a document out of sight.
        return true
    }
    func requestNew() {
        confirmReplacing { [weak self] in
            guard let self = self, self.newDocumentCore() else { return }
            self.setMode(self.mode == .preview ? .edit : self.mode)
        }
    }

    // MARK: Asking

    func showMessage(_ message: String) {
        if let sink = messageSink { sink(message); return }
        let alert = NSAlert()
        alert.messageText = message
        if window.attachedSheet == nil && window.isVisible { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
    func ask(_ title: String, _ message: String, buttons: [String], destructive: Int? = nil, completion: @escaping (Int) -> Void) {
        if let hook = choiceHook { completion(hook(title)); return }
        guard window.attachedSheet == nil else { NSSound.beep(); completion(buttons.count - 1); return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        for (i, b) in buttons.enumerated() {
            let button = alert.addButton(withTitle: b)
            if i == destructive { button.hasDestructiveAction = true; button.keyEquivalent = "d"; button.keyEquivalentModifierMask = .command }
            if b == "Cancel" { button.keyEquivalent = "\u{1b}" }
        }
        window.makeKeyAndOrderFront(nil)
        alert.beginSheetModal(for: window) { response in completion(response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue) }
    }
    var documentName: String { fileURL?.lastPathComponent ?? "Untitled.md" }
    /// Runs action right away when nothing is unsaved; otherwise asks Save, Don't Save or Cancel.
    func confirmReplacing(_ action: @escaping () -> Void) {
        syncEditor()
        guard session?.isDirty == true else { action(); return }
        ask("Save changes to “\(documentName)”?", "Your changes are kept as a draft on this Mac until you choose. If you don’t save, they are lost.", buttons: ["Save", "Don’t Save", "Cancel"], destructive: 1) { [weak self] choice in
            switch choice {
            case 0: self?.performSave { saved in if saved { action() } }
            case 1: action()
            default: break
            }
        }
    }
    /// For closing the window or quitting. Don't Save clears the private draft.
    func confirmClose(_ completion: @escaping (Bool) -> Void) {
        syncEditor()
        guard session?.isDirty == true else { completion(true); return }
        ask("Save changes to “\(documentName)” before closing?", "Your changes are kept as a draft on this Mac until you choose. If you don’t save, they are lost.", buttons: ["Save", "Don’t Save", "Cancel"], destructive: 1) { [weak self] choice in
            guard let self = self else { completion(false); return }
            switch choice {
            case 0: self.performSave(completion)
            case 1:
                do { try self.session?.newDocument(); self.showWelcome(); completion(true) }
                catch { self.showMessage("The draft could not be cleared, so it was kept. " + error.localizedDescription); completion(false) }
            default: completion(false)
            }
        }
    }

    // MARK: Damaged draft

    func offerDraftRecovery() {
        guard session == nil, let problem = draftProblem else { return }
        ask("Saved draft needs attention", "Editing is off so this draft is not lost. You can keep reading, or keep an exact copy of the damaged draft and start fresh. The copy goes in Clearleaf’s Recovered Drafts folder.\n\n" + problem.localizedDescription, buttons: ["Keep Copy and Start Fresh", "Keep Reading"]) { [weak self] choice in
            guard choice == 0, let self = self else { return }
            do {
                let result = try MarkdownSession.preserveDamagedDraft(at: self.draftURL, archiveDirectory: self.recoveryFolder)
                self.session = result.session
                self.draftProblem = nil
                // Start the fresh session from what is on screen so editor and draft describe one document.
                if let url = self.fileURL, self.documentOpen { self.open(url) } else { self.showWelcome() }
                self.refreshState()
                self.showMessage("Editing is back on. The damaged draft was kept at " + result.archiveURL.path)
            } catch {
                self.showMessage("The damaged draft is still where it was. Editing stays off. " + error.localizedDescription)
            }
        }
    }

    // MARK: Saving

    /// Save to the open file. A new document goes through Save As.
    func performSave(_ completion: @escaping (Bool) -> Void = { _ in }) {
        syncEditor()
        guard let session = session, documentOpen else { completion(false); return }
        if session.url == nil { saveAs(adopt: true, completion: completion); return }
        completion(saveInPlace())
    }
    @discardableResult func saveInPlace() -> Bool {
        guard let session = session else { return false }
        do {
            // MarkdownSession compares the file's fingerprint first and never writes over an outside change.
            try session.save()
            fileURL = session.url
            recoveredDraft = false
            refreshState()
            return true
        } catch {
            refreshState()
            showMessage(error.localizedDescription)
            return false
        }
    }
    func saveAs(adopt: Bool, completion: @escaping (Bool) -> Void = { _ in }) {
        syncEditor()
        guard let session = session, documentOpen else { completion(false); return }
        guard window.attachedSheet == nil else { NSSound.beep(); completion(false); return }
        let text = session.text, bytes = session.documentData
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let stem = (documentName as NSString).deletingPathExtension
        panel.nameFieldStringValue = adopt ? documentName : stem + " copy.md"
        if let folder = fileURL?.deletingLastPathComponent() { panel.directoryURL = folder }
        panel.message = adopt ? "Save as a new file. Clearleaf keeps editing the new file." : "Save a copy. The open document and its unsaved changes stay as they are."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self = self, response == .OK, let url = panel.url else { completion(false); return }
            DispatchQueue.main.async { completion(self.saveSnapshot(text: text, bytes: bytes, to: url, adopt: adopt)) }
        }
    }
    /// Writes an exact snapshot to a chosen file. adopt=true switches editing to that file (Save As);
    /// adopt=false leaves the open document and its draft untouched (Save Copy).
    @discardableResult func saveSnapshot(text: String, bytes: Data, to url: URL, adopt: Bool) -> Bool {
        guard let session = session else { return false }
        do {
            guard url.isFileURL, markdownExtensions.contains(url.pathExtension.lowercased()) else { throw clearleafProblem("Use a name ending in .md or .markdown so Clearleaf can open it again.") }
            guard session.text.utf8.elementsEqual(text.utf8) else { throw clearleafProblem("The document changed while the save panel was open. Nothing was saved. Please try again.") }
            if let current = session.url, sameFile(current, url) {
                // Never let a replace confirmation skip the outside-change check on the open file.
                if adopt { return saveInPlace() }
                throw clearleafProblem("That is the file you have open. Use Save to update it, or pick a different name for the copy.")
            }
            try writeVerified(bytes, to: url)
            if adopt {
                do { try session.open(text: text, bytes: bytes, url: url, bookmark: nil) }
                catch { throw clearleafProblem("The new file was saved, but Clearleaf could not switch to it. Your draft is still kept. " + error.localizedDescription) }
                fileURL = url
                recoveredDraft = false
                refreshState()
            } else {
                showMessage("Copy saved as “\(url.lastPathComponent)”. Your open document and its unsaved changes are unchanged.")
            }
            return true
        } catch {
            showMessage(error.localizedDescription)
            return false
        }
    }
    func writeVerified(_ bytes: Data, to url: URL) throws {
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            result = Result {
                if (try? target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { throw clearleafProblem("Choose a file name, not a folder.") }
                try bytes.write(to: target, options: .atomic)
                guard try Data(contentsOf: target) == bytes else { throw clearleafProblem("The saved file could not be verified. Your draft is still kept.") }
            }
        }
        if let error = coordinationError { throw error }
        guard let outcome = result else { throw clearleafProblem("The file could not be saved. Your draft is still kept.") }
        try outcome.get()
    }

    // MARK: Editing

    static func crlf(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var previousCR = false
        for scalar in text.unicodeScalars {
            if scalar == "\n" && !previousCR { out.append("\r") }
            out.append(scalar)
            previousCR = scalar == "\r"
        }
        return String(out)
    }
    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?) -> Bool {
        // Keep Windows line endings in documents that already use them.
        guard usesCRLF, !normalizingInsert, let text = text else { return true }
        let fixed = Self.crlf(text)
        guard !fixed.utf8.elementsEqual(text.utf8) else { return true }
        normalizingInsert = true
        defer { normalizingInsert = false }
        textView.insertText(fixed, replacementRange: range)
        return false
    }
    func textDidChange(_ notification: Notification) { syncEditor() }
    /// Undo and redo do not always post textDidChange, so they sync here too.
    @objc func undoRedoChanged(_ notification: Notification) { DispatchQueue.main.async { self.syncEditor() } }
    /// Copies the editor text into the draft checkpoint when they differ. Called after every
    /// edit and before any save, replace or close decision.
    func syncEditor() {
        // Compare bytes: Swift String == treats canonically equivalent text (é vs e + accent) as equal.
        guard let session = session, documentOpen || !editor.string.isEmpty, !editor.string.utf8.elementsEqual(session.text.utf8) else { return }
        do {
            // Checkpoint every accepted edit (typing, paste, undo, redo) before showing it as a draft.
            try session.update(editor.string)
            source = session.text
            if !documentOpen { documentOpen = true }
            refreshState()
            if mode == .split { scheduleRender() }
        } catch {
            editor.string = session.text
            editor.undoManager?.removeAllActions()
            source = session.text
            showMessage("The latest edit could not be kept and was undone. " + error.localizedDescription)
        }
    }

    // MARK: State and modes

    func refreshState() {
        let dirty = session?.isDirty == true
        let isNew = session?.draft.isNew == true
        var status = ""
        var short = ""
        if documentOpen {
            if session == nil { status = "Reading only. Editing is off until the saved draft is sorted out."; short = "Reading only" }
            else if dirty { status = recoveredDraft ? "Recovered unsaved draft. Save to put it in the file." : "Unsaved changes. A draft is kept on this Mac."; short = recoveredDraft ? "Recovered draft" : "Unsaved" }
            else if isNew { status = "New document, not saved yet"; short = "New" }
            else { status = "Saved"; short = "Saved" }
            window.title = documentName
            label.stringValue = documentName + "  ·  " + short
        } else {
            if session == nil && draftProblem != nil { status = "Editing is off. The saved draft needs attention." }
            window.title = "Clearleaf"
            label.stringValue = "A little room to read"
        }
        window.subtitle = status
        label.toolTip = status
        window.isDocumentEdited = dirty
        window.representedURL = documentOpen ? fileURL : nil
        saveButton.isEnabled = session != nil && documentOpen
        editor.isEditable = session != nil
        modePicker.selectedSegment = mode.rawValue
    }
    func applyMode() {
        editorScroll.isHidden = mode == .preview
        web.isHidden = mode == .edit
        modePicker.selectedSegment = mode.rawValue
    }
    func setMode(_ next: EditorMode) {
        if next != .preview {
            guard session != nil else { modePicker.selectedSegment = mode.rawValue; offerDraftRecovery(); return }
            if !documentOpen && !newDocumentCore() { modePicker.selectedSegment = mode.rawValue; return }
        }
        mode = next
        applyMode()
        if mode != .edit { render() }
        if mode != .preview { window.makeFirstResponder(editor) }
        refreshState()
    }
    @objc func modeChanged() { setMode(EditorMode(rawValue: modePicker.selectedSegment) ?? .preview) }
    @objc func showPreview() { setMode(.preview) }
    @objc func showEditor() { setMode(.edit) }
    @objc func showSplit() { setMode(.split) }

    // MARK: Themes and size

    func applyThemeAppearance() {
        let theme = ReaderTheme.selected
        window.appearance = theme == .system ? nil : NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        applyEditorTheme()
    }
    static let editorPalette: [ReaderTheme: (UInt32, UInt32)] = [
        .paper: (0xfaf8f1, 0x292e29), .midnight: (0x202629, 0xe9eeee),
        .woodland: (0xf4f0e3, 0x263f30), .plum: (0x2d2232, 0xf4e9df)
    ]
    static func color(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
    func applyEditorTheme() {
        let background: NSColor, ink: NSColor
        if let palette = Self.editorPalette[ReaderTheme.selected] { background = Self.color(palette.0); ink = Self.color(palette.1) }
        else { background = .textBackgroundColor; ink = .textColor }
        let font = NSFont.monospacedSystemFont(ofSize: 14 * web.pageZoom, weight: .regular)
        editor.backgroundColor = background
        editorScroll.backgroundColor = background
        editor.insertionPointColor = ink
        editor.font = font
        editor.textColor = ink
        editor.typingAttributes = [.font: font, .foregroundColor: ink]
    }
    @objc func changeTheme() {
        selectTheme(ReaderTheme(rawValue: themePicker.titleOfSelectedItem ?? "") ?? .system)
    }
    func selectTheme(_ theme: ReaderTheme) {
        ReaderTheme.selected = theme
        themePicker.selectItem(withTitle: theme.rawValue)
        applyThemeAppearance()
        render()
    }
    @objc func grow() { setZoom(min(2.0, web.pageZoom + 0.1)) }
    @objc func shrink() { setZoom(max(0.7, web.pageZoom - 0.1)) }
    @objc func reset() { setZoom(1) }
    func setZoom(_ zoom: Double) {
        web.pageZoom = zoom
        UserDefaults.standard.set(web.pageZoom, forKey: "readerZoom")
        applyEditorTheme()
    }

    // MARK: Preview

    func render() {
        guard safeRenderingReady else { return }
        do { web.loadHTMLString(try renderer.page(source), baseURL: nil) } catch { label.stringValue = error.localizedDescription }
    }
    func scheduleRender() {
        renderWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            // Keep the reader's place in the preview while typing.
            self.web.evaluateJavaScript("(()=>{const e=document.scrollingElement;const m=e.scrollHeight-innerHeight;return m>0?e.scrollTop/m:0})()") { value, _ in
                self.restoreScroll = (value as? NSNumber)?.doubleValue
                self.render()
            }
        }
        renderWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        if action.navigationType == .linkActivated {
            if ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil { NSWorkspace.shared.open(url) }
            else if url.scheme == "about", url.fragment != nil { decisionHandler(.allow); return }
            decisionHandler(.cancel); return
        }
        decisionHandler(url.absoluteString == "about:blank" ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let fraction = restoreScroll, fraction.isFinite {
            webView.evaluateJavaScript("(()=>{const e=document.scrollingElement;e.scrollTop=\(fraction)*(e.scrollHeight-innerHeight)})()")
        }
        restoreScroll = nil
        ready?()
    }

    // MARK: Actions and menus

    @objc func choose() {
        guard window.attachedSheet == nil else { NSSound.beep(); return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText, UTType(filenameExtension: "markdown") ?? .plainText]
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url { DispatchQueue.main.async { self.requestOpen(url) } }
        }
    }
    @objc func newDocumentAction() { requestNew() }
    @objc func saveAction() { performSave() }
    @objc func saveAsAction() { saveAs(adopt: true) }
    @objc func saveCopyAction() { saveAs(adopt: false) }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(saveAction), #selector(saveAsAction), #selector(saveCopyAction): return session != nil && documentOpen
        case #selector(showPreview): item.state = mode == .preview ? .on : .off
        case #selector(showEditor): item.state = mode == .edit ? .on : .off
        case #selector(showSplit): item.state = mode == .split ? .on : .off
        default: break
        }
        return true
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        syncEditor()
        guard session?.isDirty == true else { return true }
        confirmClose { [weak self] closed in if closed { self?.window.close() } }
        return false
    }
}

final class App: NSObject, NSApplicationDelegate {
    let renderer = Renderer()
    var reader: Reader!
    /// Test modes replace drafts and settings, so only a test copy (see run-mac.sh) accepts them.
    let verifying = Bundle.main.bundleIdentifier?.hasSuffix(".editor-test") == true && CommandLine.arguments.contains { $0.hasPrefix("--verify") }
    func applicationWillFinishLaunching(_ notification: Notification) {
        reader = Reader(renderer: renderer)
        let menu = NSMenu(); NSApp.mainMenu = menu
        let appMenu = NSMenu(); let appItem = NSMenuItem(); appItem.submenu = appMenu; menu.addItem(appItem)
        appMenu.addItem(withTitle: "About Clearleaf", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Clearleaf", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Clearleaf", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = NSMenu(title: "File"); let fileItem = NSMenuItem(); fileItem.submenu = file; menu.addItem(fileItem)
        func add(_ m: NSMenu, _ title: String, _ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) {
            let i = m.addItem(withTitle: title, action: action, keyEquivalent: key); i.keyEquivalentModifierMask = mods; i.target = target
        }
        add(file, "New", #selector(Reader.newDocumentAction), "n", target: reader)
        add(file, "Open…", #selector(Reader.choose), "o", target: reader)
        file.addItem(.separator())
        add(file, "Close Window", #selector(NSWindow.performClose(_:)), "w")
        add(file, "Save", #selector(Reader.saveAction), "s", target: reader)
        add(file, "Save As…", #selector(Reader.saveAsAction), "s", [.command, .shift], target: reader)
        add(file, "Save Copy…", #selector(Reader.saveCopyAction), "s", [.command, .shift, .option], target: reader)
        let edit = NSMenu(title: "Edit"); let editItem = NSMenuItem(); editItem.submenu = edit; menu.addItem(editItem)
        add(edit, "Undo", Selector(("undo:")), "z")
        add(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        add(edit, "Cut", #selector(NSText.cut(_:)), "x")
        add(edit, "Copy", #selector(NSText.copy(_:)), "c")
        add(edit, "Paste", #selector(NSText.paste(_:)), "v")
        add(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        let find = NSMenu(title: "Find"); let findItem = NSMenuItem(title: "Find", action: nil, keyEquivalent: ""); findItem.submenu = find; edit.addItem(findItem)
        for (title, key, mods, tag) in [("Find…", "f", NSEvent.ModifierFlags.command, 1), ("Find Next", "g", .command, 2), ("Find Previous", "g", [.command, .shift], 3), ("Use Selection for Find", "e", .command, 7)] {
            let i = find.addItem(withTitle: title, action: #selector(NSTextView.performFindPanelAction(_:)), keyEquivalent: key); i.keyEquivalentModifierMask = mods; i.tag = tag
        }
        let view = NSMenu(title: "View"); let viewItem = NSMenuItem(); viewItem.submenu = view; menu.addItem(viewItem)
        add(view, "Preview", #selector(Reader.showPreview), "1", target: reader)
        add(view, "Edit", #selector(Reader.showEditor), "2", target: reader)
        add(view, "Edit with Live Preview", #selector(Reader.showSplit), "3", target: reader)
        view.addItem(.separator())
        for (title, action, key) in [("Larger Text", #selector(Reader.grow), "+"), ("Smaller Text", #selector(Reader.shrink), "-"), ("Actual Size", #selector(Reader.reset), "0")] { let i = view.addItem(withTitle: title, action: action, keyEquivalent: key); i.target = reader }
        let windowMenu = NSMenu(title: "Window"); let windowItem = NSMenuItem(); windowItem.submenu = windowMenu; menu.addItem(windowItem)
        add(windowMenu, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        NSApp.windowsMenu = windowMenu
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Test runs never take keyboard focus from whatever the person is typing in.
        if !verifying { NSApp.activate(ignoringOtherApps: true) }
        let args = verifying ? CommandLine.arguments : []
        if let i = args.firstIndex(of: "--verify-themes"), args.count > i + 2 { Task { await verifyThemes(URL(fileURLWithPath: args[i + 1]), output: URL(fileURLWithPath: args[i + 2])) }; return }
        if let i = args.firstIndex(of: "--verify-editor"), args.count > i + 2 { Task { await verifyEditor(URL(fileURLWithPath: args[i + 1]), output: URL(fileURLWithPath: args[i + 2])) }; return }
        if let i = args.firstIndex(of: "--verify-recover"), args.count > i + 2 { Task { await verifyRecover(URL(fileURLWithPath: args[i + 1]), output: URL(fileURLWithPath: args[i + 2])) }; return }
        if let i = args.firstIndex(of: "--verify-damaged"), args.count > i + 1 { Task { await verifyDamaged(output: URL(fileURLWithPath: args[i + 1])) }; return }
        if let i = args.firstIndex(of: "--verify"), args.count > i + 2 { verify(URL(fileURLWithPath: args[i + 1]), output: URL(fileURLWithPath: args[i + 2])); return }
        if reader.draftProblem != nil, !verifying { reader.offerDraftRecovery() }
    }
    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        let args = verifying ? CommandLine.arguments : []
        if verifying && !args.contains("--verify-open") { sender.reply(toOpenOrPrint: .success); return }
        if let i = args.firstIndex(of: "--verify-open"), args.count > i + 1 { verifyOpen(output: URL(fileURLWithPath: args[i + 1])) }
        // One window: the last file wins, as in 1.1.
        if let path = filenames.last { reader.requestOpen(URL(fileURLWithPath: path)) }
        sender.reply(toOpenOrPrint: .success)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { reader.window.makeKeyAndOrderFront(nil); return true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        reader.syncEditor()
        guard !verifying, reader.session?.isDirty == true else { return .terminateNow }
        if reader.window.attachedSheet != nil { NSSound.beep(); return .terminateCancel }
        reader.window.makeKeyAndOrderFront(nil)
        reader.confirmClose { quit in sender.reply(toApplicationShouldTerminate: quit) }
        return .terminateLater
    }
    func verify(_ url: URL, output: URL) {
        NSApp.appearance = NSAppearance(named: .aqua)
        var completed = false
        reader.ready = { [self] in
            guard !completed else { return }; completed = true
            let probe = "JSON.stringify({title:document.querySelector('h1')?.textContent,tables:document.querySelectorAll('table').length,rows:document.querySelectorAll('tr').length,scripts:document.querySelectorAll('script').length,images:document.querySelectorAll('img').length,frames:document.querySelectorAll('iframe').length,links:[...document.querySelectorAll('a')].map(a=>a.getAttribute('href')),text:document.body.innerText,overflow:document.documentElement.scrollWidth>innerWidth,attack:window.PWNED===true})"
            reader.web.evaluateJavaScript(probe) { value, error in
                let report: [String: Any] = ["dom": value ?? "nil", "error": error?.localizedDescription ?? "none", "documentJavaScript": self.reader.web.configuration.defaultWebpagePreferences.allowsContentJavaScript, "source": url.path]
                try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("webview-report.json"))
                self.reader.web.takeSnapshot(with: nil) { img, error in
                    if let tiff = img?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: output.appendingPathComponent("reader-light.png")) }
                    NSApp.appearance = NSAppearance(named: .darkAqua)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.reader.web.takeSnapshot(with: nil) { img, error in
                        if let tiff = img?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: output.appendingPathComponent("reader-dark.png")) }
                        NSApp.terminate(nil)
                    } }
                }
            }
        }
        reader.open(url)
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = App()
app.delegate = delegate
app.run()
