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

// MARK: - Concepts

/// A top-to-bottom or angled gradient. Points are fractions of the layer's canvas.
struct Paint {
    let from: RGB, to: RGB
    var start = CGPoint(x: 0.5, y: 0)
    var stop = CGPoint(x: 0.5, y: 1)

    var json: [String: Any] {
        ["linear-gradient": [from.icon, to.icon],
         "orientation": ["start": ["x": start.x, "y": start.y], "stop": ["x": stop.x, "y": stop.y]]]
    }
}

struct Layer {
    let name: String
    let path: CGPath
    let light: Paint
    var dark: Paint? = nil
    /// 0 is solid; higher values let what is behind show through the glass.
    var translucency = 0.0
}

struct Concept {
    let key: String
    let title: String
    let light: Paint
    let dark: Paint
    /// Front-most first.
    let layers: [Layer]
}

func diagonal(_ from: UInt32, _ to: UInt32) -> Paint {
    Paint(from: RGB(from), to: RGB(to), start: pt(0.25, 0.2), stop: pt(0.75, 0.8))
}

func vertical(_ from: UInt32, _ to: UInt32) -> Paint { Paint(from: RGB(from), to: RGB(to)) }

/// A rounded, stroked capital R. The points are the stroke's centre line.
func letterR(left: Double, top: Double, width: Double, height: Double, stroke: Double) -> CGPath {
    let middle = top + height * 0.5
    let bowl = left + width * 0.55
    let right = left + width * 0.93
    let stem = line(width: stroke) {
        $0.move(to: pt(left, top + height))
        $0.addLine(to: pt(left, top))
        $0.addLine(to: pt(bowl, top))
        $0.addCurve(to: pt(bowl, middle), control1: pt(left + width * 1.05, top), control2: pt(left + width * 1.05, middle))
        $0.addLine(to: pt(left, middle))
    }
    let leg = line(width: stroke) {
        $0.move(to: pt(left + width * 0.48, middle))
        $0.addLine(to: pt(right, top + height))
    }
    return union([stem, leg])
}

/// A · One continuous ribbon: a trunk, and a branch that loops out into a P and flows back into it,
/// with an R at its foot.
let ribbon: Concept = {
    let width = 132.0
    let trunk = line(width: width) { $0.move(to: pt(342, 288)); $0.addLine(to: pt(342, 784)) }
    let branch = line(width: width) {
        $0.move(to: pt(342, 288))
        $0.addLine(to: pt(520, 288))
        $0.addCurve(to: pt(702, 440), control1: pt(630, 288), control2: pt(702, 350))
        $0.addCurve(to: pt(520, 592), control1: pt(702, 530), control2: pt(630, 592))
        $0.addCurve(to: pt(342, 724), control1: pt(420, 592), control2: pt(342, 640))
    }
    // The P moves up and to the left to give the R a corner of its own.
    var shrink = CGAffineTransform(a: 0.86, b: 0, c: 0, d: 0.86, tx: -22, ty: -8)
    func r(_ stroke: Double) -> CGPath { letterR(left: 574, top: 592, width: 188, height: 214, stroke: stroke) }
    // A gap around the R keeps the two letters apart.
    let gap = r(124)
    func placed(_ path: CGPath) -> CGPath { path.copy(using: &shrink)!.subtracting(gap) }
    return Concept(
        key: "ribbon", title: "A · Ribbon",
        light: vertical(0x2B2E48, 0x0E0F1B), dark: vertical(0x181924, 0x050508),
        layers: [
            Layer(name: "letter-r", path: r(72), light: diagonal(0xFFD166, 0xFF7A45)),
            Layer(name: "branch", path: placed(branch), light: diagonal(0xFF4FA3, 0x7B3FF2), translucency: 0.35),
            Layer(name: "trunk", path: placed(trunk),
                  light: Paint(from: RGB(0x19D3FF), to: RGB(0x2457FF)), translucency: 0.1),
        ])
}()

