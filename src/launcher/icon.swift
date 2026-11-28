// Draws the layers of the app icons at build time, so the icon lives in the repository as code
// (docs/images only holds previews for the README).
//
//   swift icon.swift launcher|helper <output folder>
//   swift icon.swift launcher|helper <output.iconset> flat    (fallback, see the end of the file)
//
// It writes four transparent 1024 x 1024 images, which src/Makefile puts into a layered
// Liquid Glass icon (icon.json) and compiles with actool:
//   plate.png     a red square with rough, hand-cut edges
//   shadows.png   three faint darker shapes on the plate (a diagonal band and two corner
//                 notches, echoing the layout of the game's emblem)
//   marks.png     the shapes cut through the plate: a play triangle over a progress bar
//                 (launcher), or three heat waves over a base line (helper, the tool that warms
//                 the shader caches). The system recolours this layer per appearance.
//   inner.png     a small shadow inside the marks, so they read as cut into the plate
//
// Coordinates are on a 1024-point canvas whose icon area is 100...924; that area is scaled up to
// fill the image, because the system adds the rounded icon shape and its margins itself.
import AppKit

let arguments = CommandLine.arguments
let flat = arguments.count == 4 && arguments[3] == "flat"
guard arguments.count == 3 || flat, ["launcher", "helper"].contains(arguments[1]) else {
    FileHandle.standardError.write("usage: icon.swift launcher|helper <output folder> [flat]\n".data(using: .utf8)!)
    exit(2)
}
let kind = arguments[1]
let output = URL(fileURLWithPath: arguments[2])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// A square with slightly irregular, hand-cut edges (the same every time: fixed seed).
func roughSquare(_ rect: CGRect, jitter: CGFloat, seed: UInt64) -> CGPath {
    var state = seed
    func noise() -> CGFloat { // small deterministic generator, range -1...1
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat((state >> 33) % 2001) / 1000 - 1
    }
    let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                   CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
    let path = CGMutablePath()
    for side in 0..<4 {
        let a = corners[side], b = corners[(side + 1) % 4]
        for step in 0..<14 {
            let t = CGFloat(step) / 14
            // Jitter is perpendicular to the edge; corners get a little less so they stay square.
            let amount = jitter * (step == 0 ? 0.4 : 1) * noise()
            let dx = b.x - a.x, dy = b.y - a.y
            let length = (dx * dx + dy * dy).squareRoot()
            let point = CGPoint(x: a.x + dx * t - dy / length * amount, y: a.y + dy * t + dx / length * amount)
            if side == 0 && step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
    }
    path.closeSubpath()
    return path
}

let rough = roughSquare(CGRect(x: 196, y: 196, width: 632, height: 632), jitter: 9, seed: kind == "launcher" ? 570 : 571)

func drawPlate(_ ctx: CGContext) {
    // Lit from the upper left.
    ctx.addPath(rough)
    ctx.clip()
    let red = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [color(0xC1272D), color(0x8E1616)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(red, start: CGPoint(x: 196, y: 828), end: CGPoint(x: 828, y: 196), options: [])
}

func drawShadows(_ ctx: CGContext) {
    ctx.addPath(rough)
    ctx.clip()
    let shapes: [[CGPoint]] = [
        [CGPoint(x: 280, y: 702), CGPoint(x: 372, y: 695), CGPoint(x: 740, y: 421), CGPoint(x: 719, y: 336), CGPoint(x: 632, y: 315)],
        [CGPoint(x: 579, y: 688), CGPoint(x: 691, y: 698), CGPoint(x: 674, y: 596)],
        [CGPoint(x: 330, y: 435), CGPoint(x: 284, y: 333), CGPoint(x: 428, y: 326)],
    ]
    // Spread over the plate (scaled about its centre), leaving a margin to its edges.
    func spread(_ p: CGPoint) -> CGPoint { CGPoint(x: 512 + (p.x - 512) * 1.18, y: 512 + (p.y - 512) * 1.18) }
    // Soft edges from a blurred copy underneath; one layer so fill and outline do not add up.
    ctx.setShadow(offset: .zero, blur: 18, color: color(0x000000, 0.30))
    ctx.setAlpha(0.24)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.setFillColor(color(0x000000))
    for points in shapes {
        ctx.move(to: spread(points[0]))
        for point in points.dropFirst() { ctx.addLine(to: spread(point)) }
        ctx.closePath()
    }
    // Fill plus a round-joined outline of the same colour gives rounded corners.
    ctx.setStrokeColor(color(0x000000))
    ctx.setLineJoin(.round)
    ctx.setLineWidth(34)
    ctx.drawPath(using: .fillStroke)
    ctx.endTransparencyLayer()
}

func drawMarks(_ ctx: CGContext, _ hex: UInt32) {
    ctx.setFillColor(color(hex))
    ctx.setStrokeColor(color(hex))
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)
    if kind == "launcher" {
        // Play triangle (corners rounded by the stroke) close above a slim progress bar. Together
        // they are centred on the plate; the bar has the size and place of the helper's base line.
        let triangle = CGMutablePath()
        triangle.move(to: CGPoint(x: 420, y: 693))
        triangle.addLine(to: CGPoint(x: 420, y: 433))
        triangle.addLine(to: CGPoint(x: 645, y: 563))
        triangle.closeSubpath()
        ctx.addPath(triangle)
        ctx.setLineWidth(56)
        ctx.drawPath(using: .fillStroke)
        let bar = CGRect(x: 291, y: 303, width: 442, height: 42)
        ctx.addPath(CGPath(roundedRect: bar.insetBy(dx: 5, dy: 5), cornerWidth: 16, cornerHeight: 16, transform: nil))
        ctx.setLineWidth(10)
        ctx.strokePath()
        let filled = CGRect(x: bar.minX, y: bar.minY, width: bar.width * 0.64, height: bar.height)
        ctx.addPath(CGPath(roundedRect: filled, cornerWidth: 21, cornerHeight: 21, transform: nil))
        ctx.fillPath()
    } else {
        // Three heat waves over a base line, centred on the plate.
        ctx.setLineWidth(46)
        for x in [372.0, 512.0, 652.0] {
            let wave = CGMutablePath()
            wave.move(to: CGPoint(x: x, y: 387))
            wave.addCurve(to: CGPoint(x: x, y: 547), control1: CGPoint(x: x - 80, y: 440), control2: CGPoint(x: x + 80, y: 494))
            wave.addCurve(to: CGPoint(x: x, y: 707), control1: CGPoint(x: x - 80, y: 600), control2: CGPoint(x: x + 80, y: 654))
            ctx.addPath(wave)
        }
        ctx.strokePath()
        ctx.move(to: CGPoint(x: 312, y: 315))
        ctx.addLine(to: CGPoint(x: 712, y: 315))
        ctx.setLineWidth(42)
        ctx.strokePath()
    }
}

/// A 1024 x 1024 bitmap whose drawing area is the icon area of the canvas (100...924) scaled up.
func canvas(gray: Bool = false) -> CGContext {
    let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                        space: gray ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: (gray ? CGImageAlphaInfo.none : CGImageAlphaInfo.premultipliedLast).rawValue)!
    if gray {
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
    }
    ctx.translateBy(x: 512, y: 512)
    ctx.scaleBy(x: 1024.0 / 824, y: 1024.0 / 824)
    ctx.translateBy(x: -512, y: -512)
    return ctx
}

