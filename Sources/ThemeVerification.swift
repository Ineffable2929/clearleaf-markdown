import AppKit
import WebKit
extension App {
    @MainActor func themeLoad(_ action: () -> Void) async {
        await withCheckedContinuation { continuation in
            reader.ready = { [weak self] in self?.reader.ready = nil; continuation.resume() }
            action()
        }
    }
    @MainActor func verifyThemes(_ fixture: URL, output: URL) async {
        var results: [String: Any] = ["launchTheme": ReaderTheme.selected.rawValue, "launchZoom": reader.web.pageZoom]
        do {
            let before = try Data(contentsOf: fixture)
            let mtime = try fixture.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            await themeLoad { reader.open(fixture) }
            let zoom = reader.web.pageZoom
            var themes: [[String: Any]] = []
            for theme in ReaderTheme.allCases {
                await themeLoad { reader.selectTheme(theme) }
                NSApp.appearance = NSAppearance(named: .aqua)
                try await Task.sleep(nanoseconds: 200_000_000)
                let light = try await reader.web.evaluateJavaScript("getComputedStyle(document.body).backgroundColor") as! String
                NSApp.appearance = NSAppearance(named: .darkAqua)
                try await Task.sleep(nanoseconds: 200_000_000)
                let dark = try await reader.web.evaluateJavaScript("getComputedStyle(document.body).backgroundColor") as! String
                let expected = ["Paper":"rgb(250, 248, 241)", "Midnight":"rgb(32, 38, 41)", "Woodland":"rgb(244, 240, 227)", "Plum":"rgb(45, 34, 50)"]
                themes.append(["name":theme.rawValue,"correctPalette":theme == .system || dark == expected[theme.rawValue],"systemInteraction":theme == .system ? light != dark : light == dark,"documentPreserved":reader.source == String(data:before,encoding:.utf8) && reader.fileURL == fixture,"zoomPreserved":zoom == reader.web.pageZoom,"remembered":ReaderTheme.selected == theme])
                let image = try await reader.web.takeSnapshot(configuration:nil)
                if let tiff=image.tiffRepresentation, let rep=NSBitmapImageRep(data:tiff) { try rep.representation(using:.png,properties:[:])!.write(to:output.appendingPathComponent("theme-"+theme.rawValue+".png")) }
            }
            results["themes"] = themes
            results["sourceBytesUnchanged"] = try Data(contentsOf:fixture) == before
            results["mtimeUnchanged"] = try fixture.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate == mtime
            results["documentJavaScriptDisabled"] = !reader.web.configuration.defaultWebpagePreferences.allowsContentJavaScript
            let probe = "JSON.stringify({tables:document.querySelectorAll('table').length,code:document.querySelectorAll('pre').length,scripts:document.querySelectorAll('script').length,images:document.querySelectorAll('img').length,requests:performance.getEntriesByType('resource').length,unsafe:[...document.querySelectorAll('a')].filter(a=>!/^https?:/.test(a.href)).length})"
            results["dom"] = try await reader.web.evaluateJavaScript(probe)
            reader.grow(); reader.grow()
            results["persistedZoom"] = reader.web.pageZoom
            results["completed"] = true
        } catch { results["error"] = error.localizedDescription }
        try? JSONSerialization.data(withJSONObject:results,options:[.prettyPrinted,.sortedKeys]).write(to:output.appendingPathComponent("theme-results.json"))
        NSApp.terminate(nil)
    }
}
