import AppKit

// All measurements are in a 1024-point artboard, with the origin at bottom left.
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
typealias Shape = NSBezierPath

func color(_ rgb: Int, _ alpha: CGFloat = 1) -> NSColor {
  NSColor(
    srgbRed: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
    blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}
func saved(_ draw: () -> Void) {
  NSGraphicsContext.saveGraphicsState()
  draw()
  NSGraphicsContext.restoreGraphicsState()
}
func fill(_ shape: Shape, _ rgb: Int, _ opacity: CGFloat = 1) {
  color(rgb, opacity).setFill()
  shape.fill()
}
func ramp(_ shape: Shape, _ colors: [Int], _ degrees: CGFloat) {
  NSGradient(colors: colors.map { color($0) })!.draw(in: shape, angle: degrees)
}
func edge(_ shape: Shape, _ rgb: Int, _ opacity: CGFloat, _ width: CGFloat) {
  color(rgb, opacity).setStroke()
  shape.lineWidth = width
  shape.stroke()
}
func light(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ rgb: Int, _ alpha: CGFloat) {
  let center = NSPoint(x: x, y: y)
  NSGradient(starting: color(rgb, alpha), ending: color(rgb, 0))!.draw(
    fromCenter: center, radius: 0, toCenter: center, radius: r, options: [])
}
func shadow(_ shape: Shape, _ rgb: Int, _ alpha: CGFloat, _ blur: CGFloat, _ drop: CGFloat) {
  saved {
    let scale = NSGraphicsContext.current!.cgContext.ctm.a
    let s = NSShadow()
    s.shadowColor = color(rgb, alpha)
    s.shadowBlurRadius = blur * scale
    s.shadowOffset = NSSize(width: 0, height: -drop * scale)
    s.set()
    fill(shape, rgb)
  }
}
// Continuous corners keep the shoulders of the tile soft at Dock sizes.
func tile(_ inset: CGFloat) -> Shape {
  let p = Shape()
  let a = 100 + inset
  let b = 1024 - a
  let d = 277 - inset
  p.move(to: NSPoint(x: 512, y: a))
  for _ in 0..<4 {
    p.line(to: NSPoint(x: b - d, y: a))
    p.curve(
      to: NSPoint(x: b - d * 0.161, y: a + d * 0.161),
      controlPoint1: NSPoint(x: b - d * 0.50, y: a),
      controlPoint2: NSPoint(x: b - d * 0.32, y: a + d * 0.002))
    p.curve(
      to: NSPoint(x: b, y: a + d),
      controlPoint1: NSPoint(x: b - d * 0.002, y: a + d * 0.32),
      controlPoint2: NSPoint(x: b, y: a + d * 0.50))
    let turn = NSAffineTransform()
    turn.translateX(by: 512, yBy: 512)
    turn.rotate(byDegrees: -90)
    turn.translateX(by: -512, yBy: -512)
    p.transform(using: turn as AffineTransform)
  }
  p.close()
  return p
}

// The AV monogram and the numeral share a diagonal. Keep the counters open
// when the Dock scales down.
func artwork() {
  let outline = tile(0)
  shadow(outline, 0x000000, 0.33, 18, 10)
  ramp(outline, [0x77797e, 0x2b2b30, 0x0d0d0e, 0x343436], -78)
  let face = tile(5)
  ramp(face, [0x27282b, 0x141416, 0x070708, 0x000000], -75)
  saved {
    face.addClip()
    light(252, 979, 565, 0xe6edff, 0.09)
    light(780, 131, 365, 0x959baa, 0.045)
  }
  edge(face, 0xffffff, 0.075, 2)
  let word = Shape()
  func polygon(_ points: [(CGFloat, CGFloat)]) {
    word.move(to: NSPoint(x: points[0].0, y: points[0].1))
    for (x, y) in points.dropFirst() { word.line(to: NSPoint(x: x, y: y)) }
    word.close()
  }
  polygon([(200, 367), (315, 656), (394, 656), (509, 367), (431, 367), (354, 575), (277, 367)])
  polygon([(427, 656), (506, 656), (582, 448), (658, 656), (736, 656), (621, 367), (542, 367)])
  polygon([(747, 636), (792, 656), (844, 656), (844, 367), (771, 367), (771, 577), (716, 553)])
  shadow(word, 0x000000, 0.48, 14, 8)
  ramp(word, [0xfafcff, 0xffffff, 0xd6d7db, 0xf5f6f8], -68)
  edge(word, 0xffffff, 0.42, 2)
}

for base in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let pixels = base * scale
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let transform = NSAffineTransform()
    transform.scale(by: CGFloat(pixels) / 1024)
    transform.concat()
    artwork()
    NSGraphicsContext.restoreGraphicsState()
    let file = "icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: destination.appendingPathComponent(file))
  }
}
