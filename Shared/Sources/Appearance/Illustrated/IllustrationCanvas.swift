import CoreGraphics
import Foundation

// Drawing toolkit for the Illustrated themes: flat, layered scenes drawn in code.
//
// Building blocks are open: gradient noise after Ken Perlin's (public-domain
// algorithm) for ridgelines and coastlines, Björn Ottosson's OKLab (public
// domain) for perceptual mixing and atmospheric haze, SplitMix64 (public domain)
// for seeded placement. Scenes are deterministic: the same scene renders the
// same picture at every size, and wider layouts reveal more landscape rather
// than stretching it.

/// Seeded random numbers (SplitMix64).
struct SceneRandom {
  private var state: UInt64
  init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
  /// Uniform in 0..<1.
  mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
  mutating func range(_ lower: Double, _ upper: Double) -> Double { lower + (upper - lower) * unit() }
}

/// One-dimensional gradient noise, roughly -0.5...0.5, smooth to the second
/// derivative (quintic fade).
struct SceneNoise {
  let seed: UInt64
  private func gradient(_ i: Int) -> Double {
    var random = SceneRandom(seed: seed ^ UInt64(bitPattern: Int64(i)) &* 0xD6E8_FEB8_6659_FD93)
    return random.unit() * 2 - 1
  }
  func value(_ x: Double) -> Double {
    let cell = floor(x), f = x - cell, i = Int(cell)
    let u = f * f * f * (f * (f * 6 - 15) + 10)
    let a = gradient(i) * f, b = gradient(i + 1) * (f - 1)
    return a + (b - a) * u
  }
  /// Fractal sum: broad shapes with finer detail on top, -0.5...0.5.
  func fractal(_ x: Double, octaves: Int = 4, gain: Double = 0.5) -> Double {
    var sum = 0.0, amplitude = 1.0, frequency = 1.0, norm = 0.0
    for octave in 0..<octaves {
      sum += amplitude * SceneNoise(seed: seed &+ UInt64(octave) &* 1013).value(x * frequency)
      norm += amplitude
      amplitude *= gain
      frequency *= 2.03
    }
    return sum / norm
  }
  /// Sharp-crested ridges (mountains), 0...1 with peaks near 1.
  func ridged(_ x: Double, octaves: Int = 4) -> Double {
    var sum = 0.0, amplitude = 1.0, frequency = 1.0, norm = 0.0
    for octave in 0..<octaves {
      let n = SceneNoise(seed: seed &+ UInt64(octave) &* 7919).value(x * frequency)
      sum += amplitude * (1 - abs(n * 2))
      norm += amplitude
      amplitude *= 0.48
      frequency *= 2.1
    }
    return sum / norm
  }
}

extension ThemeColor {
  func cg(_ alpha: Double = 1) -> CGColor {
    CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
  }
  /// Perceptual mix (OKLab): `t` = 0 is self, 1 is `other`.
  func mixed(_ other: ThemeColor, _ t: Double) -> ThemeColor {
    let p = oklab, q = other.oklab, t = min(1, max(0, t))
    return ThemeColor(oklab: (p.l + (q.l - p.l) * t, p.a + (q.a - p.a) * t, p.b + (q.b - p.b) * t))
  }
  func lighter(_ amount: Double) -> ThemeColor {
    let p = oklab
    return ThemeColor(oklab: (min(1, p.l + amount), p.a, p.b))
  }
}

/// A canvas in points, origin top-left, y down.
struct IllustrationCanvas {
  let context: CGContext
  let width: Double
  let height: Double

