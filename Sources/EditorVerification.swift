import AppKit
import WebKit

/// Editor checks for the Mac app. Run only from a test copy with its own bundle id,
/// so its draft folder and preferences are separate from the real app.
final class CheckLog {
    var checks: [[String: Any]] = []
    var messages: [String] = []
    func check(_ name: String, _ ok: Bool) { checks.append(["name": name, "pass": ok]) }
    var allPass: Bool { !checks.isEmpty && checks.allSatisfy { $0["pass"] as? Bool == true } }
    func write(_ extra: [String: Any], to url: URL) {
        var report = extra
        report["checks"] = checks
        report["messages"] = messages
        report["passed"] = checks.filter { $0["pass"] as? Bool == true }.count
        report["total"] = checks.count
        report["allPass"] = allPass
        try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: url)
    }
}

func mtimeNanoseconds(_ url: URL) -> Int {
    var info = stat()
    guard stat(url.path, &info) == 0 else { return -1 }
    return info.st_mtimespec.tv_sec * 1_000_000_000 + info.st_mtimespec.tv_nsec
}

extension App {
    @MainActor func pause(_ seconds: Double = 0.15) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    @MainActor func js(_ script: String) async -> Any? { try? await reader.web.evaluateJavaScript(script) }
    /// Polls the preview until the script returns true, so a stale page load cannot pass a check.
    @MainActor func waitFor(_ script: String, timeout: Double = 6) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if (await js(script) as? Bool) == true { return true }
            await pause(0.1)
        }
        return false
    }
    @MainActor func type(_ text: String) {
        let editor = reader.editor
        let end = (editor.string as NSString).length
        editor.setSelectedRange(NSRange(location: end, length: 0))
        editor.insertText(text, replacementRange: editor.selectedRange())
    }
    @MainActor func pressReturn() {
        let editor = reader.editor
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.insertNewline(nil)
    }
    @MainActor func snapshot(_ name: String, output: URL) async {
        if let view = reader.window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + "-window.png"))
        }
        if !reader.web.isHidden, let image = try? await reader.web.takeSnapshot(configuration: nil),
           let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
            try? rep.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + "-preview.png"))
        }
    }
    @MainActor func colorMatches(_ color: NSColor?, _ rgb: UInt32) -> Bool {
        guard let c = color?.usingColorSpace(.sRGB) else { return false }
        let e = Reader.color(rgb).usingColorSpace(.sRGB)!
        return abs(c.redComponent - e.redComponent) < 0.01 && abs(c.greenComponent - e.greenComponent) < 0.01 && abs(c.blueComponent - e.blueComponent) < 0.01
    }
    @MainActor func hookMessages(_ log: CheckLog) { reader.messageSink = { log.messages.append($0) } }

    // MARK: Main editor run

    @MainActor func verifyEditor(_ fixtures: URL, output: URL) async {
        let log = CheckLog()
        hookMessages(log)
        var choices: [Int] = []
        reader.choiceHook = { title in log.messages.append("ASKED: " + title); return choices.isEmpty ? 2 : choices.removeFirst() }
        let fm = FileManager.default
        let bom = Data([0xef, 0xbb, 0xbf])
        var extra: [String: Any] = ["launchTheme": ReaderTheme.selected.rawValue, "launchZoom": reader.web.pageZoom, "bundle": Bundle.main.bundleIdentifier ?? "", "draft": reader.draftURL.path]
        do {
            try fm.createDirectory(at: fixtures, withIntermediateDirectories: true)
            try fm.createDirectory(at: output, withIntermediateDirectories: true)
            log.check("test copy uses an isolated bundle id", Bundle.main.bundleIdentifier?.hasSuffix(".editor-test") == true)
            for _ in 0..<60 where !reader.safeRenderingReady { await pause(0.1) }
            log.check("safe rendering is ready before any preview", reader.safeRenderingReady)

            // 1. Opening and switching modes never touches the file.
            let untouched = fixtures.appendingPathComponent("untouched.md")
            let untouchedBytes = Data("# Leave me alone\r\n\r\nCafé 日本語 👩🏽‍💻\r\n".utf8)
            try untouchedBytes.write(to: untouched)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000.123456)], ofItemAtPath: untouched.path)
            let untouchedTime = mtimeNanoseconds(untouched)
            reader.open(untouched)
            reader.setMode(.edit); await pause(); reader.setMode(.split); await pause(0.4); reader.setMode(.preview); await pause()
            reader.performSave()
            log.check("no-op open, mode switches and Save keep bytes", try Data(contentsOf: untouched) == untouchedBytes)
            log.check("no-op open, mode switches and Save keep mtime", mtimeNanoseconds(untouched) == untouchedTime)
            log.check("no-op open is not marked edited", reader.session?.isDirty == false && !reader.window.isDocumentEdited)
            log.check("title shows file name and Saved", reader.window.title == "untouched.md" && reader.window.subtitle == "Saved")

            // 2. BOM + CRLF + Unicode round trip with native undo and redo.
            let unicode = fixtures.appendingPathComponent("unicode.md")
            let unicodeText = "# Café 日本語 👩🏽‍💻\r\n\r\nOriginal line\r\n"
            let unicodeBytes = bom + Data(unicodeText.utf8)
            try unicodeBytes.write(to: unicode)
            reader.open(unicode)
            log.check("BOM file opens clean with BOM stripped from the text", reader.session?.isDirty == false && reader.editor.string == unicodeText && reader.usesCRLF)
            reader.setMode(.edit)
            log.check("edit mode shows the editor and hides the preview", !reader.editorScroll.isHidden && reader.web.isHidden)
            type("Edited ✅ 日本語 👩🏽‍💻"); await pause(0.2)
            pressReturn(); await pause(0.2)
            type("Second line"); await pause(0.2)
            let edited = unicodeText + "Edited ✅ 日本語 👩🏽‍💻\r\nSecond line"
            log.check("Return key in a CRLF file inserts CRLF", reader.editor.string == edited)
            log.check("edits show as unsaved (dirty dot and subtitle)", reader.window.isDocumentEdited && reader.window.subtitle.contains("Unsaved"))
            log.check("edits go to the draft, not the file", try Data(contentsOf: unicode) == unicodeBytes)
            log.check("draft checkpoint on disk holds the edit", (try? MarkdownSession(draftURL: reader.draftURL).text) == edited)
            reader.editor.breakUndoCoalescing()
            var undos = 0
            while reader.window.undoManager?.canUndo == true && undos < 20 { reader.window.undoManager?.undo(); undos += 1; await pause(0.05) }
            extra["afterUndo"] = reader.editor.string.unicodeScalars.map { $0.value < 128 ? String(Character($0)).debugDescription : String(format: "U+%04X", $0.value) }.joined(separator: " ")
            extra["undoSteps"] = undos
            extra["undoDirty"] = reader.session?.isDirty ?? false
            log.check("native undo returns to the original and clears the dirty state", reader.editor.string == unicodeText && reader.session?.isDirty == false && !reader.window.isDocumentEdited)
            while reader.window.undoManager?.canRedo == true && undos > 0 { reader.window.undoManager?.redo(); undos -= 1; await pause(0.05) }
            log.check("native redo restores the edit", reader.editor.string == edited && reader.session?.isDirty == true)
            reader.performSave()
            let savedBytes = try Data(contentsOf: unicode)
            log.check("save keeps BOM, CRLF and Unicode exactly", savedBytes == bom + Data(edited.utf8))
            log.check("after save the window is clean", reader.session?.isDirty == false && !reader.window.isDocumentEdited && reader.window.subtitle == "Saved")
            let savedTime = mtimeNanoseconds(unicode)
            reader.performSave()
            log.check("saving again without changes does not rewrite", mtimeNanoseconds(unicode) == savedTime)

            // 2b. Canonically equivalent Unicode edits still count as edits (é to e + combining accent).
            let nfc = fixtures.appendingPathComponent("nfc.md")
            let nfcBytes = Data("Caf\u{e9}\n".utf8)
            try nfcBytes.write(to: nfc)
            reader.open(nfc)
            reader.setMode(.edit)
            let accent = (reader.editor.string as NSString).range(of: "\u{e9}", options: .literal)
            reader.editor.setSelectedRange(accent)
            reader.editor.insertText("e\u{301}", replacementRange: accent); await pause(0.1)
            log.check("é to e + combining accent is a real edit", reader.session?.isDirty == true && reader.window.isDocumentEdited)
            log.check("decomposed edit reaches the draft checkpoint", (try? MarkdownSession(draftURL: reader.draftURL).text.utf8.elementsEqual("Cafe\u{301}\n".utf8)) == true)
            reader.performSave()
            log.check("decomposed edit saves exact bytes", (try? Data(contentsOf: nfc)) == Data("Cafe\u{301}\n".utf8))
            reader.open(unicode)
            reader.setMode(.edit)

            // 3. Outside change is caught before any overwrite.
            type(" local"); await pause(0.1)
            let outside = Data("# Changed in another app\n".utf8)
            try outside.write(to: unicode, options: .atomic)
            let before = log.messages.count
            reader.performSave()
            log.check("outside change blocks Save with a message", log.messages.dropFirst(before).contains { $0.contains("changed outside") })
            log.check("outside version is kept on disk", try Data(contentsOf: unicode) == outside)
            log.check("local edit stays in the draft after the conflict", (try? MarkdownSession(draftURL: reader.draftURL).text) == edited + " local" && reader.session?.isDirty == true)

            // 4. Replacing a dirty document asks first.
            choices = [2]
            reader.requestOpen(untouched)
            log.check("Cancel keeps the unsaved document", reader.fileURL == unicode && reader.editor.string == edited + " local")
            choices = [1]
            reader.requestOpen(untouched)
            log.check("Don’t Save opens the other file", reader.fileURL == untouched && reader.session?.isDirty == false)
            log.check("both choices were asked", log.messages.filter { $0.hasPrefix("ASKED: Save changes") }.count == 2)

            // 5. Save Copy leaves the original alone.
            let copySource = fixtures.appendingPathComponent("copy-source.md")
            let copySourceBytes = Data("# Copy me\n\nOriginal\n".utf8)
            try copySourceBytes.write(to: copySource)
            let copySourceTime = mtimeNanoseconds(copySource)
            reader.open(copySource)
            reader.setMode(.edit)
            type("plus a change\n"); await pause(0.1)
            let copyTarget = output.appendingPathComponent("copy-of-source.md")
            try? fm.removeItem(at: copyTarget)
            let snapshotText = reader.session!.text, snapshotBytes = reader.session!.documentData
            log.check("Save Copy writes the copy", reader.saveSnapshot(text: snapshotText, bytes: snapshotBytes, to: copyTarget, adopt: false) && (try? Data(contentsOf: copyTarget)) == snapshotBytes)
            log.check("Save Copy leaves the original bytes and mtime", try Data(contentsOf: copySource) == copySourceBytes && mtimeNanoseconds(copySource) == copySourceTime)
            log.check("Save Copy keeps editing the original with changes unsaved", reader.fileURL == copySource && reader.session?.url == copySource && reader.session?.isDirty == true)
            log.check("Save Copy onto the open file is refused", !reader.saveSnapshot(text: snapshotText, bytes: snapshotBytes, to: copySource, adopt: false) && (try? Data(contentsOf: copySource)) == copySourceBytes)
            let badName = output.appendingPathComponent("not-markdown.txt")
            log.check("Save Copy refuses a non-Markdown name", !reader.saveSnapshot(text: snapshotText, bytes: snapshotBytes, to: badName, adopt: false) && !fm.fileExists(atPath: badName.path))

            // 6. New and Save As.
            choices = [1]
            reader.requestNew()
            log.check("New starts an empty untitled document in edit mode", reader.fileURL == nil && reader.session?.draft.isNew == true && reader.mode == .edit && reader.editor.string.isEmpty && reader.window.title == "Untitled.md")
            log.check("empty new document is not dirty", reader.session?.isDirty == false)
            let newText = "# Brand new\n\nWritten on a Mac ✍️\n"
            type(newText); await pause(0.1)
            let saveAsTarget = output.appendingPathComponent("saved-as.md")
            try? fm.removeItem(at: saveAsTarget)
            log.check("Save As writes the new file", reader.saveSnapshot(text: reader.session!.text, bytes: reader.session!.documentData, to: saveAsTarget, adopt: true) && (try? Data(contentsOf: saveAsTarget)) == Data(newText.utf8))
            log.check("Save As switches to the new file and is clean", reader.fileURL == saveAsTarget && reader.session?.isDirty == false && reader.window.title == "saved-as.md")
            type("More text\n"); await pause(0.1)
            reader.performSave()
            log.check("Save after Save As updates the new file", (try? Data(contentsOf: saveAsTarget)) == Data((newText + "More text\n").utf8))

            // 7. Split mode live preview stays safe.
            reader.setMode(.split)
            log.check("split mode shows editor and preview", !reader.editorScroll.isHidden && !reader.web.isHidden)
            type("\n<script>window.PWNED=true</script>\n\n<img src=\"https://example.com/pixel.png\">\n\n![remote](https://example.com/x.png)\n\n[bad](javascript:alert(1)) [good](https://example.com)\n\n# Live heading\n")
            let live = await waitFor("[...document.querySelectorAll('h1')].some(h=>h.textContent==='Live heading')")
            log.check("split preview updates while typing", live)
            let dom = await js("JSON.stringify({scripts:document.querySelectorAll('script').length,images:document.querySelectorAll('img').length,requests:performance.getEntriesByType('resource').length,pwned:window.PWNED===true,links:[...document.querySelectorAll('a')].map(a=>a.getAttribute('href'))})") as? String ?? ""
            extra["liveDom"] = dom
            log.check("typed HTML stays text: no scripts, images or requests", dom.contains("\"scripts\":0") && dom.contains("\"images\":0") && dom.contains("\"requests\":0") && dom.contains("\"pwned\":false"))
            log.check("only http(s) links are live in the preview", dom.contains("\"links\":[\"https://example.com\"]"))
            log.check("document JavaScript is off", !reader.web.configuration.defaultWebpagePreferences.allowsContentJavaScript)
            await snapshot("split", output: output)

            // 8. An edit that cannot be kept is rolled back visibly.
            let keep = reader.editor.string
            let before2 = log.messages.count
            type(String(repeating: "a", count: MarkdownSession.maximumBytes + 1)); await pause(0.2)
            log.check("oversize edit is rejected and rolled back", reader.editor.string == keep && reader.session?.text == keep && log.messages.dropFirst(before2).contains { $0.contains("5 MB") })
            log.check("rejected edit clears undo so it cannot come back", reader.window.undoManager?.canUndo == false)
            reader.performSave()

            // 9. Theme and size are applied to the editor and remembered.
            reader.setMode(.edit)
            reader.selectTheme(.plum)
            log.check("Plum theme colors the editor", colorMatches(reader.editor.backgroundColor, 0x2d2232) && colorMatches(reader.editor.textColor, 0xf4e9df))
            log.check("theme choice saved under readerTheme", UserDefaults.standard.string(forKey: "readerTheme") == "Plum")
            reader.reset(); reader.grow()
            log.check("A+ scales the editor font with the preview", abs(reader.web.pageZoom - 1.1) < 0.001 && abs((reader.editor.font?.pointSize ?? 0) - 15.4) < 0.01)
            log.check("size saved under readerZoom", abs((UserDefaults.standard.object(forKey: "readerZoom") as? Double ?? 0) - 1.1) < 0.001)
            await snapshot("editor-plum", output: output)

            // 9b. Closing asks first, and never loses work by accident. Quitting uses the same confirmClose.
            let closing = fixtures.appendingPathComponent("closing.md")
            let closingBytes = Data("# Closing\n".utf8)
            try closingBytes.write(to: closing)
            reader.open(closing)
            reader.setMode(.edit)
            type("Not saved yet\n"); await pause(0.1)
            let unsaved = reader.editor.string
            func draftOnDisk() -> String? { try? MarkdownSession(draftURL: reader.draftURL).text }
            var closed: Bool?
            choices = [2]
            reader.confirmClose { closed = $0 }
            log.check("Cancel stops closing and keeps the draft", closed == false && reader.session?.isDirty == true && draftOnDisk() == unsaved)
            choices = [2]
            reader.window.performClose(nil); await pause(0.1)
            log.check("Cancel keeps the window open", reader.window.isVisible && reader.editor.string == unsaved)
            try outside.write(to: closing, options: .atomic)
            choices = [0]; closed = nil
            reader.confirmClose { closed = $0 }
            log.check("a failed Save stops closing and keeps both versions", closed == false && reader.session?.isDirty == true && draftOnDisk() == unsaved && (try? Data(contentsOf: closing)) == outside)
            choices = [1]; closed = nil
            reader.confirmClose { closed = $0 }
            log.check("Don’t Save clears the draft and leaves the file alone", closed == true && reader.session?.isDirty == false && draftOnDisk() == "" && (try? Data(contentsOf: closing)) == outside)
            reader.open(closing)
            reader.setMode(.edit)
            type("Saved on close\n"); await pause(0.1)
            choices = [0]
            reader.window.performClose(nil); await pause(0.2)
            log.check("Save writes the file and closes the window", !reader.window.isVisible && (try? Data(contentsOf: closing)) == outside + Data("Saved on close\n".utf8))
            reader.requestNew(); await pause(0.1)
            log.check("New after closing shows the window again", reader.window.isVisible && reader.mode == .edit && reader.session?.draft.isNew == true)

            // 10. Leave an unsaved draft and crash. The next launch must recover it.
            let crash = fixtures.appendingPathComponent("crash.md")
            let crashBytes = Data("# Crash test\r\n\r\nBefore the crash\r\n".utf8)
            try crashBytes.write(to: crash)
            reader.open(crash)
            reader.setMode(.edit)
            type("Typed just before a crash ✨"); await pause(0.2)
            extra["crashExpected"] = reader.editor.string
            try JSONSerialization.data(withJSONObject: ["text": reader.editor.string, "file": crash.path, "bytes": crashBytes.base64EncodedString()]).write(to: output.appendingPathComponent("crash-expected.json"))
            log.check("crash test file untouched before crash", try Data(contentsOf: crash) == crashBytes)
        } catch {
            log.check("editor run finished without an exception: " + error.localizedDescription, false)
        }
        extra["completed"] = true
        log.write(extra, to: output.appendingPathComponent("editor-results.json"))
        // Simulate a crash: no save, no quit handlers.
        kill(getpid(), SIGKILL)
    }

    // MARK: Second launch after the simulated crash

    @MainActor func verifyRecover(_ fixtures: URL, output: URL) async {
        let log = CheckLog()
        hookMessages(log)
        var extra: [String: Any] = ["launchTheme": ReaderTheme.selected.rawValue, "launchZoom": reader.web.pageZoom]
        do {
            let expected = try JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent("crash-expected.json"))) as! [String: String]
            let crash = URL(fileURLWithPath: expected["file"]!)
            let crashBytes = Data(base64Encoded: expected["bytes"]!)!
            log.check("theme remembered across launches", ReaderTheme.selected == .plum && reader.themePicker.titleOfSelectedItem == "Plum")
            log.check("size remembered across launches", abs(reader.web.pageZoom - 1.1) < 0.001)
            log.check("editor uses the remembered theme at launch", colorMatches(reader.editor.backgroundColor, 0x2d2232))
            log.check("draft recovered after crash", reader.documentOpen && reader.recoveredDraft && reader.editor.string == expected["text"])
            log.check("recovered draft points at its file and is marked unsaved", reader.fileURL == crash && reader.session?.isDirty == true && reader.window.isDocumentEdited && reader.window.subtitle.contains("Recovered"))
            log.check("recovered draft opens in edit mode", reader.mode == .edit)
            log.check("file untouched by crash and recovery", try Data(contentsOf: crash) == crashBytes)
            await snapshot("recovered", output: output)
            reader.performSave()
            log.check("recovered draft saves with CRLF intact", try Data(contentsOf: crash) == Data(expected["text"]!.utf8) && reader.session?.isDirty == false)
        } catch {
            log.check("recover run finished without an exception: " + error.localizedDescription, false)
        }
        log.write(extra, to: output.appendingPathComponent("recover-results.json"))
        extra.removeAll()
        NSApp.terminate(nil)
    }

    // MARK: Damaged checkpoint

    @MainActor func verifyDamaged(output: URL) async {
        let log = CheckLog()
        hookMessages(log)
        var choices: [Int] = []
        reader.choiceHook = { title in log.messages.append("ASKED: " + title); return choices.isEmpty ? 1 : choices.removeFirst() }
        let damaged = (try? Data(contentsOf: reader.draftURL)) ?? Data()
        log.check("damaged draft disables editing", reader.session == nil && reader.draftProblem != nil && !reader.editor.isEditable)
        log.check("damaged draft is not overwritten at launch", (try? Data(contentsOf: reader.draftURL)) == damaged && !damaged.isEmpty)
        choices = [1]
        reader.setMode(.edit)
        log.check("Keep Reading leaves editing off and the draft untouched", reader.mode == .preview && reader.session == nil && (try? Data(contentsOf: reader.draftURL)) == damaged)
        choices = [0]
        reader.offerDraftRecovery()
        let archives = (try? FileManager.default.contentsOfDirectory(at: reader.recoveryFolder, includingPropertiesForKeys: nil)) ?? []
        log.check("exact copy of the damaged draft is kept", archives.contains { (try? Data(contentsOf: $0)) == damaged })
        log.check("editing turns back on after the copy is kept", reader.session != nil && reader.draftProblem == nil && reader.editor.isEditable)
        reader.setMode(.edit)
        type("Fresh start"); await pause(0.1)
        log.check("new edits are checkpointed after recovery", (try? MarkdownSession(draftURL: reader.draftURL).text) == "Fresh start")
        log.write(["archives": archives.map { $0.path }], to: output.appendingPathComponent("damaged-results.json"))
        try? reader.session?.newDocument()
        NSApp.terminate(nil)
    }

    // MARK: Opened by Finder-style open event

    func verifyOpen(output: URL) {
        var done = false
        reader.ready = { [self] in
            guard !done, reader.fileURL != nil else { return }
            done = true
            Task { @MainActor in
                let dom = await js("JSON.stringify({h1:document.querySelector('h1')?.textContent,tables:document.querySelectorAll('table').length,scripts:document.querySelectorAll('script').length,images:document.querySelectorAll('img').length,requests:performance.getEntriesByType('resource').length})") as? String ?? ""
                await snapshot("open-event", output: output)
                var controls: [String] = []
                if let root = reader.window.contentView, let bar = root.subviews.first as? NSStackView {
                    for v in bar.arrangedSubviews where !v.isHidden {
                        let f = v.convert(v.bounds, to: nil)
                        let name = (v as? NSButton)?.title ?? (v as? NSTextField)?.stringValue ?? (v as? NSPopUpButton)?.titleOfSelectedItem ?? String(describing: Swift.type(of: v))
                        controls.append("\(name) @ x=\(Int(f.minX)) w=\(Int(f.width)) h=\(Int(f.height)) enabled=\((v as? NSControl)?.isEnabled ?? true)")
                    }
                }
                if let frame = reader.window.contentView?.superview {
                    try? frame.dataWithPDF(inside: frame.bounds).write(to: output.appendingPathComponent("open-event-window.pdf"))
                }
                let report: [String: Any] = ["controls": controls, "windowWidth": Int(reader.window.frame.width), "title": reader.window.title, "subtitle": reader.window.subtitle, "file": reader.fileURL?.path ?? "", "dirty": reader.window.isDocumentEdited, "mode": reader.mode.title, "dom": dom, "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? ""]
                try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("open-results.json"))
                // --hold N keeps the window up so the runner can capture the real window, title bar and controls.
                let args = CommandLine.arguments
                if let i = args.firstIndex(of: "--hold"), args.count > i + 1, let seconds = Double(args[i + 1]) {
                    if args.contains("--split") { reader.setMode(.split) }
                    await pause(seconds)
                }
                NSApp.terminate(nil)
            }
        }
    }
}
