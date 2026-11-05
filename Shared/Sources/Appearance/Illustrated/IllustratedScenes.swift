import CoreGraphics
import Foundation

/// The Illustrated collection: layered, faceted landscapes drawn in code, each
/// with a day rendition and a night one; the host's appearance picks one, and
/// with it the ink.
///
/// One grammar runs through the set: several depth planes separated by small,
/// even value steps, one light direction, one large identifiable motif, a
/// little framing at the edges, and atmosphere only where it separates
/// something. Each scene's colour runs on one hue arc (see `ColorArc`): the
/// horizon at the light end, the zenith and the nearest ground at the other. Major forms are authored on a
/// stage (the full width on a phone, a capped width on wide layouts, see
/// `IllustrationCanvas.sx`); noise only roughens their edges, so wider layouts
/// open quiet space around the subject instead of stretching or repeating it.
///
/// Every scene is composed for the keyboard's two soft edges: the sky rises out
/// of the system band at the top, the identity sits in the clear middle (about
/// 28–52% of the height), and only expendable foreground goes below 60%, where
/// it dissolves into the system dock. Day scenes stay in light and middle tones
/// for black ink, night scenes in deep tones for white ink; only small accents
/// go past that. Nights differ in kind, not just in hue: a moonrise, moonlit
/// cloth, a lit window, an aurora, an overcast shelf, a predawn hill.
enum IllustratedScene: String, CaseIterable, Sendable {
  case sunfallRidge, saffronSails, mirrorLake, mangroveDelta, lookoutValley, silverReeds,
    borealLights, monsoonReach, teaHighlands, silkenDunes

  var title: String {
    switch self {
    case .sunfallRidge: "Sunfall Ridge"
    case .saffronSails: "Saffron Sails"
    case .mirrorLake: "Mirror Lake"
    case .mangroveDelta: "Mangrove Delta"
    case .lookoutValley: "Lookout Valley"
    case .silverReeds: "Silver Reeds"
    case .borealLights: "Boreal Lights"
    case .monsoonReach: "Monsoon Reach"
    case .teaHighlands: "Tea Highlands"
    case .silkenDunes: "Silken Dunes"
    }
  }

  /// The return key's colour.
  var accent: UInt32 {
    switch self {
    case .sunfallRidge: 0xFF_E0_6B_4A
    case .saffronSails: 0xFF_D9_7A_2B
    case .mirrorLake: 0xFF_3B_86_A8
    case .mangroveDelta: 0xFF_5E_8C_4E
    case .lookoutValley: 0xFF_B0_8A_3A
    case .silverReeds: 0xFF_7D_6C_A8
    case .borealLights: 0xFF_2E_9E_80
    case .monsoonReach: 0xFF_3F_7F_86
    case .teaHighlands: 0xFF_3E_8F_57
    case .silkenDunes: 0xFF_CF_74_34
    }
  }

  /// A colour for the catalog entry (the keyboard shows the scene's own average
  /// before the drawing is ready).
  var fallback: UInt32 {
    switch self {
    case .sunfallRidge: 0xFF_2E_1D_39
    case .saffronSails: 0xFF_1B_27_47
    case .mirrorLake: 0xFF_0C_19_2B
    case .mangroveDelta: 0xFF_10_26_3A
    case .lookoutValley: 0xFF_18_2C_32
    case .silverReeds: 0xFF_1C_18_26
    case .borealLights: 0xFF_07_15_22
    case .monsoonReach: 0xFF_14_2A_36
    case .teaHighlands: 0xFF_10_2A_32
    case .silkenDunes: 0xFF_12_1D_38
    }
  }

  func draw(on canvas: IllustrationCanvas, night: Bool) {
    switch self {
    case .sunfallRidge: Self.sunfallRidge(canvas, night)
    case .saffronSails: Self.saffronSails(canvas, night)
    case .mirrorLake: Self.mirrorLake(canvas, night)
    case .mangroveDelta: Self.mangroveDelta(canvas, night)
    case .lookoutValley: Self.lookoutValley(canvas, night)
    case .silverReeds: Self.silverReeds(canvas, night)
    case .borealLights: Self.borealLights(canvas, night)
    case .monsoonReach: Self.monsoonReach(canvas, night)
    case .teaHighlands: Self.teaHighlands(canvas, night)
    case .silkenDunes: Self.silkenDunes(canvas, night)
    }
  }
}

private func c(_ rgb: UInt32) -> ThemeColor { ThemeColor(0xFF00_0000 | rgb) }
private func peak(_ x: Double, _ y: Double, _ left: Double, _ right: Double) -> PeakSpec {
  PeakSpec(apex: (x, y), feet: (left, right))
}

extension IllustrationCanvas {
  func sky(_ stops: [(Double, UInt32)], to bottom: Double) {
    fill(nil, top: 0, bottom: bottom, stops.map { ($0.0, c($0.1), 1) })
  }

  /// A plain moon with a soft halo; `crescent` offsets a shadow disc (0 = full).
  func moon(_ center: CGPoint, radius: Double, _ color: ThemeColor, halo: ThemeColor, crescent: Double = 0) {
    glow(at: center, radius: radius * 6, halo, alpha: 0.16)
    glow(at: center, radius: radius * 2.2, halo, alpha: 0.28)
    let face = CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2), transform: nil)
    if crescent > 0 {
      context.saveGState()
      context.addPath(face); context.clip()
      let lit = CGMutablePath()
      lit.addPath(face)
      lit.addEllipse(in: CGRect(x: center.x - radius + radius * crescent, y: center.y - radius - radius * crescent * 0.3,
        width: radius * 2, height: radius * 2))
      context.addPath(lit)
      context.setFillColor(color.cg())
      context.fillPath(using: .evenOdd)
      context.restoreGState()
    } else {
      fill(face, color)
    }
  }

  func sun(_ center: CGPoint, radius: Double, _ color: ThemeColor, glow halo: ThemeColor, glowAlpha: Double = 0.6) {
    glow(at: center, radius: radius * 4, halo, alpha: glowAlpha)
    disc(center, radius: radius, color)
  }

  /// The region below `y`, for fills that must not spill into the sky.
  func below(_ y: Double) -> CGPath { CGPath(rect: CGRect(x: -10, y: y, width: width + 20, height: height - y + 10), transform: nil) }

  /// A few soft breaks on still water: short strokes that taper out at both
  /// ends, widening with nearness. Never a ruled comb.
  func waterBreaks(seed: UInt64, top: Double, count: Int, spacing: Double, _ color: ThemeColor, alpha: Double,
    around: Double? = nil, scale: Double = 1) {
    var random = SceneRandom(seed: seed)
    for i in 0..<count {
      let y = top + Double(i) * spacing * (1 + Double(i) * 0.25) + random.range(-1.5, 1.5)
      let length = height * random.range(0.1, 0.24) * (1 + Double(i) * 0.3) * scale
      let x = around.map { $0 - length * random.range(0.25, 0.75) } ?? random.range(-length * 0.2, width - length * 0.8)
      let bar = CGPath(roundedRect: CGRect(x: x, y: y, width: length, height: 0.9 + Double(i) * 0.3),
        cornerWidth: 0.6, cornerHeight: 0.6, transform: nil)
      let a = alpha * random.range(0.6, 1)
      context.saveGState()
      context.addPath(bar); context.clip()
      context.drawLinearGradient(gradient([(0, color, 0), (0.35, color, a), (0.65, color, a), (1, color, 0)]),
        start: CGPoint(x: x, y: y), end: CGPoint(x: x + length, y: y), options: [])
      context.restoreGState()
    }
  }

  /// A horizontal veil of mist centred on `y`.
  func mist(y: Double, thickness: Double, _ color: ThemeColor, alpha: Double) {
    fill(nil, top: y - thickness, bottom: y + thickness, [(0, color, 0), (0.5, color, alpha), (1, color, 0)])
  }

  /// Draw `body` mirrored about `line` into the region below it. `squash`
  /// shortens the reflection; `broken` cuts it with a few thin gaps and
  /// shifts the strips between them, and fades it out downward, the poster
  /// way of drawing a reflection on moving water.
  func mirror(about line: Double, alpha: Double = 1, squash: Double = 1, broken: Bool = false, _ body: () -> Void) {
    context.saveGState()
    context.clip(to: CGRect(x: -10, y: line, width: width + 20, height: height))
    context.setAlpha(alpha)
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    if broken {
      // Strips of growing height, each nudged sideways, with thin gaps between.
      var y = line + 1.2, strip = 3.5, shift = 1.6
      while y < height {
        context.saveGState()
        context.clip(to: CGRect(x: -10, y: y, width: width + 20, height: strip))
        context.translateBy(x: shift, y: line)
        context.scaleBy(x: 1, y: -squash)
        context.translateBy(x: 0, y: -line)
        body()
        context.restoreGState()
        y += strip + 0.8 + strip * 0.12
        strip *= 1.45; shift = -shift * 0.9
      }
      // Fade downward.
      context.setBlendMode(.destinationOut)
      let reach = height * 0.22
      context.drawLinearGradient(gradient([(0, ThemeColor(0xFF00_0000), 0), (1, ThemeColor(0xFF00_0000), 1)]),
        start: CGPoint(x: 0, y: line), end: CGPoint(x: 0, y: line + reach), options: [.drawsAfterEndLocation])
    } else {
      context.translateBy(x: 0, y: line)
      context.scaleBy(x: 1, y: -squash)
      context.translateBy(x: 0, y: -line)
      body()
    }
    context.endTransparencyLayer()
    context.restoreGState()
  }

  /// Light along the top edge of `shape`, rising and fading between `from`
  /// and `to`: the part of the shape its copy shifted by `offset` doesn't cover.
  func rim(_ shape: CGPath, offset: CGPoint, from x0: Double, to x1: Double, _ color: ThemeColor, fade: Bool = true) {
    context.saveGState()
    context.addPath(shape); context.clip()
    context.clip(to: CGRect(x: x0, y: 0, width: x1 - x0, height: height))
    let mask = CGMutablePath()
    mask.addRect(CGRect(x: -10, y: -10, width: width + 20, height: height + 20))
    mask.addPath(shape, transform: CGAffineTransform(translationX: offset.x, y: offset.y))
    context.addPath(mask)
    context.clip(using: .evenOdd)
    // The light comes and goes along the edge rather than stopping dead.
    context.drawLinearGradient(gradient(fade ? [(0, color, 0), (0.2, color, 1), (0.8, color, 1), (1, color, 0)] : [(0, color, 1), (1, color, 1)]),
      start: CGPoint(x: x0, y: 0), end: CGPoint(x: x1, y: 0), options: [])
    context.restoreGState()
  }

  /// A smooth closed-off edge through `points` (Catmull-Rom as cubic Béziers).
  func smooth(_ path: CGMutablePath, through points: [CGPoint]) {
    guard points.count > 1 else { return }
    if path.isEmpty { path.move(to: points[0]) } else { path.addLine(to: points[0]) }
    for i in 0..<(points.count - 1) {
      let p0 = points[max(0, i - 1)], p1 = points[i], p2 = points[i + 1], p3 = points[min(points.count - 1, i + 2)]
      path.addCurve(to: p2, control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
        control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
    }
  }

  /// A smooth ground line: `base` (fraction of height) with gentle swells.
  func ground(seed: UInt64, base: Double, amplitude: Double, scale: Double) -> (Double) -> Double {
    let noise = SceneNoise(seed: seed)
    let h = height
    return { x in h * base - h * amplitude * (noise.fractal(x / scale, octaves: 3) + 0.5) }
  }

  /// A line through cubic Bézier segments (points in canvas coordinates),
  /// sampled densely and read back as y for any x.
  func curve(_ start: CGPoint, _ segments: [(CGPoint, CGPoint, CGPoint)]) -> (Double) -> Double {
    var xs: [Double] = [start.x], ys: [Double] = [start.y]
    var from = start
    for (c1, c2, to) in segments {
      for i in 1...48 {
        let t = Double(i) / 48, u = 1 - t
        let x = u * u * u * from.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * to.x
        let y = u * u * u * from.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * to.y
        if x > xs.last! { xs.append(x); ys.append(y) }
      }
      from = to
    }
    return { x in
      if x <= xs[0] { return ys[0] }
      if x >= xs[xs.count - 1] { return ys[ys.count - 1] }
      var lo = 0, hi = xs.count - 1
      while hi - lo > 1 { let mid = (lo + hi) / 2; if xs[mid] <= x { lo = mid } else { hi = mid } }
      let t = (x - xs[lo]) / (xs[hi] - xs[lo])
      return ys[lo] + (ys[hi] - ys[lo]) * t
    }
  }
}