/// B · A capsule and a ring of frosted glass, overlapping into a P.
let glass: Concept = {
    let stem = CGPath(roundedRect: CGRect(x: 262, y: 220, width: 176, height: 600), cornerWidth: 88, cornerHeight: 88, transform: nil)
    let bowl = disc(pt(546, 430), 216).subtracting(disc(pt(546, 430), 78))
    return Concept(
        key: "glass", title: "B · Glass",
        light: diagonal(0x6A5BFF, 0x1E7BFF), dark: diagonal(0x251F5C, 0x071A3D),
        layers: [
            Layer(name: "bowl", path: bowl, light: vertical(0xFFFFFF, 0xD9E6FF), translucency: 0.55),
            Layer(name: "stem", path: stem, light: vertical(0x8CF5E1, 0x35C8FF), translucency: 0.25),
        ])
}()

/// C · A bold geometric P assembled from three blocks, like commits stacking up.
let blocks: Concept = {
    let stem = CGPath(roundedRect: CGRect(x: 268, y: 228, width: 150, height: 330), cornerWidth: 48, cornerHeight: 48, transform: nil)
    let foot = CGPath(roundedRect: CGRect(x: 268, y: 586, width: 150, height: 210), cornerWidth: 48, cornerHeight: 48, transform: nil)
    let bowl = CGMutablePath()
    bowl.move(to: pt(446, 228))
    bowl.addLine(to: pt(591, 228))
    bowl.addArc(center: pt(591, 393), radius: 165, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
    bowl.addLine(to: pt(446, 558))
    bowl.closeSubpath()
    return Concept(
        key: "blocks", title: "C · Blocks",
        light: vertical(0x24262F, 0x101116), dark: vertical(0x15161C, 0x050507),
        layers: [
            Layer(name: "bowl", path: bowl, light: diagonal(0xFFB340, 0xFF4D6D)),
            Layer(name: "stem", path: stem, light: vertical(0x7C8CFF, 0x4A55E8)),
            Layer(name: "foot", path: foot, light: vertical(0x4BE3A4, 0x16B8A6)),
        ])
}()

let concepts = [ribbon, glass, blocks]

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
        try write(svg(layer.path, color: "#FFFFFF", viewBox: canvas, size: canvas.size),
                  to: "\(folder)/Assets/\(layer.name).svg")
    }
    func specializations(_ light: Paint, _ dark: Paint) -> [[String: Any]] {
        [["value": light.json], ["appearance": "dark", "value": dark.json]]
    }
    // One glass group per layer so each casts its own shadow.
    let groups: [[String: Any]] = concept.layers.map { layer in
        ["layers": [["image-name": "\(layer.name).svg", "name": layer.name, "glass": true,
                     "fill-specializations": specializations(layer.light, layer.dark ?? layer.light)]],
         "shadow": ["kind": "layer-color", "opacity": 0.5],
         "specular": true,
         "blur-material": 0.5,
         "translucency": ["enabled": layer.translucency > 0, "value": layer.translucency]]
    }
    try writeJSON([
        "fill-specializations": specializations(concept.light, concept.dark),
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

let menuBarSize = CGSize(width: 19, height: 18)

/// The ribbon and its R reduced to a bold one-colour template, 18 pt tall.
let menuBarGlyph: CGPath = {
    let trunk = line(width: 3.1) { $0.move(to: pt(2.7, 2.4)); $0.addLine(to: pt(2.7, 14.4)) }
    let branch = line(width: 3.1) {
        $0.move(to: pt(2.7, 2.4))
        $0.addLine(to: pt(7.2, 2.4))
        $0.addCurve(to: pt(11.7, 5.8), control1: pt(9.9, 2.4), control2: pt(11.7, 3.8))
        $0.addCurve(to: pt(7.2, 9.2), control1: pt(11.7, 7.8), control2: pt(9.9, 9.2))
        $0.addCurve(to: pt(2.7, 13.6), control1: pt(4.6, 9.2), control2: pt(2.7, 10.8))
    }
    func r(_ stroke: Double) -> CGPath { letterR(left: 11.3, top: 10.1, width: 6.4, height: 6.7, stroke: stroke) }
    return union([union([trunk, branch]).subtracting(r(3.8)), r(2.1)])
}()

// MARK: - Main

let requested = CommandLine.arguments.dropFirst().first ?? ribbon.key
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

try write(svg(menuBarGlyph, color: "#000000", viewBox: CGRect(origin: .zero, size: menuBarSize), size: menuBarSize),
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
