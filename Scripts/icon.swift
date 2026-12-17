import AppKit

// All geometry is in a 1024 point artboard. Render at each scale so the
// small Dock and Finder icons don't depend on resampling an embedded image.
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
  NSColor(
    srgbRed: CGFloat(hex >> 16 & 255) / 255,
    green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func gradient(_ p: NSBezierPath, _ colors: [Int], _ angle: CGFloat) {
  NSGradient(colors: colors.map { color($0) })!.draw(in: p, angle: angle)
}
func path(_ x: CGFloat, _ y: CGFloat, _ points: [[CGFloat]]) -> NSBezierPath {
  let shape = NSBezierPath()
  shape.move(to: NSPoint(x: x, y: y))
  for a in points {
    if a.count == 2 {
      shape.line(to: NSPoint(x: a[0], y: a[1]))
    } else {
      shape.curve(
        to: NSPoint(x: a[4], y: a[5]), controlPoint1: NSPoint(x: a[0], y: a[1]),
        controlPoint2: NSPoint(x: a[2], y: a[3]))
    }
  }
  shape.close()
  return shape
}
func artwork() {
  let outer = NSBezierPath(
    roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 190, yRadius: 190)
  gradient(outer, [0x35344c, 0x1a182b, 0x090912, 0x111325], -68)
  NSGraphicsContext.saveGraphicsState()
  outer.addClip()
  func glow(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ hex: Int, _ strength: CGFloat) {
    let c = NSPoint(x: x, y: y)
    NSGradient(starting: color(hex, strength), ending: color(hex, 0))!.draw(
      fromCenter: c, radius: 0, toCenter: c, radius: radius, options: [])
  }
  glow(735, 497, 360, 0xff593a, 0.23)
  glow(324, 328, 370, 0x5534ff, 0.34)
  glow(355, 770, 330, 0xdf2d90, 0.18)
  NSGraphicsContext.restoreGraphicsState()
  outer.lineWidth = 5
  color(0xffffff, 0.14).setStroke()
  outer.stroke()

  // Three curved folds, with the empty centre repeating the play silhouette.
  let mask = path(
    314, 704,
    [
      [314, 784, 371, 818, 442, 778], [755, 589],
      [830, 544, 830, 480, 755, 435], [442, 246], [371, 206, 314, 240, 314, 320],
    ])
  let hole = path(
    458, 586,
    [
      [458, 614, 476, 622, 500, 608], [618, 535], [641, 521, 641, 503, 618, 489], [500, 416],
      [476, 402, 458, 410, 458, 438],
    ])
  mask.append(hole)
  mask.windingRule = .evenOdd
  NSGraphicsContext.saveGraphicsState()
  let shadow = NSShadow()
  shadow.shadowBlurRadius = 33
  shadow.shadowOffset = NSSize(width: 0, height: -17)
  shadow.shadowColor = color(0x050417, 0.66)
  shadow.set()
  color(0x1e122a).setFill()
  mask.fill()
  NSGraphicsContext.restoreGraphicsState()
  NSGraphicsContext.saveGraphicsState()
  mask.addClip()
  gradient(mask, [0x9565ff, 0x7336fc, 0xc225d7, 0xff4086], 90)
  let bottom = path(
    290, 350, [[317, 270, 376, 336, 480, 404], [660, 515], [834, 600], [856, 196], [290, 161]])
  gradient(bottom, [0x5df4ff, 0x468bff, 0x6742ff, 0xc740ee], 32)
  let top = path(
    292, 824,
    [
      [885, 838], [851, 413], [762, 397, 752, 439, 612, 494], [493, 578],
      [372, 656, 319, 685, 294, 590],
    ])
  gradient(top, [0xff398b, 0xff4a54, 0xff9537, 0xffeb8e], -35)
  let right = path(
    528, 440,
    [
      [615, 497], [695, 548, 764, 572, 814, 522], [846, 409], [670, 245],
      [665, 323, 594, 363, 528, 440],
    ])
  gradient(right, [0x7a47ff, 0xd535db, 0xff4d70, 0xff994b], 27)
  glow(346, 731, 216, 0xffb5dc, 0.42)
  glow(378, 277, 168, 0x49eaff, 0.57)
  glow(769, 551, 134, 0xffda72, 0.46)
  NSGraphicsContext.restoreGraphicsState()
  mask.lineWidth = 3
  color(0xffffff, 0.24).setStroke()
  mask.stroke()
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