// MARK: - Scenes

extension IllustratedScene {
  // One monumental disc rising between a shoulder and a great faceted peak.
  // Colour runs on one arc: peach at the horizon, turning rose and then
  // plum toward the zenith and the nearest forest. A near slope comes in
  // from the right with a few big pines lit on their sunward side.
  fileprivate static func sunfallRidge(_ k: IllustrationCanvas, _ night: Bool) {
    let w = k.width, h = k.height
    let arc = night
      ? ColorArc(far: (18, 0.07), near: (325, 0.075), night: true)
      : ColorArc(far: (55, 0.07), near: (350, 0.085))
    // Lightness per plane: day stays light for black ink, night deep for white.
    let L: (Double, Double) -> Double = { day, dark in night ? dark : day }
    k.fill(nil, top: 0, bottom: h * 0.66, [(0, arc(0.85, L(0.83, 0.2)), 1), (0.55, arc(0.35, L(0.89, 0.27)), 1), (1, arc(0, L(0.93, 0.36)), 1)])
    if night {
      k.stars(seed: 1, top: 0, horizon: h * 0.3, density: 3, c(0xF6E6EE))
      // A small moonrise, warm and dim in the low haze, half tucked behind the
      // great peak. It stays an accent, never a lamp behind the keys.
      k.moon(CGPoint(x: k.sx(0.47), y: h * 0.5), radius: h * 0.055, c(0xC9907F), halo: c(0xA86A70))
    } else {
      let sun = CGPoint(x: k.sx(0.5), y: h * 0.36)
      k.glow(at: sun, radius: h * 0.34, c(0xFFF1DC), alpha: 0.5)
      k.disc(sun, radius: h * 0.14, c(0xFFF1D8))
    }
    // Light from behind and to the right of the ridge: right faces lit, left faces in shade.
    k.range(k.authored([peak(0.64, 0.31, 0.3, 1.0), peak(0.25, 0.43, -0.05, 0.52), peak(1.02, 0.45, 0.8, 1.3),
      peak(-0.04, 0.5, -0.3, 0.12)], seed: 4), base: h * 0.64, roughness: 0.035,
      RangeStyle(body: arc(0.2, L(0.8, 0.34)), shade: arc(0.28, L(0.76, 0.31)), lightFromLeft: false, lit: arc(0.12, L(0.84, 0.38))))
    k.range(k.authored([peak(0.08, 0.53, -0.25, 0.42), peak(0.45, 0.56, 0.2, 0.75), peak(0.86, 0.51, 0.6, 1.25)], seed: 5),
      base: h * 0.72, roughness: 0.03,
      RangeStyle(body: arc(0.42, L(0.74, 0.29)), shade: arc(0.5, L(0.71, 0.27)), lightFromLeft: false, lit: arc(0.34, L(0.78, 0.32))))
    // Two forest bands, each a step nearer, darker and further along the arc.
    let floor = k.ground(seed: 7, base: 0.76, amplitude: 0.03, scale: 160)
    k.pineRidge(seed: 9, ground: { x in floor(x) - h * 0.05 }, height: 0.035, accents: 0.04, arc(0.58, L(0.7, 0.25)))
    // The middle band: a fine ridge across the valley, lit on the right.
    k.pineRidge(seed: 6, ground: floor, height: 0.055, accents: 0.1, arc(0.75, L(0.64, 0.21)), lit: arc(0.62, L(0.69, 0.25)))
    // A quiet rolling hill nearer on the left, falling away under the near
    // slope, lit along its crest.
    let hill = k.curve(CGPoint(x: -10, y: h * 0.8), [
      (CGPoint(x: k.fromLeft(0.12), y: h * 0.775), CGPoint(x: k.fromLeft(0.3), y: h * 0.8), CGPoint(x: k.fromLeft(0.48), y: h * 0.86)),
      (CGPoint(x: k.fromLeft(0.62), y: h * 0.9), CGPoint(x: k.fromLeft(0.8), y: h * 0.92), CGPoint(x: w + 10, y: h * 0.93)),
    ])
    let hillShape = k.silhouette(hill)
    k.fill(hillShape, arc(0.86, L(0.61, 0.18)))
    k.rim(hillShape, offset: CGPoint(x: 4, y: 3), from: k.fromLeft(0.0), to: k.fromLeft(0.45), arc(0.74, L(0.66, 0.22)))
    // The near slope enters from the right, lit along its crest, with three
    // big pines of unequal size standing on it.
    let slope = CGMutablePath()
    k.smooth(slope, through: [(0.5, 1.04), (0.62, 0.86), (0.74, 0.76), (0.86, 0.7), (0.96, 0.675), (1.06, 0.67)]
      .map { CGPoint(x: k.fromRight($0.0), y: h * $0.1) })
    slope.addLine(to: CGPoint(x: w + 10, y: h + 4))
    slope.closeSubpath()
    let near = arc(0.95, L(0.58, 0.15)), nearLit = arc(0.85, L(0.66, 0.21))
    k.fill(slope, near)
    k.rim(slope, offset: CGPoint(x: 4, y: 3.5), from: k.fromRight(0.58), to: k.fromRight(0.9), nearLit)
    for (x, tall, seed) in [(0.965, 0.5, 13 as UInt64), (0.9, 0.34, 14), (0.835, 0.2, 15)] {
      let foot = h * 0.675 + max(0, k.fromRight(0.96) - k.fromRight(x)) * 0.32
      k.forest(seed: seed, ground: { _ in foot }, height: (h * tall)...(h * tall), density: 1, from: k.fromRight(x),
        to: k.fromRight(x) + 0.5, near, groundDepth: 0.1, lit: nearLit)
    }
    k.tufts([CGPoint(x: k.fromRight(0.73), y: h * 0.765), CGPoint(x: k.fromRight(0.79), y: h * 0.728)], height: 7, seed: 16, near)
  }

  // Pal-tola boats under sail on a wide river at sunset. Colour runs on one
  // arc: gold at the horizon, turning coral toward the zenith and the near
  // water; the saffron cloth sits in the middle of it and owns the colour,
  // over quiet, greyer water. A sun cut by bands sets behind it.
  fileprivate static func saffronSails(_ k: IllustrationCanvas, _ night: Bool) {
    let w = k.width, h = k.height, horizon = h * 0.46
    let arc = night ? ColorArc(far: (300, 0.045), near: (262, 0.06), night: true) : ColorArc(far: (78, 0.075), near: (28, 0.09))
    let L: (Double, Double) -> Double = { day, dark in night ? dark : day }
    k.fill(nil, top: 0, bottom: horizon, [(0, arc(0.85, L(0.82, 0.19)), 1), (0.55, arc(0.4, L(0.88, 0.25)), 1), (1, arc(0, L(0.93, 0.35)), 1)])
    let sunRadius = h * 0.13
    let light = CGPoint(x: k.sx(0.36), y: night ? h * 0.17 : horizon - sunRadius * 0.45)
    if night {
      k.stars(seed: 81, top: 0, horizon: horizon * 0.75, density: 3, c(0xEEF0FA))
      k.moon(light, radius: 6.5, c(0xF3EEE0), halo: arc(0.3, 0.6))
    } else {
      // One weak, continuous glow; the cut disc carries the sun.
      k.glow(at: light, radius: sunRadius * 2.4, c(0xFFF1D6), alpha: 0.4)
      k.stripedSun(light, radius: sunRadius, c(0xFFF4DE), cuts: 4, floor: 0.42)
    }
    // One quiet cloud group, a small step off the sky.
    k.cloud(at: CGPoint(x: k.sx(0.8), y: h * 0.15), width: 120, seed: 91, lit: arc(0.55, L(0.88, 0.25)), rim: arc(0.8, L(0.83, 0.22)))
    // Distant banks: cooler and greyer than anything near.
    let farBank = arc(0.2, L(0.84, 0.29), vivid: 0.45), bank = arc(0.45, L(0.78, 0.24), vivid: 0.5)
    k.fill(CGRect(x: -4, y: horizon - 1.5, width: w + 8, height: 3), farBank)
    k.treeline(seed: 89, base: horizon - 1, height: 3.5, from: -4, to: w + 4, farBank)
    k.treeline(seed: 82, base: horizon - 0.5, height: 7, from: -4, to: k.sx(0.16), bank)
    k.treeline(seed: 84, base: horizon - 0.5, height: 8, from: k.sx(0.72), to: w + 4, bank)
    // Quiet water, paler and greyer than the cloth so the sail owns the colour.
    k.fill(k.below(horizon), top: horizon, bottom: h, [(0, arc(0.1, L(0.89, 0.31), vivid: 0.6), 1), (1, arc(0.6, L(0.82, 0.2), vivid: 0.6), 1)])
    // A few uneven fragments where the light meets the water.
    k.glints(around: light.x, top: horizon + 3, rows: 4, width: night ? 26 : sunRadius * 1.5, night ? c(0xDCDDF0) : c(0xFFF4DE),
      alpha: night ? 0.4 : 0.6, seed: 92)
    let hull = night ? arc(1, 0.14) : arc(0.9, 0.4, vivid: 0.7)
    let cloth = night ? arc(0.35, 0.56, vivid: 0.9) : arc(0.45, 0.72, vivid: 1.6)
    let shade = night ? arc(0.55, 0.47, vivid: 0.9) : arc(0.62, 0.63, vivid: 1.6)
    let repairs = night ? [arc(0.45, 0.55)] : [arc(0.6, 0.66, vivid: 1.5), arc(0.3, 0.77, vivid: 1.4)]
    // A small boat far off, hazed toward the water; the hero near, filling the stage.
    let haze = arc(0.1, L(0.87, 0.3), vivid: 0.6)
    for (x, y, sail, facing, seed, far) in [(0.13, 0.49, 0.14, -1.0, 87 as UInt64, true), (0.64, 0.545, 0.34, 1.0, 88 as UInt64, false)] {
      let at = CGPoint(x: k.sx(x), y: h * y)
      let mix = far ? 0.5 : 0
      let boat = {
        k.sailboat(at: at, sail: h * sail, facing: facing, hull.mixed(haze, mix), cloth: cloth.mixed(haze, mix),
          shade: shade.mixed(haze, mix), repairs: far ? [] : repairs, seed: seed)
      }
      k.mirror(about: at.y, alpha: night ? 0.22 : 0.3, squash: 0.72, broken: true, boat)
      boat()
    }
    // The near bank enters from the right: a low shoreline that steps up,
    // lit only where it turns to the sun.
    let spit = CGMutablePath()
    k.smooth(spit, through: [(0.6, 1.04), (0.7, 0.82), (0.8, 0.71), (0.9, 0.66), (1.0, 0.632), (1.06, 0.625)]
      .map { CGPoint(x: k.fromRight($0.0), y: h * $0.1) })
    spit.addLine(to: CGPoint(x: w + 10, y: h + 4))
    spit.closeSubpath()
    let ground = arc(0.85, L(0.68, 0.15), vivid: 0.9), groundLit = arc(0.7, L(0.75, 0.21), vivid: 0.9)
    k.fill(spit, ground)
    k.rim(spit, offset: CGPoint(x: -4, y: 3.5), from: k.fromRight(0.68), to: k.fromRight(0.95), groundLit)
    k.tufts([CGPoint(x: k.fromRight(0.76), y: h * 0.75), CGPoint(x: k.fromRight(0.84), y: h * 0.69), CGPoint(x: k.fromRight(0.89), y: h * 0.666)],
      height: 9, seed: 94, ground)
    // One main palm leaning over the water, a second crown partly behind it.
    let trunkColor = arc(0.92, L(0.6, 0.12), vivid: 0.8), frondLit = arc(0.75, L(0.68, 0.2), vivid: 0.9)
    k.nearPalm(base: CGPoint(x: k.fromRight(0.925), y: h * 0.66), height: h * 0.34, lean: -0.08, seed: 86,
      trunkColor.mixed(ground, 0.4), lit: frondLit.mixed(ground, 0.4), nuts: trunkColor)
    k.nearPalm(base: CGPoint(x: k.fromRight(0.985), y: h * 0.64), height: h * 0.52, lean: -0.26, seed: 85,
      trunkColor, lit: frondLit, nuts: arc(1, L(0.5, 0.1)))
  }