  var bounds: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }
  func y(_ fraction: Double) -> Double { height * fraction }

  private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

  func gradient(_ stops: [(Double, ThemeColor, Double)]) -> CGGradient {
    CGGradient(colorsSpace: Self.space, colors: stops.map { $0.1.cg($0.2) } as CFArray,
      locations: stops.map { CGFloat($0.0) })!
  }

  func fill(_ rect: CGRect, _ color: ThemeColor, alpha: Double = 1) {
    context.setFillColor(color.cg(alpha))
    context.fill(rect)
  }

  func fill(_ path: CGPath, _ color: ThemeColor, alpha: Double = 1) {
    context.addPath(path)
    context.setFillColor(color.cg(alpha))
    context.fillPath()
  }

  /// Fill `path` (or the whole canvas) with a vertical gradient from `top` to
  /// `bottom`; stops are (location 0...1, colour, alpha).
  func fill(_ path: CGPath? = nil, top: Double, bottom: Double, _ stops: [(Double, ThemeColor, Double)]) {
    context.saveGState()
    if let path { context.addPath(path); context.clip() }
    context.drawLinearGradient(gradient(stops), start: CGPoint(x: 0, y: top),
      end: CGPoint(x: 0, y: bottom), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
  }

  func fill(_ path: CGPath? = nil, top: Double, bottom: Double, from a: ThemeColor, to b: ThemeColor) {
    fill(path, top: top, bottom: bottom, [(0, a, 1), (1, b, 1)])
  }

  /// A soft radial glow.
  func glow(at center: CGPoint, radius: Double, _ color: ThemeColor, alpha: Double, falloff: Double = 1.6) {
    let steps = 8
    let stops: [(Double, ThemeColor, Double)] = (0...steps).map { i in
      let t = Double(i) / Double(steps)
      return (t, color, alpha * pow(1 - t, falloff))
    }
    context.drawRadialGradient(gradient(stops), startCenter: center, startRadius: 0,
      endCenter: center, endRadius: radius, options: [])
  }

  func disc(_ center: CGPoint, radius: Double, _ color: ThemeColor, alpha: Double = 1) {
    fill(CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
      width: radius * 2, height: radius * 2), transform: nil), color, alpha: alpha)
  }

  /// A closed shape under a line sampled across the canvas (and a little past
  /// its edges), down to `bottom`.
  func silhouette(bottom: Double? = nil, step: Double = 2, _ line: (Double) -> Double) -> CGPath {
    let path = CGMutablePath()
    let lower = bottom ?? height + 2
    path.move(to: CGPoint(x: -4, y: lower))
    var x = -4.0
    while x <= width + 4 {
      path.addLine(to: CGPoint(x: x, y: line(x)))
      x += step
    }
    path.addLine(to: CGPoint(x: width + 4, y: line(width + 4)))
    path.addLine(to: CGPoint(x: width + 4, y: lower))
    path.closeSubpath()
    return path
  }

  /// The region between two lines.
  func band(step: Double = 2, top: (Double) -> Double, bottom: (Double) -> Double) -> CGPath {
    let path = CGMutablePath()
    var xs: [Double] = []
    var x = -4.0
    while x <= width + 4 { xs.append(x); x += step }
    path.move(to: CGPoint(x: xs[0], y: top(xs[0])))
    for x in xs.dropFirst() { path.addLine(to: CGPoint(x: x, y: top(x))) }
    for x in xs.reversed() { path.addLine(to: CGPoint(x: x, y: bottom(x))) }
    path.closeSubpath()
    return path
  }

  /// Small stars, denser and brighter away from the horizon.
  func stars(seed: UInt64, top: Double, horizon: Double, density: Double, _ color: ThemeColor,
    avoid: (CGPoint) -> Bool = { _ in false }) {
    var random = SceneRandom(seed: seed)
    let count = Int(width * (horizon - top) / 1000 * density * 0.7)
    for _ in 0..<count {
      let p = CGPoint(x: random.range(0, width), y: random.range(top, horizon))
      let depth = (horizon - p.y) / max(1, horizon - top)
      let bright = random.unit() < 0.035
      let size = random.range(0.3, 0.75) * (bright ? 1.7 : 1)
      let alpha = random.range(0.25, 0.85) * min(1, depth * 2.2)
      guard !avoid(p), alpha > 0.05 else { continue }
      if bright { glow(at: p, radius: size * 3.5, color, alpha: alpha * 0.3) }
      disc(p, radius: size, color, alpha: alpha)
    }
  }

  /// A small bird in flight.
  func bird(at p: CGPoint, span: Double, _ color: ThemeColor, alpha: Double = 1) {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: p.x - span, y: p.y - span * 0.25))
    path.addQuadCurve(to: p, control: CGPoint(x: p.x - span * 0.45, y: p.y - span * 0.55))
    path.addQuadCurve(to: CGPoint(x: p.x + span, y: p.y - span * 0.25), control: CGPoint(x: p.x + span * 0.45, y: p.y - span * 0.55))
    context.addPath(path)
    context.setStrokeColor(color.cg(alpha))
    context.setLineWidth(max(0.8, span * 0.16))
    context.setLineCap(.round)
    context.strokePath()
  }

  /// A palm (coconut or palmyra): a curved trunk and arching fronds.
  func palm(base: CGPoint, height h: Double, lean: Double, seed: UInt64, _ color: ThemeColor, alpha: Double = 1) {
    var random = SceneRandom(seed: seed)
    let crown = CGPoint(x: base.x + lean * h, y: base.y - h)
    let trunk = CGMutablePath()
    let control = CGPoint(x: base.x + lean * h * 0.15, y: base.y - h * 0.55)
    let widthBase = h * 0.045, widthTop = h * 0.025
    trunk.move(to: CGPoint(x: base.x - widthBase, y: base.y))
    trunk.addQuadCurve(to: CGPoint(x: crown.x - widthTop, y: crown.y), control: CGPoint(x: control.x - widthBase, y: control.y))
    trunk.addLine(to: CGPoint(x: crown.x + widthTop, y: crown.y))
    trunk.addQuadCurve(to: CGPoint(x: base.x + widthBase, y: base.y), control: CGPoint(x: control.x + widthBase, y: control.y))
    trunk.closeSubpath()
    fill(trunk, color, alpha: alpha)
    let fronds = 9
    for i in 0..<fronds {
      let angle = -Double.pi * 0.98 + Double.pi * 0.96 * Double(i) / Double(fronds - 1) + random.range(-0.08, 0.08)
      let length = h * random.range(0.34, 0.46)
      let droop = h * random.range(0.10, 0.2)
      let tip = CGPoint(x: crown.x + cos(angle) * length, y: crown.y + sin(angle) * length * 0.6 + droop)
      let mid = CGPoint(x: crown.x + cos(angle) * length * 0.55, y: crown.y + sin(angle) * length * 0.55 - droop * 0.3)
      let normal = CGPoint(x: -sin(angle), y: cos(angle))
      let leaf = h * 0.05
      let frond = CGMutablePath()
      frond.move(to: crown)
      frond.addQuadCurve(to: tip, control: CGPoint(x: mid.x + normal.x * leaf, y: mid.y + normal.y * leaf))
      frond.addQuadCurve(to: crown, control: CGPoint(x: mid.x - normal.x * leaf * 0.4, y: mid.y - normal.y * leaf * 0.4))
      fill(frond, color, alpha: alpha)
    }
  }

  /// A broadleaf canopy line (village groves, mangroves): bumpy crowns on
  /// short trunks. With `lit`, crowns are two-tone: lit from the upper left
  /// over a darker rim. `solidBase` closes the line into a continuous bank.
  func grove(baseline: Double, height h: Double, from x0: Double, to x1: Double, seed: UInt64,
    _ color: ThemeColor, lit: ThemeColor? = nil, alpha: Double = 1, trunks: Bool = true, solidBase: Bool = true) {
    var random = SceneRandom(seed: seed)
    let crowns = CGMutablePath()
    let stems = CGMutablePath()
    var x = x0
    while x < x1 {
      let r = h * random.range(0.28, 0.5)
      let top = baseline - h * random.range(0.55, 1.0)
      crowns.addEllipse(in: CGRect(x: x - r, y: top, width: r * 2.2, height: r * 1.7))
      if trunks {
        let foot = baseline + random.range(0, 2)
        stems.addRect(CGRect(x: x + r * 0.1, y: top + r, width: max(1, h * 0.045), height: foot - top - r))
        // Breathing roots and prop roots at the waterline.
        for _ in 0..<3 {
          let rx = x + random.range(-r, r)
          stems.addRect(CGRect(x: rx, y: foot - random.range(2, 5), width: 0.9, height: 6))
        }
      }
      x += r * random.range(0.9, 1.5)
    }
    if solidBase {
      crowns.addRect(CGRect(x: x0, y: baseline - h * 0.3, width: x1 - x0, height: h * 0.32))
    }
    fill(stems, color, alpha: alpha)
    fill(crowns, color, alpha: alpha)
    if let lit {
      context.saveGState()
      context.addPath(crowns); context.clip()
      context.translateBy(x: -h * 0.04, y: -h * 0.07)
      fill(crowns, lit, alpha: alpha)
      context.restoreGState()
    }
  }
}

