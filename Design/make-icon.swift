// Generates PRime's artwork from code. Run from the repository root:
//
//     swift Design/make-icon.swift              # uses the default concept
//     swift Design/make-icon.swift confluence   # or switch to another one
//
// Writes PRime/AppIcon.icon (Icon Composer document), the in-app and menu bar
// image sets, and the preview PNGs in docs/. Needs Xcode with Icon Composer.

import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - Geometry (1024 × 1024 canvas, y pointing down)

struct RGB {
    let r, g, b: Double
    init(_ hex: UInt32) {
        r = Double(hex >> 16 & 0xFF) / 255
        g = Double(hex >> 8 & 0xFF) / 255
        b = Double(hex & 0xFF) / 255
    }
    var hex: String { String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())) }
    var icon: String { String(format: "srgb:%.5f,%.5f,%.5f,1.00000", r, g, b) }
}

func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

func line(width: Double, _ build: (CGMutablePath) -> Void) -> CGPath {
    let path = CGMutablePath()
    build(path)
    return path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
}

func disc(_ c: CGPoint, _ r: Double) -> CGPath {
    CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r), transform: nil)
}

func union(_ paths: [CGPath]) -> CGPath {
    paths.dropFirst().reduce(paths[0]) { $0.union($1) }
}

/// A commit: a disc with a hole, cut out of whatever line runs into it.
func punched(_ lines: [CGPath], nodes: [CGPoint], radius: Double, hole: Double) -> CGPath {
    var shape = union(lines + nodes.map { disc($0, radius) })
    for node in nodes { shape = shape.subtracting(disc(node, hole)) }
    return shape
}

/// The mathematical prime mark (′): a tapered, slanted tick.
func prime(at c: CGPoint, scale: Double = 1) -> CGPath {
    let top = pt(c.x + 30 * scale, c.y - 66 * scale)
    let bottom = pt(c.x - 30 * scale, c.y + 66 * scale)
    let (wide, narrow) = (46 * scale, 19 * scale)
    let angle = atan2(bottom.y - top.y, bottom.x - top.x)
    let path = CGMutablePath()
    path.addArc(center: top, radius: wide, startAngle: angle + .pi / 2, endAngle: angle - .pi / 2, clockwise: false)
    path.addArc(center: bottom, radius: narrow, startAngle: angle - .pi / 2, endAngle: angle + .pi / 2, clockwise: false)
    path.closeSubpath()
    return path
}

// MARK: - Concepts

struct Layer {
    let name: String
    let path: CGPath
    let color: RGB
}

struct Concept {
    let key: String
    let title: String
    /// Background gradient, top then bottom.
    let light: (RGB, RGB)
    let dark: (RGB, RGB)
    /// Front-most first.
    let layers: [Layer]
}