  // A still lake doubling one snow summit between two dark shores. Colour runs
  // on one arc: pale aqua at the horizon, blue at the zenith and the shores;
  // the far summit leans violet, the ridge in front of it a muted teal, so
  // each plane reads on its own.
  fileprivate static func mirrorLake(_ k: IllustrationCanvas, _ night: Bool) {
    let w = k.width, h = k.height, lake = h * 0.48
    let arc = night ? ColorArc(far: (232, 0.035), near: (262, 0.05), night: true) : ColorArc(far: (190, 0.03), near: (245, 0.06))
    let far = night ? ColorArc(far: (268, 0.03), near: (262, 0.045), night: true) : ColorArc(far: (262, 0.03), near: (255, 0.045))
    let L: (Double, Double) -> Double = { day, dark in night ? dark : day }
    let shore = arc(0.85, L(0.64, 0.18)), shoreLit = arc(0.7, L(0.71, 0.24))
    let sky = {
      k.fill(nil, top: 0, bottom: lake, [(0, arc(0.85, L(0.84, 0.16)), 1), (0.6, arc(0.35, L(0.9, 0.21)), 1), (1, arc(0, L(0.94, 0.28)), 1)])
    }
    let land = {
      // The summit stands off centre with a shoulder to its right; a lower
      // ridge in front hides its left foot.
      k.range(k.authored([peak(0.43, 0.25, 0.12, 0.8), peak(0.55, 0.33, 0.4, 0.74), peak(0.15, 0.36, -0.15, 0.38),
        peak(0.86, 0.33, 0.62, 1.12)], seed: 23), base: lake, roughness: 0.008,
        RangeStyle(body: far(0.3, L(0.8, 0.31)), shade: far(0.45, L(0.75, 0.28)),
          snow: (night ? arc(0.1, 0.52, vivid: 0.5) : c(0xF6F8F4), far(0.3, L(0.88, 0.42), vivid: 0.5), 0.3),
          lightFromLeft: false, lit: far(0.2, L(0.84, 0.36))))
      k.range(k.authored([peak(0.25, 0.385, 0.0, 0.47), peak(0.7, 0.405, 0.52, 0.9)], seed: 22), base: lake, roughness: 0.01,
        RangeStyle(body: arc(0.45, L(0.74, 0.25), vivid: 0.7), shade: arc(0.55, L(0.7, 0.23), vivid: 0.7),
          lightFromLeft: false, lit: arc(0.35, L(0.78, 0.28), vivid: 0.7)))
      // The far shore: a fine, even forest along the water.
      k.pineRidge(seed: 27, ground: { _ in lake + 1 }, height: 0.03, accents: 0.04, arc(0.6, L(0.7, 0.22)),
        lit: arc(0.5, L(0.75, 0.26)))
      // Two uneven shore masses, open water between them.
      for (centre, rise, spread, from, to, seed) in [(-0.04, 0.075, 0.22, -0.2, 0.3, 24 as UInt64), (1.03, 0.055, 0.2, 0.76, 1.2, 25 as UInt64)] {
        let cx = k.sx(centre), r = k.stageWidth * spread
        let top: (Double) -> Double = { x in let d = (x - cx) / r; return lake - h * rise * exp(-d * d) }
        let x0 = k.sx(from), x1 = k.sx(to)
        k.fill(k.band(top: top, bottom: { _ in lake + 1 }), shore)
        k.forest(seed: seed, ground: { x in top(x) + 2 }, height: 12...34, density: 0.55, from: x0, to: x1, shore,
          tallness: { x in 0.45 + 0.9 * exp(-pow((x - cx) / r, 2)) }, groundDepth: 3, lit: shoreLit)
      }
      k.fill(CGRect(x: -4, y: lake - 1.2, width: w + 8, height: 1.6), shore)
    }
    sky()
    // The sun and clouds stay out of the reflection: doubled, they read as stray shapes.
    if night {
      k.stars(seed: 21, top: 0, horizon: h * 0.34, density: 4, c(0xEAF2FF))
      k.moon(CGPoint(x: k.sx(0.8), y: h * 0.17), radius: 6.5, c(0xF2EFE6), halo: arc(0.3, 0.6))
    } else {
      let sun = CGPoint(x: k.sx(0.82), y: h * 0.16)
      k.glow(at: sun, radius: h * 0.16, c(0xFFFCF2), alpha: 0.45)
      k.disc(sun, radius: h * 0.045, c(0xFFFDF6))
    }
    // Two quiet clouds, only a step off the sky.
    k.cloud(at: CGPoint(x: k.sx(0.2), y: h * 0.17), width: 96, seed: 28, lit: arc(0.2, L(0.95, 0.24)), rim: arc(0.5, L(0.89, 0.2)))
    k.cloud(at: CGPoint(x: k.sx(0.6), y: h * 0.09), width: 66, seed: 29, lit: arc(0.3, L(0.94, 0.22)), rim: arc(0.65, L(0.88, 0.19)),
      alpha: 0.85)
    land()
    k.mirror(about: lake) { sky(); land() }
    k.fill(k.below(lake), top: lake, bottom: h, [(0, arc(0.5, L(0.84, 0.24)), 0.42), (1, arc(0.85, L(0.76, 0.17)), 0.78)])
    // The reflection interrupted twice by muted, water-coloured cuts.
    let cut = arc(0.3, L(0.9, 0.3))
    k.glints(around: k.sx(0.38), top: lake + 8, rows: 2, width: 150, cut, alpha: night ? 0.45 : 0.6, seed: 26)
    k.glints(around: k.sx(0.75), top: lake + 18, rows: 1, width: 80, cut, alpha: night ? 0.35 : 0.5, seed: 30)
    // The near bank enters from the left: a low, uneven shore lit only on its
    // sunward shelf, three pines of unequal size standing close on it.
    let bank = CGMutablePath()
    bank.move(to: CGPoint(x: -10, y: h + 4))
    k.smooth(bank, through: [(-0.06, 0.598), (0.06, 0.607), (0.14, 0.64), (0.22, 0.7), (0.31, 0.82), (0.38, 1.04)]
      .map { CGPoint(x: k.fromLeft($0.0), y: h * $0.1) })
    bank.closeSubpath()
    let near = arc(0.95, L(0.6, 0.13)), nearLit = arc(0.85, L(0.67, 0.2))
    k.fill(bank, near)
    k.rim(bank, offset: CGPoint(x: -5, y: 4), from: k.fromLeft(0.07), to: k.fromLeft(0.26), nearLit)
    k.boulders([(k.fromLeft(0.2), h * 0.672, 5), (k.fromLeft(0.235), h * 0.705, 3.2)], seed: 34, near, lit: nearLit)
    k.tufts([CGPoint(x: k.fromLeft(0.12), y: h * 0.628), CGPoint(x: k.fromLeft(0.17), y: h * 0.655)], height: 8, seed: 35, near)
    for (x, tall, seed) in [(0.035, 0.66, 31 as UInt64), (0.083, 0.4, 32), (0.118, 0.24, 33)] {
      let foot = h * 0.605 + max(0, k.fromLeft(x) - k.fromLeft(0.06)) * 0.45
      k.forest(seed: seed, ground: { _ in foot }, height: (h * tall)...(h * tall), density: 1, from: k.fromLeft(x), to: k.fromLeft(x) + 0.5,
        near, groundDepth: 0.1, lit: nearLit)
    }
  }

