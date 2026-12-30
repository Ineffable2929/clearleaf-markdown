import Foundation
import JavaScriptCore

final class Renderer {
    let context = JSContext()!
    let css: String
    init() {
        let resources = Bundle.main.resourceURL!
        css = try! String(contentsOf: resources.appendingPathComponent("style.css"), encoding:.utf8)
        for name in ["marked.umd.js", "render.js"] {
            context.evaluateScript(try! String(contentsOf:resources.appendingPathComponent(name), encoding:.utf8))
        }
    }
    func body(_ source:String) throws -> String {
        context.exception = nil
        let result = context.objectForKeyedSubscript("renderMarkdown")!.call(withArguments:[source])
        guard context.exception == nil, let html = result?.toString() else { throw NSError(domain:"Clearleaf",code:1,userInfo:[NSLocalizedDescriptionKey:"This Markdown could not be rendered."]) }
        return html
    }
    func page(_ source:String) throws -> String {
        return "<!doctype html><html data-theme='\(ReaderTheme.selected.rawValue.lowercased())'><head><meta charset='utf-8'><meta name='viewport' content='width=device-width,initial-scale=1'><meta http-equiv='Content-Security-Policy' content=\"default-src 'none'; style-src 'unsafe-inline'; script-src 'none'; img-src 'none'; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'\"><style>\(css) body{font-size:calc(19px * \(UserDefaults.standard.object(forKey: "readerZoom") as? Double ?? 1))} @media(max-width:600px){body{font-size:calc(18px * \(UserDefaults.standard.object(forKey: "readerZoom") as? Double ?? 1))}}</style></head><body><main>\(try body(source))</main></body></html>"
    }
}