/// A · The letter P drawn as a branch that leaves the trunk and merges back, followed by a prime.
let branchP: Concept = {
    let (x, top, merge, bottom) = (302.0, 250.0, 534.0, 754.0)
    let radius = (merge - top) / 2
    let turn = 466.0
    let trunk = line(width: 82) { $0.move(to: pt(x, top)); $0.addLine(to: pt(x, bottom)) }
    let bowl = line(width: 82) {
        $0.move(to: pt(x, top))
        $0.addLine(to: pt(turn, top))
        $0.addArc(center: pt(turn, top + radius), radius: radius, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
        $0.addLine(to: pt(x, merge))
    }
    return Concept(
        key: "branch-p", title: "A · Branch P",
        light: (RGB(0x3D9BFF), RGB(0x0A55D6)), dark: (RGB(0x1D3A6B), RGB(0x0A1328)),
        layers: [
            Layer(name: "prime", path: prime(at: pt(734, 256)), color: RGB(0xFFC93C)),
            Layer(name: "branch", path: punched([trunk, bowl], nodes: [pt(x, merge), pt(x, bottom)], radius: 82, hole: 34),
                  color: RGB(0xFFFFFF)),
        ])
}()

/// B · Two branches flowing into one.
let confluence: Concept = {
    let main = line(width: 80) { $0.move(to: pt(366, 262)); $0.addLine(to: pt(366, 762)) }
    let feature = line(width: 80) {
        $0.move(to: pt(672, 762))
        $0.addLine(to: pt(672, 672))
        $0.addCurve(to: pt(366, 358), control1: pt(672, 492), control2: pt(366, 538))
    }
    let trunk = punched([main], nodes: [pt(366, 262), pt(366, 762)], radius: 90, hole: 38)
    let branch = punched([feature], nodes: [pt(672, 762)], radius: 90, hole: 38).subtracting(disc(pt(366, 262), 104))
    return Concept(
        key: "confluence", title: "B · Confluence",
        light: (RGB(0x8B6CFF), RGB(0x3A2FB8)), dark: (RGB(0x332A66), RGB(0x120E2B)),
        layers: [
            Layer(name: "prime", path: prime(at: pt(690, 308), scale: 1.2), color: RGB(0xFFC93C)),
            Layer(name: "trunk", path: trunk, color: RGB(0xFFFFFF)),
            Layer(name: "feature", path: branch.subtracting(trunk), color: RGB(0x6FF0C8)),
        ])
}()

/// C · Three colourful branches converging on one reviewed commit.
let converge: Concept = {
    let target = pt(512, 330)
    func branch(from x: Double) -> CGPath {
        let path = line(width: 66) {
            $0.move(to: pt(x, 756))
            $0.addCurve(to: target, control1: pt(x, 540), control2: pt(512, 566))
        }
        return punched([path], nodes: [pt(x, 756)], radius: 74, hole: 30).subtracting(disc(target, 146))
    }
    let middle = branch(from: 512)
    let head = punched([disc(target, 122)], nodes: [target], radius: 122, hole: 52)
    return Concept(
        key: "converge", title: "C · Converge",
        light: (RGB(0x3A3F52), RGB(0x151824)), dark: (RGB(0x23252F), RGB(0x08090D)),
        layers: [
            Layer(name: "head", path: head, color: RGB(0xFFFFFF)),
            Layer(name: "middle", path: middle, color: RGB(0x3E9BFF)),
            Layer(name: "left", path: branch(from: 276).subtracting(middle), color: RGB(0x45D483)),
            Layer(name: "right", path: branch(from: 748).subtracting(middle), color: RGB(0xFF7A66)),
        ])
}()

let concepts = [branchP, confluence, converge]

// MARK: - SVG

func svgData(_ path: CGPath) -> String {
    var d: [String] = []
    func f(_ p: CGPoint) -> String { String(format: "%.2f %.2f", p.x, p.y) }
    path.applyWithBlock { element in
        let e = element.pointee
        switch e.type {
        case .moveToPoint: d.append("M\(f(e.points[0]))")
        case .addLineToPoint: d.append("L\(f(e.points[0]))")
        case .addQuadCurveToPoint: d.append("Q\(f(e.points[0])) \(f(e.points[1]))")
        case .addCurveToPoint: d.append("C\(f(e.points[0])) \(f(e.points[1])) \(f(e.points[2]))")
        case .closeSubpath: d.append("Z")
        @unknown default: break
        }
    }
    return d.joined()
}

func svg(_ path: CGPath, color: String, viewBox: CGRect, size: CGSize) -> String {
    """
    <svg xmlns="http://www.w3.org/2000/svg" width="\(Int(size.width))" height="\(Int(size.height))" viewBox="\(viewBox.minX) \(viewBox.minY) \(viewBox.width) \(viewBox.height)">
    <path fill="\(color)" d="\(svgData(path.normalized(using: .winding)))"/>
    </svg>

    """
}

// MARK: - Files

let files = FileManager.default

func write(_ text: String, to path: String) throws {
    let url = URL(fileURLWithPath: path)
    try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url, atomically: true, encoding: .utf8)
}

func writeJSON(_ object: Any, to path: String) throws {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    try write(String(decoding: data, as: UTF8.self) + "\n", to: path)
}