  // A tidal channel in the Sundarbans: mangrove banks on their roots, a nouka
  // coming home. Colour runs on one arc: gold at the horizon, through khaki,
  // to the olive of the near banks; by night, slate blue to a deep blue-green.
  fileprivate static func mangroveDelta(_ k: IllustrationCanvas, _ night: Bool) {
    let w = k.width, h = k.height, horizon = h * 0.45
    let arc = night ? ColorArc(far: (238, 0.04), near: (200, 0.045), night: true) : ColorArc(far: (86, 0.07), near: (132, 0.055))
    let L: (Double, Double) -> Double = { day, dark in night ? dark : day }
    k.fill(nil, top: 0, bottom: horizon, [(0, arc(0.5, L(0.86, 0.19), vivid: 0.7), 1), (0.6, arc(0.2, L(0.9, 0.25)), 1), (1, arc(0, L(0.94, 0.34)), 1)])
    if night {
      k.stars(seed: 51, top: 0, horizon: horizon * 0.7, density: 2.5, c(0xE8EFFA))
    } else {
      let sun = CGPoint(x: k.sx(0.36), y: h * 0.36)
      k.glow(at: sun, radius: h * 0.24, c(0xFFF4DA), alpha: 0.5)
      k.disc(sun, radius: h * 0.065, c(0xFFF5DE))
    }
    let far = arc(0.22, L(0.79, 0.29))
    let land = arc(0.32, L(0.76, 0.26))
    let near = arc(0.85, L(0.66, 0.2), vivid: 1.15)
    let nearLit = arc(0.72, L(0.72, 0.25), vivid: 1.15)
    let mudFace = arc(0.95, L(0.6, 0.15), vivid: 1.1)
    let crestLit = arc(0.6, L(0.77, 0.29), vivid: 1.1)
    // The farthest shore in haze, then the near forest edge in front of it.
    k.treeline(seed: 57, base: horizon + 0.5, height: h * 0.03, from: -4, to: w + 4, arc(0.08, L(0.85, 0.32)))
    k.treeline(seed: 53, base: horizon + 1, height: h * 0.05, from: -4, to: w + 4, far)
    k.palm(base: CGPoint(x: k.sx(0.1), y: horizon + 1), height: h * 0.19, lean: 0.07, seed: 60, far)
    k.palm(base: CGPoint(x: k.sx(0.135), y: horizon + 1), height: h * 0.14, lean: -0.08, seed: 61, far)
    k.palm(base: CGPoint(x: k.sx(0.64), y: horizon + 1), height: h * 0.11, lean: 0.04, seed: 62, far)
    k.fill(CGRect(x: -4, y: horizon + 1, width: w + 8, height: h - horizon + 4), land)
    // The channel lies flat on the water plane: it widens steadily toward us and
    // swings through two shallow S-bends that don't share a height.
    let centre: (Double) -> Double = { y in
      let d = (y - horizon) / h
      return k.sx(0.42) + k.stageWidth * (0.05 * sin(d * 26) * exp(-d * 2.5) + 0.25 * d * d)
    }
    let halfWidth: (Double) -> Double = { y in 2.5 + (y - horizon) * 1.55 }
    let leftEdge: (Double) -> Double = { y in centre(y) - halfWidth(y) }
    let rightEdge: (Double) -> Double = { y in centre(y) + halfWidth(y) }
    let channel = CGMutablePath()
    var y = horizon + 1
    channel.move(to: CGPoint(x: centre(y), y: y))
    while y <= h + 4 { channel.addLine(to: CGPoint(x: leftEdge(y), y: y)); y += 2 }
    while y >= horizon + 1 { channel.addLine(to: CGPoint(x: rightEdge(y), y: y)); y -= 2 }
    channel.closeSubpath()
    let silt = arc(0.3, L(0.8, 0.31), vivid: 0.7)
    // The water carries the sky: light at the far reach, a step cooler near us.
    k.fill(channel, top: horizon, bottom: h, [(0, arc(0.05, L(0.92, 0.37)), 1), (0.4, arc(0.2, L(0.89, 0.32)), 1),
      (1, arc(0.4, L(0.85, 0.26)), 1)])
    k.context.saveGState()
    k.context.addPath(channel); k.context.clip()
    k.waterBreaks(seed: 56, top: horizon + 4, count: night ? 3 : 4, spacing: 5, night ? c(0xB8CAD6) : c(0xF7E6BC),
      alpha: 0.7, around: centre(horizon + 12), scale: night ? 0.6 : 0.9)
    // A low silt bar off the right bank: blunt and rounded, its own muted colour,
    // with a narrow pale waterline along its edge.
    let barY = h * 0.565, barRoot = rightEdge(barY) + 4, barReach = halfWidth(barY) * 0.55
    let bar = CGMutablePath()
    bar.move(to: CGPoint(x: barRoot, y: barY - h * 0.03))
    bar.addCurve(to: CGPoint(x: barRoot - barReach, y: barY + h * 0.006),
      control1: CGPoint(x: barRoot - barReach * 0.5, y: barY - h * 0.034), control2: CGPoint(x: barRoot - barReach * 1.05, y: barY - h * 0.018))
    let nearEdge = CGMutablePath()
    nearEdge.move(to: CGPoint(x: barRoot - barReach, y: barY + h * 0.006))
    nearEdge.addCurve(to: CGPoint(x: barRoot, y: barY + h * 0.036),
      control1: CGPoint(x: barRoot - barReach * 0.95, y: barY + h * 0.028), control2: CGPoint(x: barRoot - barReach * 0.4, y: barY + h * 0.038))
    bar.addPath(nearEdge)
    bar.closeSubpath()
    k.fill(bar, silt)
    k.context.addPath(nearEdge)
    k.context.setStrokeColor((night ? c(0x6C8C96) : c(0xF6F0D6)).cg(0.9))
    k.context.setLineWidth(1.4)
    k.context.strokePath()
    k.context.restoreGState()
    let boatAt = CGPoint(x: centre(h * 0.515) - 4, y: h * 0.515)
    let boat = {
      k.nouka(at: boatAt, length: 46, arc(1, L(0.52, 0.13), vivid: 0.7), roof: arc(0.9, L(0.58, 0.17), vivid: 0.7))
    }
    k.mirror(about: boatAt.y + 1, alpha: night ? 0.18 : 0.22, squash: 0.6, broken: true, boat)
    boat()
    if night {
      let lantern = CGPoint(x: centre(h * 0.515) - 6, y: h * 0.5)
      k.glow(at: lantern, radius: 12, c(0xFFD08A), alpha: 0.5)
      k.disc(lantern, radius: 1.3, c(0xFFE2A6))
    }
    // Near banks: a raised mangrove bank on each side whose crown runs level,
    // then slopes diagonally down to meet the water at its own height, the
    // left bank upstream of the right one.
    let edgeLine = arc(0.3, L(0.83, 0.38), vivid: 0.6)
    for (side, meet, run, seed) in [(-1.0, h * 0.585, 0.2, 70 as UInt64), (1.0, h * 0.635, 0.24, 72 as UInt64)] {
      let waterX = side < 0 ? leftEdge(meet) : rightEdge(meet)
      let crestY = h * (side < 0 ? 0.51 : 0.5)
      let shoulder = waterX + side * k.stageWidth * run
      let wobble = SceneNoise(seed: seed)
      let top: (Double) -> Double = { x in
        let u = min(1, max(0, (x - shoulder) / (waterX - shoulder)))
        let ease = u * u * (3 - 2 * u)
        return crestY + (meet - crestY) * ease + h * 0.008 * wobble.fractal(x / 30, octaves: 2)
      }
      let bank = CGMutablePath()
      let outer = side < 0 ? -10.0 : w + 10
      bank.move(to: CGPoint(x: outer, y: h + 4))
      var x = outer
      while (waterX - x) * side < 0 { bank.addLine(to: CGPoint(x: x, y: top(x))); x -= side * 2 }
      // Below the meeting point the bank follows the widening water's edge.
      var yy = meet
      while yy <= h + 4 { bank.addLine(to: CGPoint(x: (side < 0 ? leftEdge(yy) : rightEdge(yy)) - side * 1, y: yy)); yy += 3 }
      bank.closeSubpath()
      k.fill(bank, near)
      // The bank's face to the water in shadow, its top lit from the low sun.
      let span = (min(outer, waterX) - 20, max(outer, waterX) + 20)
      k.rim(bank, offset: CGPoint(x: side * 8, y: 0), from: span.0, to: span.1, mudFace)
      k.rim(bank, offset: CGPoint(x: 3, y: 3.5), from: span.0, to: span.1, crestLit)
      // A pale line of wet mud where the bank meets the water.
      let mud = CGMutablePath()
      mud.move(to: CGPoint(x: waterX, y: meet))
      yy = meet
      while yy <= h + 4 { mud.addLine(to: CGPoint(x: (side < 0 ? leftEdge(yy) : rightEdge(yy)) - side * 1, y: yy)); yy += 3 }
      k.context.addPath(mud)
      k.context.setStrokeColor(edgeLine.cg(0.8))
      k.context.setLineWidth(1.2)
      k.context.strokePath()
      // The mangrove stands back from the slope; a low, continuous treeline
      // carries it out to the flank.
      let standEnd = shoulder - side * k.stageWidth * 0.02
      k.treeline(seed: seed &+ 1, base: crestY + 2, height: h * 0.07, from: min(outer, standEnd), to: max(outer, standEnd), near)
      let crowns: [(Double, Double)] = side < 0 ? [(-0.06, 30), (0.06, 34)] : [(0.86, 32), (0.99, 28)]
      for (cx, size) in crowns {
        let px = k.sx(cx)
        k.canopy(center: CGPoint(x: px, y: crestY - size * 0.35), rx: size, ry: size * 0.66, seed: seed &+ UInt64(cx * 100 + 50),
          near, lit: nearLit)
      }
      // One mangrove stands down at the water on two or three arching prop
      // roots that leave the bank and land in the channel.
      let standX = waterX + side * 6, rootTop = top(standX) - 8
      let roots = CGMutablePath()
      // A short trunk, then roots splaying outward on both sides like a tent,
      // the channel-side ones longest, landing in the shallows.
      roots.move(to: CGPoint(x: standX, y: rootTop - 6)); roots.addLine(to: CGPoint(x: standX, y: rootTop))
      for (i, reach) in [-6.0, 5.0, 12.0].enumerated() {
        let r = -side * reach
        let foot = CGPoint(x: standX + r, y: meet + 1.5 + Double(i))
        roots.move(to: CGPoint(x: standX + r * 0.12, y: rootTop))
        roots.addQuadCurve(to: foot, control: CGPoint(x: standX + r * 0.95, y: rootTop + 1))
      }
      k.context.addPath(roots)
      k.context.setStrokeColor(near.cg())
      k.context.setLineWidth(1.4)
      k.context.setLineCap(.round)
      k.context.strokePath()
      k.canopy(center: CGPoint(x: standX, y: rootTop - 10), rx: 15, ry: 9, seed: seed &+ 9, near, lit: nearLit)
    }
    k.nearPalm(base: CGPoint(x: k.sx(0.915), y: h * 0.505), height: h * 0.27, lean: -0.1, seed: 63, near, lit: nearLit, nuts: mudFace)
    if night {
      for (x, y) in [(0.12, 0.45), (0.9, 0.41), (0.24, 0.5)] {
        k.glow(at: CGPoint(x: k.sx(x), y: h * y), radius: 4.5, c(0xE6F59A), alpha: 0.5)
        k.disc(CGPoint(x: k.sx(x), y: h * y), radius: 0.7, c(0xF4FFC2))
      }
    } else {
      k.bird(at: CGPoint(x: k.sx(0.58), y: h * 0.22), span: 2.8, arc(0.6, 0.6), alpha: 0.8)
      k.bird(at: CGPoint(x: k.sx(0.62), y: h * 0.19), span: 2.2, arc(0.6, 0.6), alpha: 0.8)
    }
  }

