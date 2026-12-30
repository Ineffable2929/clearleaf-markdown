import UIKit
import WebKit
import UniformTypeIdentifiers
import CryptoKit

@main final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Reader", sessionRole: session.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    var reader: ReaderController?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let controller = ReaderController()
        reader = controller
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: controller)
        self.window = window
        window.makeKeyAndVisible()
        controller.updateThemeControls()
        if let url = options.urlContexts.first?.url { controller.openDocument(url) }
    }
    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        if let url = contexts.first?.url { reader?.openDocument(url) }
    }
}

final class ReaderController: UIViewController, UIDocumentPickerDelegate, WKNavigationDelegate, UITextViewDelegate, UIAdaptivePresentationControllerDelegate {
    let editor = UITextView()
    var editingSession: MarkdownSession?
    var editItem: UIBarButtonItem!
    var documentItem: UIBarButtonItem!
    var exportPicker: UIDocumentPickerViewController?
    var exporting = false
    var exportedText: String?
    var exportedBytes: Data?
    var exportAdoptsDocument = false
    var showingEditor = false
    let renderer = Renderer()
    let web: WKWebView
    var source = "# A little room to read\n\nOpen a Markdown file from **Files** and let the words breathe.\n\n> Read freely. Changes reach your file only when you choose Save.\n\nUse **A−** and **A+** for a comfortable reading size. Download files to your iPhone before reading offline."
    var currentURL: URL?
    var safeToRender = false
    var pendingURL: URL?
    var onReady: (() -> Void)?
    var reopenItem: UIBarButtonItem!
    var textScale = 1.0
    var testStarted = false
    var themeItem: UIBarButtonItem!
    init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        web = WKWebView(frame: .zero, configuration: config)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("Programmatic app") }
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Clearleaf"
        textScale = UserDefaults.standard.object(forKey: "readerZoom") as? Double ?? 1
        view.backgroundColor = .systemBackground
        web.navigationDelegate = self
        web.isOpaque = false
        web.backgroundColor = .systemBackground
        web.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(web)
        NSLayoutConstraint.activate([web.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor), web.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor), web.leadingAnchor.constraint(equalTo: view.leadingAnchor), web.trailingAnchor.constraint(equalTo: view.trailingAnchor)])
        let open = UIBarButtonItem(title: "Open…", style: .plain, target: self, action: #selector(choose))
        open.accessibilityIdentifier = "openDocument"
        reopenItem = UIBarButtonItem(title: "Reopen", style: .plain, target: self, action: #selector(reopen))
        reopenItem.accessibilityIdentifier = "reopenDocument"
        reopenItem.isEnabled = UserDefaults.standard.data(forKey: "lastDocument") != nil
        navigationItem.leftBarButtonItems = [open]
        let smaller = UIBarButtonItem(title: "A−", style: .plain, target: self, action: #selector(shrink))
        smaller.accessibilityLabel = "Smaller text"
        let larger = UIBarButtonItem(title: "A+", style: .plain, target: self, action: #selector(grow))
        larger.accessibilityLabel = "Larger text"
        let flexible = UIBarButtonItem(systemItem: .flexibleSpace)
        toolbarItems = [reopenItem, flexible, smaller, UIBarButtonItem(systemItem: .fixedSpace), larger]
        navigationController?.setToolbarHidden(false, animated: false)
        navigationItem.largeTitleDisplayMode = .never
        themeItem = UIBarButtonItem(title: "Theme", style: .plain, target: nil, action: nil)
        themeItem.accessibilityIdentifier = "readerTheme"
        themeItem.accessibilityLabel = "Reading theme"
        navigationItem.rightBarButtonItems = (navigationItem.rightBarButtonItems ?? []) + [themeItem]
        configureEditing()
        updateThemeControls()
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "Clearleaf-iPhone-NoResources-v1", encodedContentRuleList: "[{\"trigger\":{\"url-filter\":\".*\"},\"action\":{\"type\":\"block\"}}]") { [weak self] rules, error in
            guard let self = self else { return }
            guard let rules = rules, error == nil else { self.showError("Safe rendering could not be enabled. Please close and reopen Clearleaf."); return }
            self.web.configuration.userContentController.add(rules)
            self.safeToRender = true
            if let url = self.pendingURL { self.pendingURL = nil; self.openDocument(url) } else { self.render() }
        }
    }
    func updateThemeControls() {
        let theme = ReaderTheme.selected
        view.window?.overrideUserInterfaceStyle = theme == .system ? .unspecified : (theme.isDark ? .dark : .light)
        themeItem.accessibilityValue = theme.rawValue
        themeItem.menu = UIMenu(title: "Reading theme", children: ReaderTheme.allCases.map { choice in
            UIAction(title: choice.rawValue, state: theme == choice ? .on : .off) { [weak self] _ in self?.selectTheme(choice) }
        })
    }
    func selectTheme(_ theme: ReaderTheme) {
        ReaderTheme.selected = theme
        updateThemeControls()
        applyEditorTheme()
        render()
    }
    @objc func choose() {
        let type = UTType(filenameExtension: "md") ?? .plainText
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [type, .plainText], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = self
        present(picker, animated: true)
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let isExport = controller === exportPicker
        let snapshot = (text: exportedText, bytes: exportedBytes, adopts: exportAdoptsDocument)
        let picked = { [weak self] in
            guard let self = self else { return }
            if isExport { self.finishExport(urls.first, exported: snapshot.text, expectedBytes: snapshot.bytes, adopts: snapshot.adopts) }
            else if let url = urls.first { self.openDocument(url) }
        }
        // Present dirty-file choices or export errors only after Files has closed.
        if controller.isBeingDismissed, let transition = controller.transitionCoordinator {
            transition.animate(alongsideTransition: nil) { _ in picked() }
        } else if controller.presentingViewController != nil {
            controller.dismiss(animated: true, completion: picked)
        } else { picked() }
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        resetExportState()
        // Cancellation deliberately preserves the current document and durable draft.
    }
    func readDocument(_ url: URL) throws -> String {
        let data = try readDocumentBytes(url)
        guard let text = String(data: data, encoding: .utf8) else { throw readerError("This file must be UTF-8 Markdown.") }
        return text
    }
    func readDocumentBytes(_ url: URL) throws -> Data {
        guard url.isFileURL, ["md", "markdown"].contains(url.pathExtension.lowercased()) else { throw readerError("Choose a .md or .markdown file.") }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var readResult: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readableURL in
            readResult = Result {
                let values = try readableURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true, (values.fileSize ?? 0) <= 5_000_000 else { throw self.readerError("Choose a regular Markdown file smaller than 5 MB.") }
                let data = try Data(contentsOf: readableURL) // Own copy: the file may change after this block.
                guard data.count <= 5_000_000, String(data: data, encoding: .utf8) != nil else { throw self.readerError("This file must be UTF-8 Markdown smaller than 5 MB.") }
                return data
            }
        }
        if let error = coordinationError { throw error }
        guard let result = readResult else { throw readerError("The file could not be read. If it is stored in iCloud, download it in Files first.") }
        return try result.get()
    }
    func openDocument(_ url: URL) {
        guard safeToRender else { pendingURL = url; return }
        guard !exporting else { showError("Finish or cancel saving the copy before opening another file."); return }
        guardBeforeReplacing { [weak self] in self?.loadDocument(url) }
    }
    func loadDocument(_ url: URL) {
        do {
            let bytes = try readDocumentBytes(url)
            guard let text = String(data: bytes, encoding: .utf8) else { throw readerError("This file must be UTF-8 Markdown.") }
            // Parse before replacing a good document, so errors leave it visible.
            let page = try renderer.page(text)
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let bookmark = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            if let session = editingSession { try session.open(text: text, bytes: bytes, url: url, bookmark: bookmark) }
            source = text; currentURL = url; title = url.lastPathComponent
            editor.text = text
            editor.undoManager?.removeAllActions()
            setEditorVisible(false)
            if let bookmark = bookmark {
                UserDefaults.standard.set(bookmark, forKey: "lastDocument")
            } else { UserDefaults.standard.removeObject(forKey: "lastDocument") }
            reopenItem.isEnabled = true
            web.loadHTMLString(page, baseURL: nil)
        } catch { showError(error.localizedDescription) }
    }
    @objc func reopen() {
        if let url = currentURL { openDocument(url); return }
        guard let data = UserDefaults.standard.data(forKey: "lastDocument") else { return }
        do {
            var stale = false
            let url = try URL(resolvingBookmarkData: data, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
            // Successful loadDocument recreates lastDocument, including a stale bookmark.
            openDocument(url)
        } catch { showError("The previous file is unavailable. Choose it again with Open….") }
    }
    func render() { guard safeToRender else { return }; do { web.loadHTMLString(try renderer.page(source), baseURL: nil) } catch { showError(error.localizedDescription) } }
    @objc func grow() { textScale = min(2, textScale + 0.1); UserDefaults.standard.set(textScale, forKey: "readerZoom"); applyEditorTheme(); render() }
    @objc func shrink() { textScale = max(0.7, textScale - 0.1); UserDefaults.standard.set(textScale, forKey: "readerZoom"); applyEditorTheme(); render() }
    func readerError(_ message: String) -> NSError { NSError(domain: "Clearleaf", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    func showError(_ message: String) {
        let alert = UIAlertController(title: "Clearleaf", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        if action.navigationType == .linkActivated {
            if ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil { UIApplication.shared.open(url) }
            else if url.scheme == "about", url.fragment != nil { decisionHandler(.allow); return }
            decisionHandler(.cancel); return
        }
        decisionHandler(url.absoluteString == "about:blank" ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onReady?()
        #if targetEnvironment(simulator)
        if (ProcessInfo.processInfo.arguments.contains("--editing-test") || ProcessInfo.processInfo.arguments.contains("--restore-test")), !testStarted {
            testStarted = true
            Task { await runEditingVerification() }
        }
        if ProcessInfo.processInfo.arguments.contains("--self-test"), !testStarted {
            testStarted = true
            Task { await runVerification() }
        }
        #endif
    }
}