func context(_ width: Int, _ height: Int) -> CGContext {
    CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
              space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

/// Redraws into a fresh bitmap and writes a PNG that carries pixels only.
func writePNG(_ image: CGImage, to path: String) throws {
    let canvas = context(image.width, image.height)
    canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, canvas.makeImage()!, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }

    // ImageIO still adds an eXIf chunk; keep only what is needed to decode the pixels and colours.
    let source = data as Data
    var clean = source.prefix(8)
    var offset = 8
    while offset + 12 <= source.count {
        let length = source[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
        let type = String(decoding: source[offset + 4..<offset + 8], as: UTF8.self)
        if ["IHDR", "sRGB", "IDAT", "IEND"].contains(type) { clean.append(source[offset..<offset + length + 12]) }
        offset += length + 12
    }
    let url = URL(fileURLWithPath: path)
    try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try clean.write(to: url)
}

// MARK: - Icon Composer document

func writeIcon(_ concept: Concept, to folder: String) throws {
    try? files.removeItem(atPath: folder)
    let canvas = CGRect(x: 0, y: 0, width: 1024, height: 1024)
    for layer in concept.layers {
        try write(svg(layer.path, color: layer.color.hex, viewBox: canvas, size: canvas.size),
                  to: "\(folder)/Assets/\(layer.name).svg")
    }
    func gradient(_ colors: (RGB, RGB)) -> [String: Any] {
        ["linear-gradient": [colors.0.icon, colors.1.icon],
         "orientation": ["start": ["x": 0.5, "y": 0], "stop": ["x": 0.5, "y": 1]]]
    }
    // One glass group per layer so each casts its own shadow.
    let groups: [[String: Any]] = concept.layers.map { layer in
        ["layers": [["image-name": "\(layer.name).svg", "name": layer.name, "glass": true]],
         "shadow": ["kind": "neutral", "opacity": 0.5],
         "specular": true,
         "translucency": ["enabled": false, "value": 0.5]]
    }
    try writeJSON([
        "fill-specializations": [
            ["value": gradient(concept.light)],
            ["appearance": "dark", "value": gradient(concept.dark)],
        ],
        "groups": groups,
        "supported-platforms": ["squares": ["macOS"]],
    ] as [String: Any], to: "\(folder)/icon.json")
}

// MARK: - Rendering through Icon Composer

func run(_ tool: String, _ arguments: [String]) throws -> String {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = pipe
    try process.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
    return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

let developer = try run("/usr/bin/xcode-select", ["--print-path"])
let ictool = developer + "/../Applications/Icon Composer.app/Contents/Executables/ictool"
let scratch = files.temporaryDirectory.appendingPathComponent("prime-icon-\(UUID().uuidString)").path
try files.createDirectory(atPath: scratch, withIntermediateDirectories: true)

/// The finished icon exactly as the system draws it: shape, margins, glass and shadow.
func render(_ concept: Concept, dark: Bool, pixels: Int) throws -> CGImage {
    let document = "\(scratch)/\(concept.key).icon"
    try writeIcon(concept, to: document)
    let output = "\(scratch)/\(concept.key)-\(dark)-\(pixels).png"
    _ = try run(ictool, [document, "--export-image", "--output-file", output, "--platform", "macOS",
                         "--rendition", dark ? "Dark" : "Default",
                         "--width", "\(pixels)", "--height", "\(pixels)", "--scale", "1"])
    let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: output) as CFURL, nil)!
    return CGImageSourceCreateImageAtIndex(source, 0, nil)!
}