  // A fire lookout on a shelf of the far slope of an open valley. Colour runs
  // on one arc: gold at the horizon, through sage, to teal at the zenith and
  // in the nearest trees.
  fileprivate static func lookoutValley(_ k: IllustrationCanvas, _ night: Bool) {
    let w = k.width, h = k.height
    let arc = night ? ColorArc(far: (200, 0.035), near: (178, 0.05), night: true) : ColorArc(far: (82, 0.075), near: (165, 0.06))
    let L: (Double, Double) -> Double = { day, dark in night ? dark : day }
    k.fill(nil, top: 0, bottom: h * 0.62, [(0, arc(0.9, L(0.86, 0.21)), 1), (0.6, arc(0.3, L(0.91, 0.27)), 1), (1, arc(0, L(0.94, 0.33)), 1)])
    if night {
      k.stars(seed: 11, top: 0, horizon: h * 0.34, density: 3, c(0xF0F2EA))
    } else {
      let sun = CGPoint(x: k.sx(0.18), y: h * 0.2)
      k.glow(at: sun, radius: h * 0.22, c(0xFFF6DE), alpha: 0.5)
      k.disc(sun, radius: h * 0.06, c(0xFFF8E6))
    }
    // The far range, lit from the upper left.
    k.range(k.authored([peak(0.12, 0.4, -0.25, 0.5), peak(0.44, 0.44, 0.2, 0.86), peak(0.92, 0.39, 0.66, 1.3)], seed: 14),
      base: h * 0.6, roughness: 0.02,
      RangeStyle(body: arc(0.18, L(0.83, 0.33)), shade: arc(0.24, L(0.8, 0.3)), lit: arc(0.1, L(0.87, 0.37))))
    let farFloor = k.ground(seed: 16, base: 0.6, amplitude: 0.015, scale: 120)
    k.pineRidge(seed: 17, ground: farFloor, height: 0.03, accents: 0.04, arc(0.32, L(0.78, 0.28)))
    // The valley floor.
    k.fill(k.below(h * 0.58), top: h * 0.58, bottom: h, [(0, arc(0.4, L(0.77, 0.26)), 1), (1, arc(0.5, L(0.74, 0.24)), 1)])
    // Two broad slopes meeting in an open V, each crested with forest. Light
    // comes from the upper left: crests lit, pines lit on their left halves.
    let leftSlope: (Double) -> Double = { x in
      // Past the valley floor it keeps falling, out of the frame.
      if x > k.sx(0.5) { let d = x - k.sx(0.5); return h * 0.72 + d * 1.2 + d * d * 0.012 }
      let t = max(0, (x - k.sx(-0.1)) / (k.sx(0.5) - k.sx(-0.1)))
      return h * (0.36 + 0.36 * t * t * (3 - 2 * t))
    }
    // The far slope swells as it climbs, then eases toward the right edge.
    let slopeY: (Double) -> Double = { x in
      let t = (x - k.sx(0.38)) / (k.sx(1.12) - k.sx(0.38))
      return t < 0 ? h * 0.7 - h * 0.4 * t + h * 0.9 * t * t : h * 0.7 - h * 0.4 * (1 - pow(1 - min(1, t), 1.2))
    }
    let slopeColor = arc(0.55, L(0.73, 0.25)), slopeLit = arc(0.45, L(0.78, 0.29))
    let farSlope = k.silhouette(slopeY)
    k.fill(farSlope, slopeColor)
    k.rim(farSlope, offset: CGPoint(x: 3, y: 3.5), from: k.sx(0.36), to: k.sx(0.62), slopeLit)
    let towerX = k.sx(0.66)
    // A small level shelf cut into the slope for the tower's feet.
    let shelfTop = slopeY(towerX) - 5
    let shelf = CGMutablePath()
    shelf.move(to: CGPoint(x: towerX - 34, y: slopeY(towerX - 34) + 2))
    shelf.addQuadCurve(to: CGPoint(x: towerX - 14, y: shelfTop), control: CGPoint(x: towerX - 24, y: shelfTop))
    shelf.addLine(to: CGPoint(x: towerX + 14, y: shelfTop))
    shelf.addQuadCurve(to: CGPoint(x: towerX + 30, y: slopeY(towerX + 30) + 2), control: CGPoint(x: towerX + 22, y: shelfTop))
    shelf.closeSubpath()
    k.fill(shelf, slopeColor)
    let tower = arc(0.85, L(0.52, 0.12))
    if night {
      // A cool rim on the moonward side keeps the structure, not only the window.
      k.lookout(base: CGPoint(x: towerX - 0.9, y: shelfTop + 1), height: h * 0.21, c(0x4E7672))
    }
    k.lookout(base: CGPoint(x: towerX, y: shelfTop + 1), height: h * 0.21, tower, window: night ? c(0xFFD18C) : nil)
    k.pineRidge(seed: 19, ground: { x in slopeY(x) + 2 }, height: 0.05, from: k.sx(0.79), accents: 0.2,
      arc(0.68, L(0.68, 0.21)), lit: arc(0.56, L(0.73, 0.25)), litOnRight: false, groundDepth: 1)
    let leftShape = k.silhouette(leftSlope)
    k.fill(leftShape, arc(0.62, L(0.71, 0.23)))
    k.rim(leftShape, offset: CGPoint(x: 3, y: 3.5), from: k.sx(0.2), to: k.sx(0.56), arc(0.5, L(0.76, 0.27)))
    k.pineRidge(seed: 20, ground: { x in leftSlope(x) + 1 }, height: 0.045, to: k.sx(0.36), accents: 0.18, arc(0.72, L(0.66, 0.2)),
      lit: arc(0.6, L(0.71, 0.24)), litOnRight: false)
    // Near banks at both edges, lit along their crests, carrying the nearest
    // and largest pines. The right bank stays low so the tower keeps its sky.
    let near = arc(0.95, L(0.6, 0.15)), nearLit = arc(0.85, L(0.67, 0.21))
    let rightBank = CGMutablePath()
    k.smooth(rightBank, through: [(0.64, 1.04), (0.74, 0.8), (0.84, 0.68), (0.93, 0.62), (1.0, 0.6), (1.06, 0.6)]
      .map { CGPoint(x: k.fromRight($0.0), y: h * $0.1) })
    rightBank.addLine(to: CGPoint(x: w + 10, y: h + 4))
    rightBank.closeSubpath()
    k.fill(rightBank, near)
    k.rim(rightBank, offset: CGPoint(x: 3, y: 3.5), from: k.fromRight(0.66), to: k.fromRight(0.9), nearLit)
    for (x, tall, seed) in [(0.975, 0.4, 18 as UInt64), (0.925, 0.27, 22)] {
      let foot = h * 0.605 + max(0, k.fromRight(0.97) - k.fromRight(x)) * 0.3
      k.forest(seed: seed, ground: { _ in foot }, height: (h * tall)...(h * tall), density: 1, from: k.fromRight(x),
        to: k.fromRight(x) + 0.5, near, groundDepth: 0.1, lit: nearLit, litOnRight: false)
    }
    let leftBank = CGMutablePath()
    leftBank.move(to: CGPoint(x: -10, y: h + 4))
    k.smooth(leftBank, through: [(-0.06, 0.6), (0.04, 0.61), (0.12, 0.68), (0.2, 0.82), (0.25, 1.04)]
      .map { CGPoint(x: k.fromLeft($0.0), y: h * $0.1) })
    leftBank.closeSubpath()
    k.fill(leftBank, near)
    k.rim(leftBank, offset: CGPoint(x: 3, y: 3.5), from: k.fromLeft(0.0), to: k.fromLeft(0.2), nearLit)
    for (x, tall, seed) in [(0.02, 0.58, 21 as UInt64), (0.065, 0.38, 23)] {
      let foot = h * 0.61 + max(0, k.fromLeft(x) - k.fromLeft(0.04)) * 0.4
      k.forest(seed: seed, ground: { _ in foot }, height: (h * tall)...(h * tall), density: 1, from: k.fromLeft(x),
        to: k.fromLeft(x) + 0.5, near, groundDepth: 0.1, lit: nearLit, litOnRight: false)
    }
  }

  // Kash in bloom on a river char under an autumn sky. Colour runs on one
  // arc: a pale haze at the horizon, turning periwinkle toward the zenith and
  // the near water; the white plumes and the warm sand stand against it.
  fileprivate static func silverReeds(_ k: IllustrationCanvas, _ night: Bool) {
    let w = k.width, h = k.height, horizon = h * 0.48
    let arc = night ? ColorArc(far: (322, 0.035), near: (285, 0.045), night: true) : ColorArc(far: (215, 0.022), near: (268, 0.055))
    let L: (Double, Double) -> Double = { day, dark in night ? dark : day }
    k.fill(nil, top: 0, bottom: horizon, [(0, arc(0.85, L(0.8, 0.18)), 1), (0.6, arc(0.4, L(0.87, 0.23)), 1), (1, arc(0, L(0.94, 0.31)), 1)])
    if night {
      k.stars(seed: 91, top: 0, horizon: horizon * 0.75, density: 3, c(0xF0EAF6))
      k.moon(CGPoint(x: k.sx(0.76), y: h * 0.18), radius: 6.5, c(0xF3EEE6), halo: arc(0.4, 0.6))
    } else {
      // Quiet autumn clouds, only a step off the sky.
      k.cloud(at: CGPoint(x: k.sx(0.42), y: h * 0.25), width: 110, seed: 92, lit: arc(0.2, 0.95, vivid: 0.5), rim: arc(0.6, 0.9, vivid: 0.6))
      k.cloud(at: CGPoint(x: k.sx(0.8), y: h * 0.15), width: 70, seed: 93, lit: arc(0.3, 0.94, vivid: 0.5), rim: arc(0.7, 0.9, vivid: 0.6),
        alpha: 0.9)
    }
    // A far shore in haze, then nearer stretches of grove.
    let farBank = arc(0.2, L(0.84, 0.29)), bank = arc(0.4, L(0.74, 0.25))
    k.fill(CGRect(x: -4, y: horizon - 1, width: w + 8, height: 2.5), farBank)
    k.treeline(seed: 97, base: horizon - 0.5, height: h * 0.018, from: -4, to: w + 4, farBank)
    k.treeline(seed: 94, base: horizon, height: h * 0.035, from: k.sx(0.3), to: k.sx(0.72), bank)
    k.treeline(seed: 95, base: horizon, height: h * 0.025, from: k.sx(0.86), to: w + 4, bank)
    k.fill(k.below(horizon + 1), top: horizon, bottom: h, [(0, arc(0.15, L(0.88, 0.3)), 1), (1, arc(0.75, L(0.79, 0.21)), 1)])
    k.waterBreaks(seed: 96, top: horizon + 5, count: 4, spacing: 7, night ? c(0x8C86A6) : c(0xF6F7FB), alpha: 0.55, around: k.sx(0.62))
    let sand = night ? arc(0.05, 0.32, vivid: 0.9) : ThemeColor(oklab: (0.9, 0.012, 0.05))
    let wetSand = night ? arc(0.3, 0.27, vivid: 0.9) : ThemeColor(oklab: (0.83, 0.014, 0.05))
    let sandLit = night ? arc(0.0, 0.37, vivid: 0.9) : ThemeColor(oklab: (0.95, 0.008, 0.04))
    let plume = night ? c(0x8D84A0) : c(0xF8F5EF), shade = arc(0.8, L(0.86, 0.42), vivid: 0.6), stem = arc(0.85, L(0.68, 0.33), vivid: 0.7)
    let farChar = CGMutablePath()
    farChar.move(to: CGPoint(x: k.sx(0.7), y: h * 0.55))
    farChar.addQuadCurve(to: CGPoint(x: w + 10, y: h * 0.535), control: CGPoint(x: k.sx(0.88), y: h * 0.515))
    farChar.addQuadCurve(to: CGPoint(x: k.sx(0.7), y: h * 0.55), control: CGPoint(x: k.sx(0.9), y: h * 0.56))
    k.fill(farChar, sand)
    let char = CGMutablePath()
    char.move(to: CGPoint(x: -10, y: h + 4))
    char.addLine(to: CGPoint(x: -10, y: h * 0.57))
    char.addQuadCurve(to: CGPoint(x: k.sx(0.66), y: h * 0.66), control: CGPoint(x: k.sx(0.3), y: h * 0.53))
    char.addQuadCurve(to: CGPoint(x: k.sx(0.5), y: h + 4), control: CGPoint(x: k.sx(0.7), y: h * 0.82))
    char.closeSubpath()
    k.fill(char, sand)
    // Wet sand where the char meets the water, its crest catching the light.
    k.rim(char, offset: CGPoint(x: -6, y: -2), from: k.sx(0.3), to: k.sx(0.75), wetSand)
    k.rim(char, offset: CGPoint(x: 2, y: 3), from: k.sx(0.0), to: k.sx(0.55), sandLit)
    k.kash(base: CGPoint(x: k.sx(0.4), y: h * 0.625), height: h * 0.3, spread: 14, count: 6, seed: 98,
      plume: plume, shade: shade, stem: stem)
    // On wide layouts the main clump moves out toward the left fifth, its char
    // running off the edge, so the reeds frame the water rather than sit as a
    // miniature in the middle.
    let wide = k.width > k.stageWidth + 1
    k.kash(base: CGPoint(x: wide ? k.width * 0.2 : k.sx(0.1), y: h * 0.72), height: h * 0.62, spread: 40, count: 14, seed: 99,
      plume: plume, shade: shade, stem: stem)
  }

