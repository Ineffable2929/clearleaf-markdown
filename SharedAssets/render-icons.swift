import CoreGraphics
import ImageIO
import Foundation

// A deliberately small offline SVG renderer for this source's M/C/Z paths,
// opaque flat rects and round strokes. No network, scripts or external assets.
final class Vector: NSObject, XMLParserDelegate {
    var elements: [(String, [String: String])] = []
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        if name == "path" || name == "rect" { elements.append((name, attributes)) }
    }
}
func color(_ text: String) -> CGColor {
    let value = UInt32(text.dropFirst(), radix: 16)!
    return CGColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
}
func path(_ text: String) -> CGPath {
    let pattern = "[MCZ]|-?[0-9]+(?:\\.[0-9]+)?"
    let tokens = try! NSRegularExpression(pattern: pattern).matches(in: text, range: NSRange(text.startIndex..., in: text)).map { String(text[Range($0.range, in: text)!]) }
    let result = CGMutablePath(); var i = 0
    func point() -> CGPoint { let value = CGPoint(x: Double(tokens[i])!, y: Double(tokens[i+1])!); i += 2; return value }
    while i < tokens.count {
        let command = tokens[i]; i += 1
        switch command {
        case "M": result.move(to: point())
        case "C": let a = point(), b = point(), c = point(); result.addCurve(to: c, control1: a, control2: b)
        case "Z": result.closeSubpath()
        default: fatalError("Unsupported canonical SVG command")
        }
    }
    return result
}
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let source = try String(contentsOf: root.appendingPathComponent("SharedAssets/ClearleafLeaf.svg"), encoding: .utf8)
let appearances = [("", "#294A3C", "#F3EEDC"), ("-dark", "#202629", "#D8E6CD"), ("-tinted", "#000000", "#FFFFFF")]
for (suffix, background, ink) in appearances {
    let svg = source.replacingOccurrences(of: "#294A3C", with: background).replacingOccurrences(of: "#F3EEDC", with: ink)
    if !suffix.isEmpty { try svg.write(to: root.appendingPathComponent("SharedAssets/ClearleafLeaf" + suffix + ".svg"), atomically: true, encoding: .utf8) }
    let vector = Vector(); let parser = XMLParser(data: Data(svg.utf8)); parser.delegate = vector
    guard parser.parse() else { fatalError("Invalid canonical SVG") }
    let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 1024 * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.translateBy(x: 0, y: 1024); context.scaleBy(x: 1, y: -1)
    for (name, attributes) in vector.elements {
        if name == "rect" { context.setFillColor(color(attributes["fill"]!)); context.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024)); continue }
        let shape = path(attributes["d"]!)
        if let fill = attributes["fill"], fill != "none" { context.setFillColor(color(fill)); context.addPath(shape); context.fillPath() }
        if let stroke = attributes["stroke"] {
            context.setStrokeColor(color(stroke)); context.setLineWidth(CGFloat(Double(attributes["stroke-width"]!)!)); context.setLineCap(.round); context.addPath(shape); context.strokePath()
        }
    }
    let image = context.makeImage()!
    let destination = CGImageDestinationCreateWithURL(root.appendingPathComponent("SharedAssets/AppIcon" + suffix + "-1024.png") as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("PNG write failed") }
}
print("Rendered canonical leaf, dark and monochrome tinted icons without external dependencies.")
