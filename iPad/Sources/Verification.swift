#if targetEnvironment(simulator)
import UIKit
import WebKit
import CryptoKit
extension ReaderController {
    @MainActor func loadAndWait(_ action: () -> Void) async {
        await withCheckedContinuation { continuation in
            onReady = { [weak self] in self?.onReady = nil; continuation.resume() }
            action()
        }
    }
    @MainActor func runVerification() async {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let evidence = documents.appendingPathComponent("Test evidence", isDirectory: true)
        var results: [String: Any] = ["launchTheme": ReaderTheme.selected.rawValue, "launchZoom": textScale]
        let originalTheme = ReaderTheme.selected
        func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        do {
            try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
            let fixture = documents.appendingPathComponent("Reading sample.md")
            if !FileManager.default.fileExists(atPath: fixture.path) { try FileManager.default.copyItem(at: Bundle.main.url(forResource: "Reading sample", withExtension: "md")!, to: fixture) }
            let before = try Data(contentsOf: fixture)
            let mtime = try fixture.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            results["beforeSHA256"] = hash(before)
            ReaderTheme.selected = .system
            updateThemeControls()
            view.window?.overrideUserInterfaceStyle = .light
            await loadAndWait { openDocument(fixture) }
            let probe = "JSON.stringify({heading:document.querySelector('h1')?.textContent,tables:document.querySelectorAll('table').length,rows:document.querySelectorAll('tr').length,scripts:document.querySelectorAll('script').length,images:document.querySelectorAll('img').length,frames:document.querySelectorAll('iframe').length,unsafe: [...document.querySelectorAll('a')].filter(a=>!/^https?:/.test(a.href)).length,unicode:document.body.innerText.includes('日本語'),overflow:document.documentElement.scrollWidth>innerWidth,attack:window.PWNED===true,resourceRequests:performance.getEntriesByType('resource').length})"
            let dom = try await web.evaluateJavaScript(probe) as! String
            results["dom"] = try JSONSerialization.jsonObject(with: Data(dom.utf8))
            results["documentJavaScriptDisabled"] = !web.configuration.defaultWebpagePreferences.allowsContentJavaScript
            let snapshot = try await web.takeSnapshot(configuration: nil)
            try snapshot.pngData()!.write(to: evidence.appendingPathComponent("light.png"))
            let oldSource = source
            documentPickerWasCancelled(UIDocumentPickerViewController(forOpeningContentTypes: [.plainText]))
            results["cancelPreservesDocument"] = source == oldSource && currentURL == fixture
            currentURL = nil // Exercise persisted-bookmark reopening, not just an in-memory URL.
            await loadAndWait { reopen() }
            results["bookmarkReopen"] = source == oldSource && currentURL == fixture
            await loadAndWait { grow() }; results["largerText"] = textScale > 1; await loadAndWait { shrink() }
            let invalid = documents.appendingPathComponent("invalid.md")
            if !FileManager.default.fileExists(atPath: invalid.path) { try Data([0xff, 0xfe, 0x81]).write(to: invalid) }
            do { _ = try readDocument(invalid); results["rejectInvalidUTF8"] = false } catch { results["rejectInvalidUTF8"] = true }
            let wrong = documents.appendingPathComponent("not-markdown.txt")
            do { _ = try readDocument(wrong); results["rejectWrongExtension"] = false } catch { results["rejectWrongExtension"] = true }
            results["afterSHA256"] = hash(try Data(contentsOf: fixture))
            results["mtimeUnchanged"] = try fixture.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == mtime
            results["noSiblingHTML"] = try !FileManager.default.contentsOfDirectory(atPath: documents.path).contains { $0.hasSuffix(".html") }
            view.window?.overrideUserInterfaceStyle = .dark
            try await Task.sleep(nanoseconds: 700_000_000)
            let dark = try await web.takeSnapshot(configuration: nil)
            try dark.pngData()!.write(to: evidence.appendingPathComponent("dark.png"))
            var themes: [[String: Any]] = []
            let zoom = textScale
            for theme in ReaderTheme.allCases {
                await loadAndWait { selectTheme(theme) }
                let lightColor = try await web.evaluateJavaScript("getComputedStyle(document.body).backgroundColor") as! String
                view.window?.overrideUserInterfaceStyle = .light
                try await Task.sleep(nanoseconds: 700_000_000)
                let nativeLight = traitCollection.userInterfaceStyle.rawValue
                let first = try await web.evaluateJavaScript("getComputedStyle(document.body).backgroundColor") as! String
                view.window?.overrideUserInterfaceStyle = .dark
                try await Task.sleep(nanoseconds: 700_000_000)
                let second = try await web.evaluateJavaScript("getComputedStyle(document.body).backgroundColor") as! String
                let shot = try await web.takeSnapshot(configuration: nil)
                try shot.pngData()!.write(to: evidence.appendingPathComponent("theme-" + theme.rawValue + ".png"))
                let expected = ["Paper":"rgb(250, 248, 241)", "Midnight":"rgb(32, 38, 41)", "Woodland":"rgb(244, 240, 227)", "Plum":"rgb(45, 34, 50)"]
                themes.append(["name":theme.rawValue,"background":lightColor,"light":first,"dark":second,"nativeLight":nativeLight,"nativeDark":traitCollection.userInterfaceStyle.rawValue,"correctPalette": theme == .system || second == expected[theme.rawValue], "systemInteraction":theme == .system ? first != second : first == second,"documentPreserved":source == oldSource && currentURL == fixture,"zoomPreserved":textScale == zoom,"remembered":ReaderTheme.selected == theme])
            }
            results["themes"] = themes
            results["themeReopen"] = source == oldSource
            // Leave a distinct preference to verify in the next independent process launch.
            await loadAndWait { grow() }; await loadAndWait { grow() }
            results["resizedTextReflows"] = try await web.evaluateJavaScript("document.documentElement.scrollWidth <= innerWidth")
            results["persistedZoom"] = textScale
            results["persistedTheme"] = ReaderTheme.selected.rawValue
            results["previousTheme"] = originalTheme.rawValue
            results["completed"] = true
        } catch { results["error"] = error.localizedDescription }
        if let data = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: evidence.appendingPathComponent("results.json")) }
    }
}
#endif