func comparisonSheet(chosen: Concept) throws -> CGImage {
    let (width, row, header) = (1500, 400, 20)
    let canvas = context(width, row * concepts.count + header * 2)
    let height = canvas.height
    func fill(_ rect: CGRect, _ color: RGB) {
        canvas.setFillColor(red: color.r, green: color.g, blue: color.b, alpha: 1)
        canvas.fill(rect)
    }
    func label(_ text: String, x: Double, y: Double, size: Double, color: RGB) {
        let string = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .semibold),
            .foregroundColor: NSColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: 1),
        ])
        canvas.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(string), canvas)
    }
    fill(CGRect(x: 0, y: 0, width: width / 2, height: height), RGB(0xECECF0))
    fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height), RGB(0x1C1C1F))
    for (index, concept) in concepts.enumerated() {
        let base = Double(height - header - row * (index + 1))
        for (column, dark) in [false, true].enumerated() {
            let left = Double(column * width / 2)
            let ink = dark ? RGB(0xF2F2F4) : RGB(0x1C1C1F)
            let name = concept.title + (concept.key == chosen.key ? "  (in use)" : "")
            label("\(name) — \(dark ? "dark" : "light")", x: left + 40, y: base + 355, size: 24, color: ink)
            canvas.draw(try render(concept, dark: dark, pixels: 320), in: CGRect(x: left + 30, y: base + 20, width: 320, height: 320))
            var x = left + 380
            for size in [128, 64, 32, 16] {
                canvas.draw(try render(concept, dark: dark, pixels: size),
                            in: CGRect(x: x, y: base + 180 - Double(size) / 2, width: Double(size), height: Double(size)))
                label("\(size)", x: x + Double(size) / 2 - 9, y: base + 80, size: 14, color: ink)
                x += Double(size) + 30
            }
        }
    }
    return canvas.makeImage()!
}

// MARK: - Menu bar glyph

/// Concept A reduced to a one-colour, 18 pt template: heavier strokes, solid commits.
let menuBarGlyph: CGPath = {
    let trunk = line(width: 2) { $0.move(to: pt(4.5, 3.5)); $0.addLine(to: pt(4.5, 14.5)) }
    let bowl = line(width: 2) {
        $0.move(to: pt(4.5, 3.5))
        $0.addLine(to: pt(7.75, 3.5))
        $0.addArc(center: pt(7.75, 6.75), radius: 3.25, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
        $0.addLine(to: pt(4.5, 10))
    }
    let tick = prime(at: pt(15, 4.5), scale: 0.032)
    return union([trunk, bowl, disc(pt(4.5, 10), 1.9), disc(pt(4.5, 14.5), 2.2), tick])
}()

// MARK: - Main

let requested = CommandLine.arguments.dropFirst().first ?? branchP.key
guard let chosen = concepts.first(where: { $0.key == requested }) else {
    print("Unknown concept '\(requested)'. Choose one of: \(concepts.map(\.key).joined(separator: ", "))")
    exit(1)
}

let catalog = "PRime/Assets.xcassets"
try writeIcon(chosen, to: "PRime/AppIcon.icon")

let info: [String: Any] = ["author": "xcode", "version": 1]

// The app icon as an ordinary image, for use inside the interface.
var images: [[String: Any]] = []
for dark in [false, true] {
    for scale in [1, 2] {
        let name = "app-mark-\(dark ? "dark" : "light")@\(scale)x.png"
        try writePNG(try render(chosen, dark: dark, pixels: 128 * scale), to: "\(catalog)/AppMark.imageset/\(name)")
        var entry: [String: Any] = ["filename": name, "idiom": "universal", "scale": "\(scale)x"]
        if dark { entry["appearances"] = [["appearance": "luminosity", "value": "dark"]] }
        images.append(entry)
    }
}
try writeJSON(["images": images, "info": info], to: "\(catalog)/AppMark.imageset/Contents.json")

try write(svg(menuBarGlyph, color: "#000000", viewBox: CGRect(x: 0, y: 0, width: 18, height: 18), size: CGSize(width: 18, height: 18)),
          to: "\(catalog)/MenuBarGlyph.imageset/menu-bar-glyph.svg")
try writeJSON([
    "images": [["filename": "menu-bar-glyph.svg", "idiom": "universal"]],
    "info": info,
    "properties": ["preserves-vector-representation": true, "template-rendering-intent": "template"],
], to: "\(catalog)/MenuBarGlyph.imageset/Contents.json")

try writePNG(try render(chosen, dark: false, pixels: 256), to: "docs/icon.png")
try writePNG(try render(chosen, dark: true, pixels: 256), to: "docs/icon-dark.png")
try writePNG(try comparisonSheet(chosen: chosen), to: "docs/icon-concepts.png")
try? files.removeItem(atPath: scratch)
print("Generated artwork for '\(chosen.key)'.")