enum IllustrationRenderer {
  /// Render a scene into an sRGB bitmap of `width`×`height` points at `scale`.
  /// Film-grain dither (±½ step, triangular) keeps wide skies from banding.
  static func image(_ scene: IllustratedScene, night: Bool, width: Double, height: Double,
    scale: Double, dither: Bool = true) -> CGImage? {
    let pixelWidth = max(1, Int((width * scale).rounded())), pixelHeight = max(1, Int((height * scale).rounded()))
    guard width > 0, height > 0,
      let context = CGContext(data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
        bytesPerRow: pixelWidth * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.interpolationQuality = .high
    context.setShouldAntialias(true)
    context.translateBy(x: 0, y: CGFloat(pixelHeight))
    context.scaleBy(x: CGFloat(Double(pixelWidth) / width), y: -CGFloat(Double(pixelHeight) / height))
    let canvas = IllustrationCanvas(context: context, width: width, height: height)
    scene.draw(on: canvas, night: night)
    if dither, let data = context.data {
      let bytes = data.bindMemory(to: UInt8.self, capacity: pixelWidth * pixelHeight * 4)
      var random = SceneRandom(seed: 0x5EED)
      for i in 0..<(pixelWidth * pixelHeight) {
        let noise = Int(random.next() & 0xFF) + Int((random.next() >> 8) & 0xFF) - 255
        let offset = noise >= 96 ? 1 : (noise <= -96 ? -1 : 0)
        guard offset != 0 else { continue }
        for c in 0..<3 {
          let v = Int(bytes[i * 4 + c]) + offset
          bytes[i * 4 + c] = UInt8(min(255, max(0, v)))
        }
      }
    }
    return context.makeImage()
  }
}

/// A scene's colour system: one hue arc. The horizon sits at the light, warm
/// `far` end; the zenith and the nearest ground both turn toward the `near`
/// end, so sky and foreground rhyme. Each depth plane takes its hue and
/// chroma from where it sits on the arc and its lightness from the scene,
/// which keeps planes separated by small, even value steps.
struct ColorArc {
  /// Hue (degrees) and OKLab chroma at the far (horizon) and near ends.
  var far: (hue: Double, chroma: Double)
  var near: (hue: Double, chroma: Double)
  /// Night arcs stretch their values up from the dark; day arcs down from the light.
  var night = false