func save(_ image: CGImage, _ name: String) throws {
    let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
    try png.write(to: output.appendingPathComponent("\(name).png"))
}

let plate = canvas()
drawPlate(plate)

let shadows = canvas()
drawShadows(shadows)

let marks = canvas()
drawMarks(marks, 0x0A0606)

// The inner shadow is its own layer because the system recolours the marks layer per appearance,
// which would wipe out any shading drawn into it.
// 1. A grey mask: white where the marks are.
let mask = canvas(gray: true)
drawMarks(mask, 0xFFFFFF)
// 2. The opposite shape: opaque everywhere except the marks.
let around = canvas()
around.setFillColor(color(0x000000))
around.fill(CGRect(x: -200, y: -200, width: 1424, height: 1424))
around.setBlendMode(.destinationOut)
drawMarks(around, 0x0A0606)
// 3. Draw that opposite shape with a soft shadow, but only let it show inside the marks: the
//    shadow of the surrounding plate falls a little way into each cut.
let inner = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let full = CGRect(x: 0, y: 0, width: 1024, height: 1024)
inner.clip(to: full, mask: mask.makeImage()!)
inner.setShadow(offset: CGSize(width: 0, height: -9), blur: 16, color: color(0x000000, 0.60))
inner.draw(around.makeImage()!, in: full)

let layers = [("plate", plate.makeImage()!), ("shadows", shadows.makeImage()!), ("marks", marks.makeImage()!), ("inner", inner.makeImage()!)]
if !flat {
    for (name, image) in layers { try save(image, name) }
    exit(0)
}

// Fallback for build machines whose Xcode cannot compile layered icons (src/Makefile,
// ICON_STYLE=flat): the same layers flattened onto a dark rounded plate, as a plain .iconset for
// iconutil. No glass and no appearance variants.
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let pixels = points * scale
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    let area = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: area, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
    ctx.addPath(shape)
    ctx.setFillColor(color(0x0A0606))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(shape)
    ctx.clip()
    for (_, image) in layers { ctx.draw(image, in: area) }
    let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
    try png.write(to: output.appendingPathComponent("icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
}