#if targetEnvironment(simulator)
extension ReaderController {
    @MainActor func waitForExportPicker() async throws {
        for _ in 0..<80 {
            if let picker = exportPicker, picker.viewIfLoaded?.window != nil, !picker.isBeingPresented, picker.transitionCoordinator == nil { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw readerError("The test export picker did not finish presenting.")
    }
    @MainActor func runEditingVerification() async {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Editing evidence")
        var results: [String: Any] = [:]
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let session = editingSession else { throw readerError("No editing session") }
            let visibleItems = (navigationItem.leftBarButtonItems ?? []) + (navigationItem.rightBarButtonItems ?? []) + (toolbarItems ?? [])
            results["textSizeControlsPresent"] = visibleItems.contains { $0.title == "A+" && $0.action == #selector(grow) && $0.isEnabled } && visibleItems.contains { $0.title == "A−" && $0.action == #selector(shrink) && $0.isEnabled }
            if ProcessInfo.processInfo.arguments.contains("--restore-test") {
                results["recoveredDirtyDraft"] = session.isDirty && source == "# Recovered overnight\n\n日本語 🦋\n" && editor.text == source && showingEditor
            } else {
                let fixture = folder.appendingPathComponent("Editing.markdown")
                let initial = "# Original\r\n\r\n日本語 🦋\r\n"
                try Data(initial.utf8).write(to: fixture, options: .atomic)
                await loadAndWait { loadDocument(fixture) }
                toggleEditor()
                var edited = initial + "\r\n**A saved thought**\r\n"
                editor.text = edited
                textViewDidChange(editor)
                results["nativeEditorUpdatesDraft"] = session.text == edited && source == edited && session.isDirty
                results["sourceUnchangedBeforeSave"] = try Data(contentsOf: fixture) == Data(initial.utf8)
                await loadAndWait { toggleEditor() }
                results["previewShowsEdits"] = try await web.evaluateJavaScript("document.querySelector('strong')?.textContent === 'A saved thought'")
                results["previewRetainsDraft"] = session.isDirty && source == edited
                toggleEditor()
                saveMarkdown()
                results["saveWritesExpectedBytes"] = try Data(contentsOf: fixture) == Data(edited.utf8) && !session.isDirty
                saveMarkdown()
                results["repeatSaveSafe"] = try Data(contentsOf: fixture) == Data(edited.utf8)
                edited += "Another save\r\n"
                editor.text = edited
                textViewDidChange(editor)
                try session.save()
                results["editSaveEditSave"] = try Data(contentsOf: fixture) == Data(edited.utf8) && !session.isDirty
                var themes: [[String: Any]] = []
                for theme in ReaderTheme.allCases {
                    selectTheme(theme)
                    themes.append(["name":theme.rawValue,"textPreserved":editor.text == edited,"draftPreserved":session.text == edited,"editorVisible":!editor.isHidden])
                    let window = view.window!
                    let image = UIGraphicsImageRenderer(bounds: window.bounds).image { context in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
                    try image.pngData()!.write(to: folder.appendingPathComponent("editor-" + theme.rawValue + ".png"))
                }
                results["editorThemes"] = themes
                editor.text = edited + "unsaved"
                textViewDidChange(editor)
                var replaced = false
                guardBeforeReplacing { replaced = true }
                try await Task.sleep(nanoseconds: 600_000_000)
                results["dirtyOpenRequiresChoice"] = !replaced && presentedViewController is UIAlertController
                presentedViewController?.dismiss(animated: false)
                try await Task.sleep(nanoseconds: 700_000_000)
                documentPickerWasCancelled(UIDocumentPickerViewController(forOpeningContentTypes: [.plainText]))
                results["cancelPreservesDraft"] = session.text == edited + "unsaved" && currentURL == fixture
                let outside = Data("# External change\n".utf8)
                try outside.write(to: fixture, options: .atomic)
                do { try session.save(); results["conflictRejected"] = false }
                catch { results["conflictRejected"] = true; results["conflictError"] = error.localizedDescription }
                results["conflictPreservesBoth"] = try Data(contentsOf: fixture) == outside && session.text == edited + "unsaved"
                results["copyHasItsOwnName"] = exportName(adopt: false) == "Editing copy.md" && exportName(adopt: true) == "Editing.markdown"
                exportMarkdown(adopt: false)
                try await Task.sleep(nanoseconds: 700_000_000)
                try await waitForExportPicker()
                results["copyPickerStarts"] = exporting && exportPicker != nil
                if let picker = exportPicker {
                    documentPickerWasCancelled(picker)
                    dismiss(animated: false)
                }
                try await Task.sleep(nanoseconds: 700_000_000)
                results["cancelCopyPreservesBoth"] = try Data(contentsOf: fixture) == outside && !exporting && session.isDirty
                // Exercise new-file export completion using a synthetic provider destination.
                try session.newDocument()
                currentURL = nil
                source = "# A new document\n"
                editor.text = source
                textViewDidChange(editor)
                saveMarkdown()
                try await Task.sleep(nanoseconds: 700_000_000)
                try await waitForExportPicker()
                let destination = folder.appendingPathComponent("New document.md")
                try session.documentData.write(to: destination, options: .atomic)
                if let picker = exportPicker {
                    documentPicker(picker, didPickDocumentsAt: [destination])
                }
                try await Task.sleep(nanoseconds: 700_000_000)
                for _ in 0..<50 {
                    if !exporting { break }
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                results["newExportVerified"] = try Data(contentsOf: destination) == Data(source.utf8) && currentURL == destination && !session.isDirty
                results["exportDebug"] = "url=\(currentURL?.path ?? "nil"); dirty=\(session.isDirty); exporting=\(exporting); alert=\((presentedViewController as? UIAlertController)?.message ?? "none")"
                // Rejected native edits must not leave undo ranges targeting rejected text.
                let acceptedText = session.text
                editor.becomeFirstResponder()
                try await Task.sleep(nanoseconds: 700_000_000)
                let rejectedUndo = editor.undoManager
                rejectedUndo?.registerUndo(withTarget: editor) { target in target.text = "stale rejected edit" }
                results["undoFixtureRegistered"] = rejectedUndo?.canUndo == true
                editor.text = String(repeating: "a", count: MarkdownSession.maximumBytes + 1)
                textViewDidChange(editor)
                results["rejectedEditClearsUndo"] = editor.text == acceptedText && session.text == acceptedText && rejectedUndo?.canUndo == false
                try await Task.sleep(nanoseconds: 700_000_000)
                presentedViewController?.dismiss(animated: false)
                try await Task.sleep(nanoseconds: 700_000_000)
                exportMarkdown(adopt: false)
                try await waitForExportPicker()
                if let picker = exportPicker, let presentation = picker.presentationController {
                    results["exportPreventsInteractiveDismissal"] = picker.isModalInPresentation
                    presentationControllerDidDismiss(presentation)
                    dismiss(animated: false)
                    results["passiveDismissalRetainsDraft"] = !exporting && exportedText == nil && exportedBytes == nil && session.text == acceptedText
                } else { results["passiveDismissalRetainsDraft"] = false }
                // Leave a distinct durable draft for independent process restart verification.
                try session.update("# Recovered overnight\n\n日本語 🦋\n")
                source = session.text
                editor.text = source
                results["draftPreparedForRelaunch"] = session.isDirty
                results["documentJavaScriptDisabled"] = !web.configuration.defaultWebpagePreferences.allowsContentJavaScript
            }
            results["completed"] = true
        } catch { results["error"] = error.localizedDescription }
        let name = ProcessInfo.processInfo.arguments.contains("--restore-test") ? "restore-results.json" : "results.json"
        if let data = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: folder.appendingPathComponent(name)) }
    }
}
#endif