  // Northern lights: one long folded ribbon over a snow saddle; by day, mint
  // winter haze. The land runs on one arc: cream to teal by day, blue-slate to
  // deep spruce by night, under the aurora's own green and violet.
  fileprivate static func borealLights(_ k: IllustrationCanvas, _ night: Bool) {
    let w = k.width, h = k.height
    let arc = night ? ColorArc(far: (245, 0.035), near: (215, 0.04), night: true) : ColorArc(far: (95, 0.03), near: (195, 0.045))
    let L: (Double, Double) -> Double = { day, dark in night ? dark : day }
    k.fill(nil, top: 0, bottom: h * 0.62, [(0, arc(0.9, L(0.82, 0.14)), 1), (0.6, arc(0.45, L(0.88, 0.18)), 1), (1, arc(0, L(0.94, 0.25)), 1)])
    if night {
      k.stars(seed: 41, top: 0, horizon: h * 0.5, density: 4, c(0xEAF2FF))
      // A curtain of light: soft rays hanging from a bright hem that sweeps
      // down to the right and back up, green at the hem, violet at the crown.
      // A fainter fold hangs behind it, higher and offset.
      let hem: (Double) -> Double = { x in
        let u = x / w
        return u < 0.62 ? h * (0.22 + 0.2 * (1 - cos(.pi * u / 0.62)) / 2)
          : h * (0.42 - 0.14 * (1 - cos(.pi * (u - 0.62) / 0.38)) / 2)
      }
      let wander = SceneNoise(seed: 43)
      k.aurora(hem: { x in hem(x) - h * 0.1 + h * 0.03 * wander.fractal(x / 120, octaves: 2) },
        height: { _ in h * 0.2 }, strength: { x in 0.42 * pow(sin(.pi * min(1, max(0, x / w))), 0.6) },
        seed: 44, hemColor: c(0x3E8F7A), color: c(0x2E6E66), crown: c(0x5A4378))
      let folds = [0.24, 0.5, 0.78].map { $0 * w }
      k.aurora(hem: { x in hem(x) + h * 0.012 * wander.value(x / 35) }, height: { x in h * (0.17 + 0.07 * (wander.fractal(x / 90) + 0.5)) },
        strength: { x in
          let fold = folds.map { exp(-pow((x - $0) / 26, 2)) }.reduce(0, +)
          return (0.62 + 0.28 * fold) * pow(sin(.pi * (0.03 + 0.94 * min(1, max(0, x / w)))), 0.5)
        },
        seed: 42, hemColor: c(0x5CC79C), color: c(0x2F8F78), crown: c(0x6A4C8C))
      // The aurora's light, faintly, on the land below it.
      k.glow(at: CGPoint(x: k.sx(0.58), y: h * 0.5), radius: h * 0.55, c(0x2F7A66), alpha: 0.16)
    } else {
      // A low winter sun, pale through the haze.
      let sun = CGPoint(x: k.sx(0.22), y: h * 0.22)
      k.glow(at: sun, radius: h * 0.2, c(0xFFFBEE), alpha: 0.55)
      k.disc(sun, radius: h * 0.05, c(0xFFFCF3))
    }
    k.range(k.authored([peak(0.22, 0.45, -0.2, 0.6), peak(0.78, 0.43, 0.45, 1.2)], seed: 45), base: h * 0.57, roughness: 0.02,
      RangeStyle(body: arc(0.6, L(0.8, 0.3)), shade: arc(0.68, L(0.76, 0.27)), lit: arc(0.52, L(0.85, 0.33))))
    let noise = SceneNoise(seed: 46)
    let saddle: (Double) -> Double = { x in
      let u = (x - k.sx(0)) / k.stageWidth
      return h * (0.49 + 0.08 * (1 + cos(2 * .pi * (min(1.2, max(-0.2, u)) - 0.5))) / 2 + 0.01 * noise.fractal(x / 90))
    }
    k.fill(k.silhouette(saddle), night ? arc(0.3, 0.45, vivid: 1.1) : c(0xFCF8EA))
    // A fine line of spruce far off along the saddle's low middle, standing in
    // the snow: the lower snow covers the ridge's base.
    k.pineRidge(seed: 53, ground: { x in saddle(x) + 3 }, height: 0.022, from: k.sx(0.3), to: k.sx(0.72), accents: 0.1,
      arc(0.6, L(0.78, 0.25)))
    k.fill(k.silhouette { saddle($0) + 2 }, night ? arc(0.45, 0.33, vivid: 1.15) : arc(0.3, 0.95, vivid: 0.4))
    let trees = arc(0.95, L(0.66, 0.15)), treesLit = arc(0.82, L(0.72, 0.21))
    // Spruce in uneven groups with two open gaps, not a graded picket row.
    let leftEnd = k.sx(0.24), leftRun = leftEnd + 10
    for (a, b, seed) in [(0.0, 0.31, 48 as UInt64), (0.4, 0.66, 50), (0.71, 1.0, 51)] {
      k.forest(seed: seed, ground: { x in saddle(x) + 14 }, height: 44...82, density: 0.5,
        from: -10 + leftRun * a, to: -10 + leftRun * b, trees,
        tallness: { x in 1.15 - 0.5 * max(0, x) / max(1, leftEnd) }, groundDepth: 0.6, lit: treesLit, litOnRight: false)
    }
    let rightStart = k.sx(0.86), rightRun = w + 10 - rightStart
    for (a, b, seed) in [(0.0, 0.45, 49 as UInt64), (0.58, 1.0, 52)] {
      k.forest(seed: seed, ground: { x in saddle(x) + 10 }, height: 22...38, density: 0.5,
        from: rightStart + rightRun * a, to: rightStart + rightRun * b, trees, groundDepth: 0.6, lit: treesLit, litOnRight: false)
    }
    // A near drift sweeps in from the left: its crest lit, the face turned
    // away from the light in a cool shadow, the snow's only strong shape.
    let drift = CGMutablePath()
    drift.move(to: CGPoint(x: -10, y: h + 4))
    k.smooth(drift, through: [(-0.06, 0.76), (0.1, 0.72), (0.24, 0.73), (0.38, 0.8), (0.52, 0.92), (0.6, 1.04)]
      .map { CGPoint(x: k.fromLeft($0.0), y: h * $0.1) })
    drift.closeSubpath()
    k.fill(drift, night ? arc(0.5, 0.36, vivid: 1.1) : c(0xFFFDF4))
    k.rim(drift, offset: CGPoint(x: -k.stageWidth * 0.1, y: 4), from: -10, to: k.fromLeft(0.7),
      night ? arc(0.75, 0.3, vivid: 1.1) : ThemeColor(oklab: (0.86, -0.026, -0.016)), fade: false)
  }

