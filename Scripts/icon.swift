import AppKit
import simd

// Render the glass on a dark backing. The outer shadow stays transparent,
// while the face retains its depth on light and dark Dock backgrounds.
typealias RGB = SIMD3<Double>
let white = RGB(repeating: 1)

func sat(_ t: Double) -> Double { min(1, max(0, t)) }
func square(_ t: Double) -> Double { t * t }
func bell(_ t: Double) -> Double { exp(-t * t) }
func ease(_ x: Double) -> Double {
  let t = sat(x)
  return t * t * (3 - 2 * t)
}

struct Glass {
  var rgb: RGB
  var alpha: Double
  mutating func over(_ tint: RGB, _ opacity: Double) {
    let a = sat(opacity)
    rgb = rgb * (1 - a) + tint * a
    alpha += (1 - alpha) * a
  }
}

func sample(_ x: Double, _ y: Double, small: Double) -> Glass {
  // A fourth-order rounded corner has a smooth transition into the flat edges.
  let qx = max(abs(x) - 135, 0)
  let qy = max(abs(y) - 135, 0)
  let radius = sqrt(sqrt(square(qx * qx) + square(qy * qy)))
  let d = 277 - radius
  if d < 0 {
    let falloff = 0.17 * bell(d / (16 - y * 0.012)) + 0.085 * bell((d - y * 0.017) / 40)
    return Glass(rgb: .zero, alpha: falloff)
  }
  let u = x / 412
  let v = y / 412
  let normalX = qx * qx * qx * (x > 0 ? 1 : -1)
  let normalY = qy * qy * qy * (y > 0 ? 1 : -1)
  let norm = max(1, sqrt(normalX * normalX + normalY * normalY))
  let nx = normalX / norm
  let ny = normalY / norm
  let light = (ny * 0.79 - nx * 0.61)
  let glint = square(light)
  let rim = 1 + small * 1.8
  let spec = RGB(0.83, 0.93, 1.0)
  let ice = RGB(0.52, 0.76, 0.96)
  let warm = RGB(1, 0.91, 0.83)
  // Bend the reflected softboxes around the edge of the lens.
  let bend = 0.17 * exp(-d / 24)
  let a = u - nx * bend
  let b = v - ny * bend
  var p = Glass(rgb: RGB(0.019, 0.035, 0.054), alpha: 0.65 + small * 0.10)
  p.over(RGB(0.26, 0.34, 0.42), 0.42 * bell((a + 0.84) / 0.94) * bell((b - 0.92) / 0.86))
  p.over(RGB(0.25, 0.36, 0.48), 0.37 * bell((a - 0.88) / 0.82) * bell((b + 0.72) / 0.53))
  let sweep = b - 0.52 * a - 0.32 * a * a - 0.69
  p.over(spec, 0.13 * ease((sweep + 0.035) / 0.17) * bell((a + 0.8) / 0.92))
  p.over(white, 0.11 * bell((sweep - 0.17) / 0.27) * bell((a + 0.9) / 0.54))
  let bounce = b - 0.34 * a - 0.50 * a * a + 1.05
  p.over(ice, 0.13 * bell(bounce / 0.21) * bell((a - 0.49) / 0.91))
  p.over(.zero, 0.26 * bell((d - 45) / 35))
  // A clear, rounded lip with opposing key and reflected highlights.
  p.over(ice, (0.06 + 0.31 * glint) * bell((d - 21) / 19))
  p.over(spec, (0.03 + 0.32 * glint) * bell((d - 14) / 8))
  p.over(.zero, (0.26 + 0.20 * glint) * bell((d - 6) / 4.5))
  let stripe = (0.30 + 0.51 * glint + 0.25 * light)
  p.over(white, stripe * bell((d - 2.9) / (2.8 * rim)))
  p.over(spec, (0.12 + 0.26 * glint) * bell((d - 9) / (2.5 * rim)))
  let left = bell((u + 0.70) / 0.28) * bell((v - 0.95) / 0.08)
  let right = bell((u - 0.69) / 0.31) * bell((v + 0.95) / 0.08)
  p.over(white, (0.60 * left + 0.46 * right) * bell((d - 14) / 18))
  p.over(warm, 0.39 * bell((d - 19) / 10) * bell((v + 0.43) / 0.40) * bell((u - 0.96) / 0.11))
  p.over(white, 0.52 * bell((d - 2) / (4 * rim)) * bell((u - 0.47) / 0.41) * bell((v + 1) / 0.1))
  // Composite the optical layers over the selected charcoal substrate.
  p.rgb += RGB(0.02, 0.02, 0.03) * (1 - p.alpha)
  p.alpha = 1
  return p
}