  /// Contrast: how far each plane's lightness is pushed from the sky's end of
  /// the scale (day: down from near-white; night: up from near-black), and how
  /// much chroma is added.
  static let dayGain = 1.4, nightGain = 1.55, dayChroma = 1.6, nightChroma = 1.5
  /// By day, broad planes sink toward this lightness but never past it (a soft
  /// floor), so black ink stays readable over them; small dark accents (hulls,
  /// trunks) are drawn darker than the planes to begin with and keep their value.
  static let dayFloor = 0.55, floorSoftness = 0.04

  private func stretched(_ l: Double) -> Double {
    if night {
      // Planes lift away from the dark; bright accents (sails, lamps) are
      // already lit and are left as they are.
      let d = l - 0.12, knee = 0.25, lift = knee * (Self.nightGain - 1)
      if d <= knee { return max(0.02, 0.12 + d * Self.nightGain) }
      return min(0.98, l + lift * max(0, 1 - (d - knee) / 0.15))
    }
    if l < 0.55 || l >= 0.95 { return l }
    let s = 0.95 - (0.95 - l) * Self.dayGain
    let f = Self.dayFloor, k = Self.floorSoftness
    return f + k * log(1 + exp((s - f) / k))
  }

  /// The colour at `depth` (0 = horizon, 1 = nearest ground or zenith) with
  /// OKLab lightness `lightness`; chroma is scaled by `vivid` and reduced
  /// only as far as needed to stay in sRGB.
  func callAsFunction(_ depth: Double, _ lightness: Double, vivid: Double = 1) -> ThemeColor {
    let t = min(1, max(0, depth))
    var delta = (near.hue - far.hue).truncatingRemainder(dividingBy: 360)
    if delta > 180 { delta -= 360 } else if delta < -180 { delta += 360 }
    let hue = (far.hue + delta * t) * .pi / 180
    var chroma = (far.chroma + (near.chroma - far.chroma) * t) * vivid * (night ? Self.nightChroma : Self.dayChroma)
    let lightness = stretched(lightness)
    for _ in 0..<24 where !ThemeColor.inGamut(oklab: (lightness, chroma * cos(hue), chroma * sin(hue))) { chroma *= 0.9 }
    return ThemeColor(oklab: (lightness, chroma * cos(hue), chroma * sin(hue)))
  }
}