  // The haor in the rains: a heavy shelf of cloud, a homestead mound, a boatman poling home.
  // Colour runs on one quiet arc, low in chroma for the rain: a pale
  // green-grey horizon to slate teal overhead and in the near water.
  fileprivate static func monsoonReach(_ k: IllustrationCanvas, _ night: Bool) {
    let w = k.width, h = k.height, horizon = h * 0.46
    let arc = night ? ColorArc(far: (210, 0.03), near: (196, 0.04), night: true) : ColorArc(far: (110, 0.022), near: (190, 0.035))
    let L: (Double, Double) -> Double = { day, dark in night ? dark : day }
    k.fill(nil, top: 0, bottom: horizon, [(0, arc(0.85, L(0.84, 0.21)), 1), (0.6, arc(0.35, L(0.88, 0.27)), 1), (1, arc(0, L(0.91, 0.37)), 1)])
    k.glow(at: CGPoint(x: k.sx(0.84), y: h * 0.38), radius: h * (night ? 0.36 : 0.45), night ? arc(0.1, 0.48) : c(0xF8FAF2),
      alpha: night ? 0.4 : 0.85)
    // One distant veil of rain under the lowest part of the shelf.
    let rain = arc(0.6, L(0.7, 0.4))
    let veil = CGMutablePath()
    veil.move(to: CGPoint(x: k.sx(0.1), y: h * 0.3))
    veil.addLine(to: CGPoint(x: k.sx(0.46), y: h * 0.3))
    veil.addLine(to: CGPoint(x: k.sx(0.4), y: horizon))
    veil.addLine(to: CGPoint(x: k.sx(0.02), y: horizon))
    veil.closeSubpath()
    k.context.saveGState()
    k.context.addPath(veil); k.context.clip()
    k.context.drawLinearGradient(k.gradient([(0, rain, 0), (0.2, rain, night ? 0.45 : 0.4), (0.8, rain, night ? 0.45 : 0.4), (1, rain, 0)]),
      start: CGPoint(x: k.sx(0.04), y: 0), end: CGPoint(x: k.sx(0.44), y: 0), options: [])
    // A few faint, uneven streaks inside the veil; the veil does the work.
    var streaks = SceneRandom(seed: 71)
    k.context.setStrokeColor(rain.cg(night ? 0.22 : 0.16))
    k.context.setLineWidth(0.6)
    for _ in 0..<7 {
      let x = streaks.range(k.sx(0.08), k.sx(0.4))
      let y0 = h * streaks.range(0.3, 0.36), y1 = horizon - h * streaks.range(0, 0.05)
      k.context.move(to: CGPoint(x: x, y: y0)); k.context.addLine(to: CGPoint(x: x - (y1 - y0) * 0.35, y: y1))
    }
    k.context.strokePath()
    k.context.restoreGState()
    k.stormShelf(base: h * 0.27, depth: h * 0.16, sagAt: k.sx(0.28), sag: h * 0.06, seed: 72,
      top: arc(0.3, L(0.95, 0.52), vivid: 0.5), body: arc(0.55, L(0.82, 0.36)), underside: arc(0.75, L(0.76, 0.29)))
    let land = arc(0.55, L(0.7, 0.24))
    let grove = arc(0.75, L(0.65, 0.2))
    let groveLit = arc(0.6, L(0.71, 0.28))
    let roof = night ? c(0x34413F) : c(0xA0968A)
    let wall = night ? c(0x40504C) : c(0xB4B5A6)
    let bankFace = arc(0.45, L(0.73, 0.28), vivid: 0.7)
    let settlement = {
      // A far shoreline fragment, and one homestead mound off centre: two homes
      // standing clear in a gap of the grove, on a raised earth bank.
      k.fill(CGRect(x: k.sx(0.0), y: horizon - 1, width: k.sx(0.2) - k.sx(0.0), height: 2), land)
      k.treeline(seed: 73, base: horizon - 0.5, height: 5, from: k.sx(0.02), to: k.sx(0.18), grove)
      let x0 = k.sx(0.48), x1 = k.sx(0.9)
      let bankNoise = SceneNoise(seed: 74)
      let lift: (Double) -> Double = { x in
        let u = (x - x0) / (x1 - x0)
        return (7 + 2 * bankNoise.fractal(x / 25)) * min(1, u * 5, (1 - u) * 3.5)
      }
      let mound = CGMutablePath()
      mound.move(to: CGPoint(x: x0, y: horizon + 1))
      var x = x0
      while x <= x1 { mound.addLine(to: CGPoint(x: x, y: horizon + 1 - lift(x))); x += 2 }
      mound.addLine(to: CGPoint(x: x1, y: horizon + 1))
      mound.closeSubpath()
      k.fill(mound, land)
      k.treeline(seed: 75, base: horizon - 5, height: 15, from: k.sx(0.5), to: k.sx(0.585), grove)
      k.treeline(seed: 76, base: horizon - 5, height: 14, from: k.sx(0.71), to: k.sx(0.87), grove)
      k.treeline(seed: 80, base: horizon - 5, height: 5, from: k.sx(0.585), to: k.sx(0.71), grove)
      k.canopy(center: CGPoint(x: k.sx(0.79), y: horizon - 15), rx: 16, ry: 11, seed: 77, grove, lit: groveLit)
      k.palm(base: CGPoint(x: k.sx(0.735), y: horizon - 6), height: h * 0.13, lean: 0.05, seed: 78, grove)
      // Two unequal homes, eaves at different heights.
      k.hut(base: CGPoint(x: k.sx(0.625), y: horizon - 6), width: 16, wall, roof: roof, window: night ? c(0xFFD08A) : nil)
      k.hut(base: CGPoint(x: k.sx(0.68), y: horizon - 8.5), width: 12, wall, roof: roof)
      // Trees close around the homes, overlapping an end of each.
      k.canopy(center: CGPoint(x: k.sx(0.58), y: horizon - 11), rx: 10, ry: 8, seed: 79, grove, lit: groveLit)
      k.canopy(center: CGPoint(x: k.sx(0.708), y: horizon - 9), rx: 7, ry: 6, seed: 81, grove, lit: groveLit)
      // The raised earth bank: a short lit face where the mound meets the water.
      let face = CGMutablePath()
      x = k.sx(0.5)
      face.move(to: CGPoint(x: x, y: horizon + 1))
      while x <= k.sx(0.86) { face.addLine(to: CGPoint(x: x, y: horizon + 1 - min(3.2, lift(x) * 0.45))); x += 2 }
      face.addLine(to: CGPoint(x: k.sx(0.86), y: horizon + 1))
      face.closeSubpath()
      k.fill(face, bankFace)
    }
    k.fill(k.below(horizon), top: horizon, bottom: h, [(0, arc(0.1, L(0.87, 0.36)), 1), (0.5, arc(0.45, L(0.8, 0.27)), 1),
      (1, arc(0.75, L(0.77, 0.19)), 1)])
    // Rain-roughened water: only a soft hint of the homestead's reflection.
    k.mirror(about: horizon + 1, alpha: night ? 0.2 : 0.28, squash: 0.8, broken: true, settlement)
    settlement()
    k.waterBreaks(seed: 79, top: horizon + 6, count: 4, spacing: 8, night ? c(0x6F9AA2) : c(0xEEF3EC), alpha: 0.45)
    let boatAt = CGPoint(x: k.sx(0.3), y: h * 0.53)
    let boat = { k.nouka(at: boatAt, length: 50, arc(1, L(0.53, 0.15)), roof: arc(0.9, L(0.6, 0.2)), poling: true) }
    k.mirror(about: boatAt.y + 1, alpha: night ? 0.18 : 0.22, squash: 0.6, broken: true, boat)
    boat()
    // A low bank in the near corner, flooded to its lip, with tall grass.
    let bank = CGMutablePath()
    bank.move(to: CGPoint(x: -10, y: h + 4))
    k.smooth(bank, through: [(-0.06, 0.76), (0.08, 0.765), (0.18, 0.8), (0.27, 0.9), (0.32, 1.04)]
      .map { CGPoint(x: k.fromLeft($0.0), y: h * $0.1) })
    bank.closeSubpath()
    let near = arc(0.95, L(0.62, 0.16)), nearLit = arc(0.8, L(0.69, 0.22))
    k.fill(bank, near)
    k.rim(bank, offset: CGPoint(x: -3, y: 3), from: k.fromLeft(0.02), to: k.fromLeft(0.3), nearLit)
    k.tufts([0.0, 0.025, 0.05, 0.075, 0.1, 0.13, 0.16].map {
      CGPoint(x: k.fromLeft($0), y: h * 0.765 + max(0, k.fromLeft($0) - k.fromLeft(0.08)) * 0.35)
    }, height: h * 0.15, seed: 82, near, fan: 0.12, lean: 0.3)
  }

  // Tea country: uneven hills combed into broad rows that turn away around
  // each shoulder. Colour runs on one arc: pale lime at the horizon, through
  // leaf green, to a deep jade in the nearest rows; by night, a predawn teal.
  fileprivate static func teaHighlands(_ k: IllustrationCanvas, _ night: Bool) {
    let w = k.width, h = k.height
    let arc = night ? ColorArc(far: (215, 0.035), near: (172, 0.05), night: true) : ColorArc(far: (108, 0.05), near: (155, 0.095))
    let L: (Double, Double) -> Double = { day, dark in night ? dark : day }
    k.fill(nil, top: 0, bottom: h * 0.55, [(0, arc(0.85, L(0.87, 0.21), vivid: night ? 1 : 0.35), 1),
      (0.6, arc(0.35, L(0.91, 0.26), vivid: night ? 1 : 0.5), 1), (1, arc(0, L(0.95, 0.34)), 1)])
    if night {
      // Predawn: a cool sky, a few faint stars, and the first warmth low in the
      // east, the scene's one complementary note.
      k.stars(seed: 61, top: 0, horizon: h * 0.26, density: 1.5, c(0xD9E6EE))
      k.glow(at: CGPoint(x: k.sx(0.88), y: h * 0.42), radius: h * 0.4, c(0x9C7468), alpha: 0.3)
    } else {
      let sun = CGPoint(x: k.sx(0.82), y: h * 0.17)
      k.glow(at: sun, radius: h * 0.18, c(0xFFFCEC), alpha: 0.55)
      k.disc(sun, radius: h * 0.045, c(0xFFFDF2))
    }
    /// A planted row: a hedge with visible width, lit along its top and
    /// shaded underneath, swelling from fine ends. `run` gives its top edge.
    struct Row { var offset: Double; var thick: Double; var from: Double; var to: Double }
    func hill(_ line: @escaping (Double) -> Double, body: ThemeColor, lit: ThemeColor, furrow: ThemeColor,
      rows: [Row], tilt: Double, pivot: Double, path track: CGPath? = nil, earth: ThemeColor? = nil) {
      let shape = k.silhouette(line)
      k.fill(shape, body)
      // The crest catches the light along its whole top.
      k.rim(shape, offset: CGPoint(x: 0, y: 2.5), from: -10, to: w + 10, lit, fade: false)
      k.context.saveGState()
      k.context.addPath(shape); k.context.clip()
      for row in rows {
        let x0 = k.sx(row.from), x1 = k.sx(row.to)
        // The row's top follows the hill, turning down or up across the face.
        let top: (Double) -> Double = { x in line(x) + row.offset + tilt * (pivot - x) * row.offset / h }
        let swell: (Double) -> Double = { x in
          let u = (x - x0) / (x1 - x0)
          return pow(max(0, sin(.pi * min(1, max(0, u)))), 0.35)
        }
        func band(_ a: Double, _ b: Double) -> CGPath {
          let p = CGMutablePath()
          var x = x0
          p.move(to: CGPoint(x: x, y: top(x) + a * row.thick * swell(x)))
          while x < x1 { x = min(x1, x + 2); p.addLine(to: CGPoint(x: x, y: top(x) + a * row.thick * swell(x))) }
          while x > x0 { x = max(x0, x - 2); p.addLine(to: CGPoint(x: x, y: top(x) + b * row.thick * swell(x))) }
          p.closeSubpath()
          return p
        }
        k.fill(band(-0.15, 0.5), lit)
        k.fill(band(0.72, 1.12), furrow)
      }
      if let track, let earth {
        k.fill(track, earth)
      }
      k.context.restoreGState()
    }
    func lobe(_ cx: Double, crest: Double, left: Double, right: Double, flat: Double = 0, base: Double = 0.92)
      -> (Double) -> Double {
      let centre = k.sx(cx), noise = SceneNoise(seed: UInt64(bitPattern: Int64(cx * 1000)))
      return { x in
        let d = (x - centre) / (k.stageWidth * (x < centre ? left : right))
        // A flattened lobe holds its height across the shoulder before falling away.
        let profile = flat > 0 ? exp(-pow(abs(d), 2 + flat * 2)) : exp(-d * d)
        return h * base - (h * base - h * crest) * profile + h * 0.006 * noise.fractal(x / 30, octaves: 2) * profile
      }
    }
    func rows(_ specs: [(Double, Double, Double, Double)]) -> [Row] {
      specs.map { Row(offset: $0.0 * h, thick: $0.1 * h, from: $0.2, to: $0.3) }
    }
    // Distant land across the full width: on a phone it hides behind the hills;
    // on wide layouts it carries the country out to both edges.
    k.fill(k.silhouette(k.ground(seed: 104, base: 0.5, amplitude: 0.04, scale: 180)), arc(0.15, L(0.85, 0.34)))
    // The tall far hill: a broad, flattened shoulder. Its rows sweep down toward
    // the centre and slip behind the near hill.
    hill(lobe(0.76, crest: 0.35, left: 0.32, right: 0.5, flat: 0.8),
      body: arc(0.3, L(0.81, 0.32)), lit: arc(0.22, L(0.85, 0.36)), furrow: arc(0.38, L(0.76, 0.28)),
      rows: rows([(0.016, 0.018, 0.5, 1.1), (0.045, 0.022, 0.44, 1.2), (0.082, 0.026, 0.4, 1.3), (0.126, 0.03, 0.36, 1.4)]),
      tilt: 0.3, pivot: k.sx(0.9))
    // Shade trees stand over the rows, small on the far crest.
    let trees = arc(0.85, L(0.6, 0.22)), treesLit = arc(0.7, L(0.68, 0.28))
    for (x, y, size, seed) in [(0.66, 0.37, 1.0, 101 as UInt64)] {
      k.shadeTree(base: CGPoint(x: k.sx(x), y: h * y + 3), height: h * 0.11 * size, spread: h * 0.1 * size, seed: seed, trees,
        lit: treesLit, lightFromLeft: night)
    }
    k.mist(y: h * 0.5, thickness: h * 0.04, arc(0.1, L(0.96, 0.42), vivid: 0.5), alpha: night ? 0.25 : 0.6)
    // The left hill: its rows shorten as they round the shoulder.
    hill(lobe(0.16, crest: 0.44, left: 0.42, right: 0.26),
      body: arc(0.55, L(0.77, 0.28)), lit: arc(0.45, L(0.81, 0.32)), furrow: arc(0.62, L(0.72, 0.24)),
      rows: rows([(0.02, 0.022, -0.05, 0.2), (0.055, 0.026, -0.2, 0.27), (0.1, 0.03, -0.3, 0.34), (0.15, 0.034, -0.4, 0.4)]),
      tilt: -0.12, pivot: k.sx(0.16))
    k.shadeTree(base: CGPoint(x: k.sx(0.12), y: h * 0.445), height: h * 0.1, spread: h * 0.09, seed: 103, trees, lit: treesLit,
      lightFromLeft: night)
    // The near hill, with a narrow earth path climbing through every row.
    let near = lobe(0.58, crest: 0.57, left: 0.36, right: 0.6)
    let track = CGMutablePath()
    let foot = CGPoint(x: k.sx(0.5), y: h + 4), head = CGPoint(x: k.sx(0.63), y: near(k.sx(0.63)) + 2)
    track.move(to: CGPoint(x: foot.x - 6, y: foot.y))
    track.addCurve(to: CGPoint(x: head.x - 0.8, y: head.y), control1: CGPoint(x: k.sx(0.62), y: h * 0.82),
      control2: CGPoint(x: k.sx(0.55), y: h * 0.66))
    track.addLine(to: CGPoint(x: head.x + 0.8, y: head.y))
    track.addCurve(to: CGPoint(x: foot.x + 6, y: foot.y), control1: CGPoint(x: k.sx(0.555), y: h * 0.66),
      control2: CGPoint(x: k.sx(0.63), y: h * 0.82))
    track.closeSubpath()
    hill(near, body: arc(0.75, L(0.74, 0.24)), lit: arc(0.65, L(0.79, 0.28)), furrow: arc(0.85, L(0.68, 0.2)),
      rows: rows([(0.022, 0.026, 0.22, 0.98), (0.062, 0.032, 0.12, 1.08), (0.112, 0.038, 0.04, 1.16), (0.172, 0.044, -0.04, 1.24),
        (0.245, 0.05, -0.1, 1.3)]),
      tilt: 0.14, pivot: k.sx(0.58), path: track, earth: night ? c(0x34382C) : c(0xD2C29A))
    // Two big shade trees on the near hill, unequal, either side of the path.
    for (x, drop, tall, seed) in [(0.33, 0.1, 0.27, 105 as UInt64), (0.86, 0.13, 0.2, 106 as UInt64)] {
      let base = CGPoint(x: k.sx(x), y: near(k.sx(x)) + h * drop)
      k.shadeTree(base: base, height: h * tall, spread: h * tall * 0.85, seed: seed, arc(0.92, L(0.58, 0.17)),
        lit: arc(0.8, L(0.66, 0.24)), lightFromLeft: night)
    }
    // On wide layouts, one low planted slope carries the country off the left
    // edge; the right flank stays quiet.
    if k.width > k.stageWidth + 1 {
      hill(lobe(-0.55, crest: 0.66, left: 0.9, right: 0.42, flat: 0.5),
        body: arc(0.8, L(0.73, 0.23)), lit: arc(0.7, L(0.78, 0.27)), furrow: arc(0.9, L(0.67, 0.19)),
        rows: rows([(0.02, 0.026, -1.4, -0.08), (0.06, 0.032, -1.5, -0.02), (0.11, 0.038, -1.6, 0.02)]),
        tilt: 0.1, pivot: k.sx(-0.55))
    }
  }