func drawGlass(_ image: NSBitmapImageRep) {
  let pixels = image.pixelsWide
  let scale = 1024.0 / Double(pixels)
  let small = sat((128.0 - Double(pixels)) / 96.0)
  let samples = max(1, 512 / pixels)
  for row in 0..<pixels {
    let out = image.bitmapData! + row * image.bytesPerRow
    for col in 0..<pixels {
      var total = RGB.zero
      var opacity = 0.0
      for sy in 0..<samples {
        for sx in 0..<samples {
          let x = (Double(col) + (Double(sx) + 0.5) / Double(samples)) * scale - 512
          let y = 512 - (Double(row) + (Double(sy) + 0.5) / Double(samples)) * scale
          let p = sample(x, y, small: small)
          total += p.rgb
          opacity += p.alpha
        }
      }
      let k = 255.0 / Double(samples * samples)
      for channel in 0..<3 {
        out[col * 4 + channel] = UInt8(min(255, (total[channel] * k).rounded()))
      }
      out[col * 4 + 3] = UInt8(min(255, (opacity * k).rounded()))
    }
  }
}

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
func edge(_ shape: Shape, _ rgb: Int, _ opacity: CGFloat, _ width: CGFloat) {
  color(rgb, opacity).setStroke()
  shape.lineWidth = width
  shape.stroke()
}
// The AV monogram and the numeral share a diagonal. Keep the counters open
// when the Dock scales down.
func artwork() {
  let word = Shape()
  func polygon(_ points: [(CGFloat, CGFloat)]) {
    word.move(to: NSPoint(x: points[0].0, y: points[0].1))
    for (x, y) in points.dropFirst() { word.line(to: NSPoint(x: x, y: y)) }
    word.close()
  }
  polygon([(200, 367), (315, 656), (394, 656), (509, 367), (431, 367), (354, 575), (277, 367)])
  polygon([(427, 656), (506, 656), (582, 448), (658, 656), (736, 656), (621, 367), (542, 367)])
  polygon([(747, 636), (792, 656), (844, 656), (844, 367), (771, 367), (771, 577), (716, 553)])
  saved {
    let s = NSShadow()
    let scale = NSGraphicsContext.current!.cgContext.ctm.a
    s.shadowBlurRadius = 19 * scale
    s.shadowOffset = NSSize(width: 0, height: -10 * scale)
    s.shadowColor = color(0x020a14, 0.77)
    s.set()
    fill(word, 0x28364d, 0.78)
  }
  let material = NSGradient(colors: [
    color(0xffffff, 1), color(0xedf5ff, 0.95),
    color(0xffffff, 0.91), color(0xc5d8ea, 0.93), color(0xfafcff, 0.98),
  ])!
  material.draw(in: word, angle: -73)
  saved {
    word.addClip()
    edge(word, 0xffffff, 0.72, 6)
    let shifted = NSAffineTransform()
    shifted.translateX(by: 0, yBy: -3.5)
    shifted.concat()
    edge(word, 0xffffff, 0.56, 2.5)
  }
}

for base in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let pixels = base * scale
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    drawGlass(bitmap)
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
