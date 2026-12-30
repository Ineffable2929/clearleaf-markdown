import Foundation

@main struct EditingTests {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("clearleaf-editing-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("Unicode.markdown")
        let original = Data("\u{feff}# 日本語 👩🏽‍💻\r\n\r\nOriginal\r\n".utf8)
        try original.write(to: file)
        let checkpoint = directory.appendingPathComponent("Draft/session.json")
        let session = try MarkdownSession(draftURL: checkpoint)
        func check(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
            guard try condition() else { throw MarkdownSession.problem("FAIL: " + label) }
            print("PASS: " + label)
        }
        try session.open(text: String(data: original, encoding: .utf8)!, bytes: original, url: file, bookmark: nil)
        let modified = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        try check(!session.isDirty, "open preserves BOM and CRLF bytes")
        try session.save()
        try check(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == modified, "unchanged save does not rewrite source")
        let changed = session.text + "\r\n**Edited** 🦋\r\n"
        try session.update(changed)
        try check(try Data(contentsOf: file) == original, "draft edit never changes original")
        let recovered = try MarkdownSession(draftURL: checkpoint)
        try check(recovered.text == changed && recovered.isDirty, "interrupted editing restores full draft")
        try recovered.save()
        try check(try Data(contentsOf: file) == (Data([0xef, 0xbb, 0xbf]) + Data(changed.utf8)), "save preserves Unicode BOM and CRLF")
        try recovered.save()
        try check(!recovered.isDirty, "repeated save is idempotent")
        try recovered.update(changed + "local")
        let outside = Data("# External version\n".utf8)
        try outside.write(to: file, options: .atomic)
        do { try recovered.save(); throw MarkdownSession.problem("FAIL: expected conflict") }
        catch { try check(error.localizedDescription.contains("changed outside"), "external modification blocks save") }
        try check(try Data(contentsOf: file) == outside, "conflict retains outside version")
        try check(try MarkdownSession(draftURL: checkpoint).text == changed + "local", "conflict retains local draft")
        let before = recovered.text
        do { try recovered.update(String(repeating: "a", count: MarkdownSession.maximumBytes + 1)); throw MarkdownSession.problem("FAIL: expected size rejection") }
        catch { try check(error.localizedDescription.contains("5 MB"), "oversize edit rejected") }
        try check(recovered.text == before, "rejected edit leaves checkpoint intact")
        let corrupt = directory.appendingPathComponent("corrupt.json")
        try Data("broken".utf8).write(to: corrupt)
        do { _ = try MarkdownSession(draftURL: corrupt); throw MarkdownSession.problem("FAIL: corrupt draft accepted") }
        catch { try check(try Data(contentsOf: corrupt) == Data("broken".utf8), "corrupt checkpoint preserved") }
        let badCheckpoint = directory.appendingPathComponent("not-a-directory")
        try Data("protected".utf8).write(to: badCheckpoint)
        let blocked = try MarkdownSession(draftURL: badCheckpoint.appendingPathComponent("draft.json"))
        do { try blocked.newDocument(); throw MarkdownSession.problem("FAIL: checkpoint write unexpectedly succeeded") }
        catch { try check(!blocked.isDirty && !blocked.draft.isNew, "failed checkpoint does not accept new state") }
        let fresh = try MarkdownSession(draftURL: directory.appendingPathComponent("new.json"))
        try fresh.newDocument()
        try check(!fresh.isDirty && fresh.draft.isNew, "empty new document does not trigger an unsaved-changes guard")
        try fresh.update("# New draft\n")
        try check(try MarkdownSession(draftURL: fresh.draftURL).text == "# New draft\n", "new document recovers before export")
        let bomFile = directory.appendingPathComponent("double-bom.md")
        let doubleBOM = Data([0xef,0xbb,0xbf,0xef,0xbb,0xbf]) + Data("# BOM content\n".utf8)
        let bomSession = try MarkdownSession(draftURL: directory.appendingPathComponent("bom-draft.json"))
        try bomSession.open(text: String(data: doubleBOM, encoding: .utf8)!, bytes: doubleBOM, url: bomFile, bookmark: nil)
        try check(!bomSession.isDirty && bomSession.documentData == doubleBOM, "BOM followed by literal FEFF round-trips exactly")
        try bomSession.update(String(repeating: "a", count: MarkdownSession.maximumBytes - 3))
        try check(bomSession.documentData.count == MarkdownSession.maximumBytes, "size limit includes preserved BOM")
        do { try bomSession.update(String(repeating: "a", count: MarkdownSession.maximumBytes - 2)); throw MarkdownSession.problem("FAIL: expected BOM size rejection") }
        catch { try check(error.localizedDescription.contains("5 MB"), "BOM cannot push saved file above reader limit") }
        let plainFile = directory.appendingPathComponent("plain.md")
        let plainBytes = Data("# Plain\n".utf8)
        try plainBytes.write(to: plainFile)
        let leading = try MarkdownSession(draftURL: directory.appendingPathComponent("leading-draft.json"))
        try leading.open(text: String(data: plainBytes, encoding: .utf8)!, bytes: plainBytes, url: plainFile, bookmark: nil)
        let leadingText = "\u{feff}# Plain\n"
        try leading.update(leadingText)
        try leading.save()
        let firstSaved = try Data(contentsOf: plainFile)
        try check(String(data: firstSaved, encoding: .utf8) == leadingText && !leading.isDirty, "inserted leading FEFF survives first save in a BOM-less file")
        try leading.save()
        try check(try Data(contentsOf: plainFile) == firstSaved && !MarkdownSession(draftURL: leading.draftURL).isDirty, "leading FEFF repeated save and recovered checkpoint remain clean")
        let legacyFile = directory.appendingPathComponent("legacy.md")
        try original.write(to: legacyFile)
        let legacyCheckpoint = directory.appendingPathComponent("legacy-draft.json")
        let legacyJSON: [String: Any] = ["text": changed, "original": original.base64EncodedString(), "url": legacyFile.absoluteString, "isNew": false]
        let oldCheckpoint = try JSONSerialization.data(withJSONObject: legacyJSON)
        try oldCheckpoint.write(to: legacyCheckpoint)
        let legacy = try MarkdownSession(draftURL: legacyCheckpoint)
        try check(try Data(contentsOf: legacyCheckpoint) == oldCheckpoint && legacy.text == changed && legacy.isDirty, "legacy draft restores without rewriting its checkpoint")
        try legacy.update(changed + "continued")
        let compact = try JSONSerialization.jsonObject(with: Data(contentsOf: legacyCheckpoint)) as! [String: Any]
        try check(compact["original"] == nil && compact["originalHash"] != nil, "legacy draft migrates atomically to a compact conflict fingerprint")
        try legacy.save()
        try check(try Data(contentsOf: legacyFile) == legacy.documentData && !legacy.isDirty, "migrated draft saves against the original file fingerprint")
        let large = try MarkdownSession(draftURL: directory.appendingPathComponent("large.json"))
        let largeText = String(repeating: "a", count: 1_000_000)
        try large.open(text: largeText, bytes: Data(largeText.utf8), url: directory.appendingPathComponent("large.md"), bookmark: nil)
        try large.update(largeText + "b")
        let checkpointSize = try Data(contentsOf: large.draftURL).count
        try check(checkpointSize < 1_010_000 && MarkdownSession(draftURL: large.draftURL).text == largeText + "b", "large checkpoints retain the text without rewriting the original payload")
        let recoveredDamage = try MarkdownSession.preserveDamagedDraft(at: corrupt, archiveDirectory: directory.appendingPathComponent("Recovered Drafts"))
        try check(try Data(contentsOf: recoveredDamage.archiveURL) == Data("broken".utf8), "damaged draft recovery keeps an exact independent archive")
        try recoveredDamage.session.newDocument()
        try recoveredDamage.session.update("Recovered editing")
        try check(try MarkdownSession(draftURL: corrupt).text == "Recovered editing", "editing resumes after confirmed damaged-draft preservation")
        let damagedAgain = directory.appendingPathComponent("damaged-again.json")
        try Data("keep this".utf8).write(to: damagedAgain)
        do {
            _ = try MarkdownSession.preserveDamagedDraft(at: damagedAgain, archiveDirectory: badCheckpoint)
            throw MarkdownSession.problem("FAIL: expected archive failure")
        } catch { try check(try Data(contentsOf: damagedAgain) == Data("keep this".utf8), "failed recovery archive leaves damaged checkpoint untouched") }
        print("All editing tests passed. Fixtures: \(directory.path)")
    }
}
