import CoreGraphics
// Run from rust/ with swift design/render-icons.swift on macOS.
import Foundation
import ImageIO
import UniformTypeIdentifiers

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
  let rgb = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
  return CGColor(colorSpace: space, components: rgb + [alpha])!
}

func render(_ size: Int, menu: Bool = false, to url: URL) throws {
  let pixels = max(1024, size)
  let c = CGContext(
    data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
    bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  c.translateBy(x: 0, y: CGFloat(pixels))
  let scale = CGFloat(pixels) / 1024
  c.scaleBy(x: scale, y: -scale)
  func gradient(
    _ path: CGPath, _ colors: [Int], _ a: CGPoint, _ b: CGPoint,
    shadow: Bool = false, rim: CGFloat = 0
  ) {
    c.saveGState()
    if shadow {
      c.setShadow(offset: CGSize(width: 0, height: -16), blur: 27, color: color(0x020323, 0.65))
      c.addPath(path)
      c.setFillColor(color(colors.last!))
      c.fillPath()
      c.setShadow(offset: .zero, blur: 0, color: nil)
    }
    c.addPath(path)
    c.clip()
    let g = CGGradient(
      colorsSpace: space, colors: colors.map { color($0) } as CFArray, locations: nil)!
    c.drawLinearGradient(
      g, start: a, end: b, options: [.drawsAfterEndLocation, .drawsBeforeStartLocation])
    if rim > 0 {
      c.addPath(path)
      c.setStrokeColor(color(0xffffff, 0.32))
      c.setLineWidth(rim)
      c.strokePath()
    }
    c.restoreGState()
  }
  func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
  func disc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r), transform: nil)
  }
  func line(_ a: CGPoint, _ b: CGPoint, _ width: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.move(to: a)
    path.addLine(to: b)
    return path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
  }
  if menu {
    c.translateBy(x: -256, y: -256)
    c.scaleBy(x: 1.5, y: 1.5)
  } else {
    let tile = CGMutablePath()
    tile.move(to: p(512, 100))
    tile.addLine(to: p(630, 100))
    tile.addCurve(to: p(924, 394), control1: p(858, 100), control2: p(924, 166))
    tile.addLine(to: p(924, 630))
    tile.addCurve(to: p(630, 924), control1: p(924, 858), control2: p(858, 924))
    tile.addLine(to: p(394, 924))
    tile.addCurve(to: p(100, 630), control1: p(166, 924), control2: p(100, 858))
    tile.addLine(to: p(100, 394))
    tile.addCurve(to: p(394, 100), control1: p(100, 166), control2: p(166, 100))
    tile.closeSubpath()
    gradient(
      tile, [0x444d8e, 0x1a214b, 0x0a0d26, 0x261847], p(340, 100), p(650, 924), shadow: true, rim: 6
    )
  }
  let small = menu || size <= 32
  let width: CGFloat = menu ? 70 : 82
  func radialPath(_ x: CGFloat, _ y: CGFloat, count: Int, profile: [(CGFloat, CGFloat)]) -> CGPath {
    let path = CGMutablePath()
    for i in 0..<count {
      for (offset, radius) in profile {
        let angle = (CGFloat(i) + offset) * 2 * .pi / CGFloat(count)
        let point = p(x + radius * cos(angle), y + radius * sin(angle))
        if path.isEmpty { path.move(to: point) } else { path.addLine(to: point) }
      }
    }
    path.closeSubpath()
    return path
  }
  func cog(_ x: CGFloat) -> CGPath {
    let outer: CGFloat = small ? 85 : 78
    let root: CGFloat = small ? 56 : 59
    return radialPath(x, 679, count: small ? 6 : 8,
                      profile: [(-0.31, root), (-0.20, outer), (0.20, outer), (0.31, root)])
  }
  func hex(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> CGPath {
    radialPath(x, y, count: 6, profile: [(0, radius)])
  }
  func bowl(_ x: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.move(to: p(x, 327))
    path.addLine(to: p(x + 105, 327))
    path.addCurve(to: p(x + 105, 529), control1: p(x + 249, 327), control2: p(x + 249, 529))
    path.addLine(to: p(x, 529))
    return path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
  }
  let pStem = line(p(247, 327), p(247, 679), width)
  let rStem = line(p(565, 327), p(565, 697), width)
  let leg = line(p(650, 529), p(777, 679), width)
  let left = cog(247)
  let right = cog(777)
  if menu {
    for path in [pStem, bowl(247), rStem, bowl(565), leg, left, right] {
      c.addPath(path)
      c.fillPath()
    }
    c.setBlendMode(.clear)
  } else {
    gradient(pStem, [0x1189ae, 0x7cfff4, 0xe1fffd], p(247, 345), p(247, 670), shadow: true, rim: 4)
    gradient(left, [0x86fafa, 0xffffff], p(247, 617), p(247, 741), shadow: true, rim: 5)
    gradient(bowl(247), [0x62ffdf, 0x21d9ff, 0x448aff, 0x8750ff, 0xdd72ff],
             p(300, 285), p(384, 574), shadow: true, rim: 4)
    gradient(rStem, [0x752aba, 0xff67ac, 0xff9269], p(565, 345), p(565, 735), shadow: true, rim: 4)
    gradient(leg, [0xbd2359, 0xff5655, 0xffab36], p(650, 545), p(767, 675), shadow: true, rim: 4)
    gradient(right, [0xff7650, 0xffda57], p(747, 620), p(807, 738), shadow: true, rim: 5)
    gradient(bowl(565), [0xb58aff, 0xe766ff, 0xff569b, 0xff8053],
             p(616, 285), p(702, 574), shadow: true, rim: 4)
  }
  for x: CGFloat in [247, 565] {
    for y: CGFloat in [327, 529] {
      if !small {
        gradient(hex(x, y + 3, 30), [0x384365, 0x141837], p(x, y - 25), p(x, y + 32))
        gradient(hex(x, y, 28), [0xffffff, 0xd6e7ff, 0x889ac4],
                 p(x - 8, y - 25), p(x + 8, y + 25), rim: 3)
      }
      c.setFillColor(color(0x202849))
      c.addPath(hex(x, y, small ? 19 : 13))
      c.fillPath()
    }
  }
  c.setFillColor(color(0x101433))
  for x: CGFloat in [247, 777] {
    c.addPath(disc(x, 679, small ? 32 : 27))
    c.fillPath()
  }
  let out = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  out.interpolationQuality = .high
  out.draw(c.makeImage()!, in: CGRect(x: 0, y: 0, width: size, height: size))
  let dest = CGImageDestinationCreateWithURL(
    url as CFURL, UTType.png.identifier as CFString, 1, nil)!
  CGImageDestinationAddImage(dest, out.makeImage()!, nil)
  precondition(CGImageDestinationFinalize(dest))
}

let fm = FileManager.default
let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".iconset")
try fm.createDirectory(at: folder, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: folder) }
for points in [16, 32, 128, 256, 512] {
  for factor in [1, 2] {
    let suffix = factor == 2 ? "@2x" : ""
    try render(
      points * factor, to: folder.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
  }
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", folder.path, "-o", "assets/PRimeRust.icns"]
try tool.run()
tool.waitUntilExit()
precondition(tool.terminationStatus == 0)
try render(38, menu: true, to: URL(fileURLWithPath: "assets/menu-bar-glyph.png"))