  // Dunes: a ladder of wind-shaped crests, small and hazy at the horizon,
  // one long crest across the field, a nearer one rippled by the wind, and a
  // dark foreground dune in the corner. Each crest is a knife edge with the
  // sun's side lit and the other in shade. Colour runs on one arc: pale gold
  // at the horizon, turning apricot and then terracotta toward the zenith and
  // the near sand.
  fileprivate static func silkenDunes(_ k: IllustrationCanvas, _ night: Bool) {
    let w = k.width, h = k.height
    let arc = night ? ColorArc(far: (292, 0.04), near: (262, 0.065), night: true) : ColorArc(far: (82, 0.06), near: (42, 0.095))
    let L: (Double, Double) -> Double = { day, dark in night ? dark : day }
    k.fill(nil, top: 0, bottom: h * 0.55, [(0, arc(0.8, L(0.85, 0.17), vivid: night ? 1 : 0.6), 1), (0.6, arc(0.35, L(0.9, 0.22)), 1),
      (1, arc(0, L(0.94, 0.3)), 1)])
    let light = CGPoint(x: k.sx(0.8), y: h * (night ? 0.19 : 0.21))
    if night {
      k.stars(seed: 111, top: 0, horizon: h * 0.4, density: 4, c(0xEEF0FF))
      k.moon(light, radius: 7, c(0xF2EBD6), halo: arc(0.2, 0.6), crescent: 0.5)
    } else {
      k.glow(at: light, radius: h * 0.22, c(0xFFF7E6), alpha: 0.55)
      k.disc(light, radius: h * 0.055, c(0xFFF8EA))
    }
    func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: k.sx(x), y: h * y) }
    // A dune: its top line, filled lit, with the shade side cut off by a
    // knife-edge crest falling from the apex in an S toward the dune's foot.
    // The sun is to the right, so the shade lies left of the crest.
    func dune(_ top: @escaping (Double) -> Double, apex: Double, crest: [(Double, Double)], body: ThemeColor, shade: ThemeColor,
      edge: ThemeColor? = nil) {
      let shape = k.silhouette(top)
      k.fill(shape, body)
      let a = CGPoint(x: k.sx(apex), y: top(k.sx(apex)))
      let face = CGMutablePath()
      face.move(to: a)
      face.addCurve(to: point(crest[2].0, crest[2].1), control1: point(crest[0].0, crest[0].1), control2: point(crest[1].0, crest[1].1))
      face.addLine(to: CGPoint(x: -10, y: h + 10))
      face.addLine(to: CGPoint(x: -10, y: top(-10)))
      var x = -10.0
      while x < a.x { x = min(a.x, x + 2); face.addLine(to: CGPoint(x: x, y: top(x))) }
      face.closeSubpath()
      k.context.saveGState()
      k.context.addPath(shape); k.context.clip()
      k.fill(face, shade)
      k.context.restoreGState()
      // The sunlit lip of the crest, from the apex down the lee.
      if let edge {
        let lip = CGMutablePath()
        x = a.x
        lip.move(to: CGPoint(x: x, y: top(x)))
        while x < w + 4 { x += 3; lip.addLine(to: CGPoint(x: x, y: top(x))) }
        k.context.addPath(lip)
        k.context.setStrokeColor(edge.cg(0.9))
        k.context.setLineWidth(night ? 1.1 : 1.5)
        k.context.strokePath()
      }
    }
    // Small dunes far off at the horizon, hazy and close in value.
    let farA = k.curve(point(-0.3, 0.53), [(point(0.0, 0.53), point(0.08, 0.455), point(0.2, 0.45)),
      (point(0.26, 0.45), point(0.36, 0.52), point(0.62, 0.53))])
    dune(farA, apex: 0.2, crest: [(0.18, 0.47), (0.14, 0.5), (0.1, 0.54)], body: arc(0.12, L(0.88, 0.33)), shade: arc(0.2, L(0.85, 0.3)))
    let farB = k.curve(point(0.5, 0.54), [(point(0.7, 0.54), point(0.82, 0.44), point(0.95, 0.435)),
      (point(1.02, 0.435), point(1.1, 0.5), point(1.4, 0.52))])
    dune(farB, apex: 0.95, crest: [(0.92, 0.46), (0.86, 0.5), (0.8, 0.55)], body: arc(0.15, L(0.87, 0.32)), shade: arc(0.24, L(0.84, 0.29)))
    // The long crest across the field.
    let middle = k.curve(point(-0.3, 0.55), [
      (point(0.0, 0.55), point(0.12, 0.53), point(0.05, 0.53)),
      (point(0.32, 0.53), point(0.5, 0.38), point(0.68, 0.37)),
      (point(0.76, 0.37), point(0.84, 0.46), point(1.3, 0.5)),
    ])
    dune(middle, apex: 0.68, crest: [(0.67, 0.47), (0.42, 0.45), (0.24, 0.62)],
      body: arc(0.45, L(0.81, 0.34)), shade: arc(0.58, L(0.74, 0.27)), edge: arc(0.25, L(0.89, 0.5)))
    // The nearer crest, its lit side rippled by the wind.
    let near = k.curve(point(-0.3, 0.7), [
      (point(-0.1, 0.69), point(0.14, 0.58), point(0.34, 0.575)),
      (point(0.5, 0.57), point(0.8, 0.67), point(1.3, 0.7)),
    ])
    dune(near, apex: 0.34, crest: [(0.35, 0.68), (0.12, 0.66), (0.0, 0.9)],
      body: arc(0.72, L(0.77, 0.28)), shade: arc(0.86, L(0.69, 0.21)), edge: arc(0.5, L(0.85, 0.44)))
    let ripple = CGMutablePath()
    var random = SceneRandom(seed: 114)
    // Smooth arcs that follow the crest, each broken once.
    for i in 1...5 {
      let drop = h * (0.035 + Double(i) * 0.036)
      let start = k.sx(0.4 + Double(i) * 0.035) + random.range(0, 12)
      let end = min(w + 4, k.sx(0.96) + random.range(-30, 20))
      let gap = start + (end - start) * random.range(0.35, 0.65)
      let y: (Double) -> Double = { x in near(x) + drop * (1 + (x - start) / w * 0.25) }
      for (a, b) in [(start, gap - 6), (gap + 6, end)] {
        var x = a
        ripple.move(to: CGPoint(x: x, y: y(x)))
        while x < b { x = min(b, x + 4); ripple.addLine(to: CGPoint(x: x, y: y(x))) }
      }
    }
    k.context.addPath(ripple)
    k.context.setStrokeColor(arc(0.86, L(0.69, 0.21)).cg(0.55))
    k.context.setLineWidth(1)
    k.context.setLineCap(.round)
    k.context.strokePath()
    // The foreground dune in the corner: in shade, lit only along its crest.
    let corner = CGMutablePath()
    k.smooth(corner, through: [(0.58, 1.04), (0.7, 0.88), (0.82, 0.8), (0.94, 0.765), (1.06, 0.755)]
      .map { CGPoint(x: k.fromRight($0.0), y: h * $0.1) })
    corner.addLine(to: CGPoint(x: w + 10, y: h + 4))
    corner.closeSubpath()
    k.fill(corner, arc(0.96, L(0.68, 0.18)))
    k.rim(corner, offset: CGPoint(x: -3, y: 4), from: k.fromRight(0.6), to: w + 10, arc(0.8, L(0.76, 0.27)), fade: false)
  }
}
