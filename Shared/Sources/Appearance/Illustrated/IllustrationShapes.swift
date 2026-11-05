import CoreGraphics
import Foundation

// Shapes for the layered, faceted landscape style: ranges of peaks lit from
// one side, spire pines, banded sunset clouds, and a few small figures.
// Every shape is built as one path and filled once, so even a dense forest is a
// single fill.

extension CGPoint {
  fileprivate static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
  fileprivate func lerp(_ b: CGPoint, _ t: Double) -> CGPoint { CGPoint(x: x + (b.x - x) * t, y: y + (b.y - y) * t) }
}

/// One peak of a faceted range.
struct ScenePeak {
  let apex: CGPoint
  let leftFoot: Double
  let rightFoot: Double
  let seed: UInt64
}

/// How a faceted range is coloured.
struct RangeStyle {
  var body: ThemeColor
  var shade: ThemeColor
  /// Snow caps: lit and shaded colours, and how far down the peak they reach (0...1).
  var snow: (lit: ThemeColor, shade: ThemeColor, depth: Double)? = nil
  /// Light comes from the left (shadow on the right faces) or from the right.
  var lightFromLeft = true
  /// A vertical tint over the body, darker or hazier toward the base.
  var baseTint: (ThemeColor, Double)? = nil
  /// A third tone: a few planar facets on the lit face, catching the light.
  var lit: ThemeColor? = nil
}

extension IllustrationCanvas {
  /// Displace a straight edge into a natural, jagged one (midpoint displacement).
  func jagged(_ a: CGPoint, _ b: CGPoint, roughness: Double, depth: Int = 4, random: inout SceneRandom) -> [CGPoint] {
    var points = [a, b]
    var scale = roughness
    for _ in 0..<depth {
      var next: [CGPoint] = [points[0]]
      for i in 0..<(points.count - 1) {
        let p = points[i], q = points[i + 1]
        let dx = q.x - p.x, dy = q.y - p.y
        let length = (dx * dx + dy * dy).squareRoot()
        let normal = CGPoint(x: -dy / max(length, 0.001), y: dx / max(length, 0.001))
        let offset = random.range(-1, 1) * length * scale
        next.append(CGPoint(x: (p.x + q.x) / 2 + normal.x * offset, y: (p.y + q.y) / 2 + normal.y * offset))
        next.append(q)
      }
      points = next
      scale *= 0.55
    }
    return points
  }

  /// Peaks spaced across the canvas (and past its edges) on a common base.
  func peaks(seed: UInt64, base: Double, height: ClosedRange<Double>, width: ClosedRange<Double>,
    spacing: ClosedRange<Double> = 0.45...0.8, emphasis: (x: Double, boost: Double)? = nil) -> [ScenePeak] {
    var random = SceneRandom(seed: seed)
    var result: [ScenePeak] = []
    var x = -width.upperBound * random.range(0.2, 0.6)
    var index: UInt64 = 0
    while x < self.width + width.upperBound * 0.5 {
      let w = random.range(width.lowerBound, width.upperBound)
      var tall = random.range(height.lowerBound, height.upperBound)
      if let emphasis {
        let d = abs(x - emphasis.x) / max(1, self.width * 0.25)
        tall *= 1 + emphasis.boost * max(0, 1 - d * d)
      }
      let skew = random.range(-0.18, 0.18)
      result.append(ScenePeak(apex: CGPoint(x: x, y: base - tall), leftFoot: x - w * (0.5 + skew),
        rightFoot: x + w * (0.5 - skew), seed: seed &* 31 &+ index))
      x += w * random.range(spacing.lowerBound, spacing.upperBound)
      index += 1
    }
    // Tallest first, so lower peaks overlap them from the front.
    return result.sorted { $0.apex.y < $1.apex.y }
  }

  /// A range of faceted peaks: each lit on one face, shaded on the other along
  /// a jagged spine, optionally capped with snow.
  func range(_ peaks: [ScenePeak], base: Double, roughness: Double = 0.06, _ style: RangeStyle) {
    let bottom = height + 4
    for peak in peaks {
      var random = SceneRandom(seed: peak.seed)
      let apex = peak.apex
      let spread = peak.rightFoot - peak.leftFoot
      let left = jagged(CGPoint(x: peak.leftFoot, y: base), apex, roughness: roughness, random: &random)
      let right = jagged(apex, CGPoint(x: peak.rightFoot, y: base), roughness: roughness, random: &random)
      // Flanks and spine continue past the base at their own slope, so no
      // facet ends in a hard horizontal or vertical edge where it shows.
      func extend(_ to: CGPoint) -> CGPoint {
        let t = (bottom - apex.y) / max(1, to.y - apex.y)
        return CGPoint(x: apex.x + (to.x - apex.x) * t, y: bottom)
      }
      let leftBase = CGPoint(x: peak.leftFoot, y: base), rightBase = CGPoint(x: peak.rightFoot, y: base)
      let body = CGMutablePath()
      body.move(to: extend(leftBase))
      for p in left { body.addLine(to: p) }
      for p in right.dropFirst() { body.addLine(to: p) }
      body.addLine(to: extend(rightBase))
      body.closeSubpath()
      fill(body, style.body)
      // The spine: from the apex down toward the base, inside the shaded side.
      let side = style.lightFromLeft ? 1.0 : -1.0
      let spineFoot = CGPoint(x: apex.x + side * spread * random.range(0.06, 0.2), y: base)
      let spine = jagged(apex, spineFoot, roughness: roughness * 1.5, random: &random)
      let shade = CGMutablePath()
      if style.lightFromLeft {
        shade.move(to: apex)
        for p in right.dropFirst() { shade.addLine(to: p) }
        shade.addLine(to: extend(rightBase))
        shade.addLine(to: extend(spineFoot))
        for p in spine.reversed() { shade.addLine(to: p) }
      } else {
        shade.move(to: apex)
        for p in left.reversed().dropFirst() { shade.addLine(to: p) }
        shade.addLine(to: extend(leftBase))
        shade.addLine(to: extend(spineFoot))
        for p in spine.reversed() { shade.addLine(to: p) }
      }
      shade.closeSubpath()
      fill(shade, style.shade)
      if let litColor = style.lit {
        // Planar facets on the lit face: a wedge from the apex down the lit
        // flank, and sometimes a smaller one lower on the same face.
        let flank = style.lightFromLeft ? left.reversed() : right
        let face = CGMutablePath()
        let down = flank[min(flank.count - 1, Int(Double(flank.count) * random.range(0.35, 0.6)))]
        let inner = CGPoint(x: apex.x + (down.x - apex.x) * random.range(0.15, 0.35), y: apex.y + (down.y - apex.y) * random.range(1.0, 1.5))
        face.move(to: apex); face.addLine(to: down); face.addLine(to: inner); face.closeSubpath()
        if random.unit() < 0.6 {
          let a = flank[min(flank.count - 1, Int(Double(flank.count) * random.range(0.62, 0.75)))]
          let b = CGPoint(x: apex.x + (a.x - apex.x) * random.range(0.35, 0.55), y: a.y + (base - a.y) * random.range(0.35, 0.6))
          face.move(to: a); face.addLine(to: CGPoint(x: a.x + (apex.x - a.x) * 0.12, y: a.y + (base - a.y) * 0.08)); face.addLine(to: b)
          face.closeSubpath()
        }
        context.saveGState()
        context.addPath(body); context.clip()
        fill(face, litColor)
        context.restoreGState()
      }
      if let snow = style.snow {
        // A toothed snowline a little way down the peak.
        let line = apex.y + (base - apex.y) * snow.depth
        let cap = CGMutablePath()
        cap.move(to: CGPoint(x: peak.leftFoot - 4, y: apex.y - 4))
        cap.addLine(to: CGPoint(x: peak.rightFoot + 4, y: apex.y - 4))
        var x = peak.rightFoot + 4
        var down = false
        while x > peak.leftFoot - 4 {
          let tooth = (base - apex.y) * snow.depth * random.range(0.15, 0.45)
          cap.addLine(to: CGPoint(x: x, y: line + (down ? tooth : -tooth * 0.4)))
          x -= spread * random.range(0.04, 0.09)
          down.toggle()
        }
        cap.addLine(to: CGPoint(x: peak.leftFoot - 4, y: line))
        cap.closeSubpath()
        context.saveGState()
        context.addPath(body); context.clip()
        fill(cap, snow.lit)
        context.addPath(shade); context.clip()
        fill(cap, snow.shade)
        context.restoreGState()
      }
      if let (tint, alpha) = style.baseTint {
        fill(body, top: apex.y, bottom: base + (base - apex.y) * 0.2, [(0, tint, 0), (1, tint, alpha)])
      }
    }
  }

  /// A spire pine: a sawtooth silhouette, wide at the base and needle-sharp at the top.
  func addSpire(to path: CGMutablePath, base: CGPoint, height h: Double, width w: Double, random: inout SceneRandom,
    litHalf: CGMutablePath? = nil, litOnRight: Bool = true) {
    // Small, distant spires need only a few teeth; their detail is below a pixel
    // and every extra edge costs rasterising time in dense ridges.
    let tiers = h < 14 ? 3 : max(5, min(16, Int(h / max(2.2, w * 0.32))))
    let top = CGPoint(x: base.x + random.range(-0.03, 0.03) * w, y: base.y - h)
    let usable = h * 0.94
    var right: [CGPoint] = []
    for i in 1...tiers {
      let t = Double(i) / Double(tiers)
      let y = top.y + usable * t
      let half = w / 2 * pow(t, 0.92) * random.range(0.86, 1.1)
      right.append(CGPoint(x: base.x + half, y: y))
      if i < tiers { right.append(CGPoint(x: base.x + half * random.range(0.38, 0.55), y: y + usable / Double(tiers) * 0.18)) }
    }
    path.move(to: top)
    for p in right { path.addLine(to: p) }
    let trunk = max(0.6, w * 0.07)
    path.addLine(to: CGPoint(x: base.x + trunk, y: base.y - h * 0.04))
    path.addLine(to: CGPoint(x: base.x + trunk, y: base.y + 2))
    path.addLine(to: CGPoint(x: base.x - trunk, y: base.y + 2))
    path.addLine(to: CGPoint(x: base.x - trunk, y: base.y - h * 0.04))
    for p in right.reversed() { path.addLine(to: CGPoint(x: base.x - (p.x - base.x), y: p.y)) }
    path.closeSubpath()
    // The lit half: the cone split down its axis, the poster way.
    if let litHalf {
      let side = litOnRight ? 1.0 : -1.0
      litHalf.move(to: top)
      for p in right { litHalf.addLine(to: CGPoint(x: base.x + side * (p.x - base.x), y: p.y)) }
      litHalf.addLine(to: CGPoint(x: base.x, y: base.y - h * 0.06))
      litHalf.closeSubpath()
    }
  }

  /// A forest standing on `ground`, filled once together with the ground under it.
  func forest(seed: UInt64, ground: (Double) -> Double, height: ClosedRange<Double>, density: Double,
    from x0: Double = -10, to x1: Double? = nil, _ color: ThemeColor, alpha: Double = 1,
    tallness: ((Double) -> Double)? = nil, groundDepth: Double? = nil, lit: ThemeColor? = nil, litOnRight: Bool = true) {
    var random = SceneRandom(seed: seed)
    let litHalves = lit == nil ? nil : CGMutablePath()
    let end = x1 ?? width + 10
    let path = CGMutablePath()
    // Ground only under the trees, so a partial forest doesn't flood the canvas.
    // A partial forest ends in a slope, not a wall; with `groundDepth`, only a
    // shallow strip of ground (a shoreline) is drawn under the trees.
    let bottom = self.height + 4
    if let groundDepth {
      path.move(to: CGPoint(x: x0, y: ground(x0)))
      var gx = x0
      while gx <= end { path.addLine(to: CGPoint(x: gx, y: ground(gx))); gx += 2 }
      gx = end
      while gx >= x0 { path.addLine(to: CGPoint(x: gx, y: ground(gx) + groundDepth)); gx -= 2 }
      path.closeSubpath()
    } else {
    let leftRun = x0 > 0 ? (bottom - ground(x0)) * 0.55 : 0
    let rightRun = end < width ? (bottom - ground(end)) * 0.55 : 0
    path.move(to: CGPoint(x: x0 - leftRun, y: bottom))
    if leftRun > 0 { path.addQuadCurve(to: CGPoint(x: x0, y: ground(x0)), control: CGPoint(x: x0 - leftRun * 0.12, y: ground(x0))) }
    var gx = x0
    while gx <= end { path.addLine(to: CGPoint(x: gx, y: ground(gx))); gx += 2 }
    path.addLine(to: CGPoint(x: end, y: ground(end)))
    if rightRun > 0 {
      path.addQuadCurve(to: CGPoint(x: end + rightRun, y: bottom), control: CGPoint(x: end + rightRun * 0.12, y: ground(end)))
    } else {
      path.addLine(to: CGPoint(x: end, y: bottom))
    }
    path.closeSubpath()
    }
    var x = x0
    let canopy = SceneNoise(seed: seed &+ 5)
    while x < end {
      let wave = 0.65 + 0.7 * (canopy.fractal(x / 60, octaves: 2) + 0.5)
      let scale = tallness?(x) ?? 1
      let h = random.range(height.lowerBound, height.upperBound) * wave * scale
      addSpire(to: path, base: CGPoint(x: x, y: ground(x) + 1), height: h, width: h * random.range(0.26, 0.36), random: &random,
        litHalf: litHalves, litOnRight: litOnRight)
      x += h * random.range(0.12, 0.3) / density
    }
    fill(path, color, alpha: alpha)
    if let lit, let litHalves { fill(litHalves, lit, alpha: alpha) }
  }

  /// A flat sunset cloud: stacked capsules with a few round tops, lit above a darker rim.
  func cloud(at center: CGPoint, width w: Double, seed: UInt64, lit: ThemeColor, rim: ThemeColor, alpha: Double = 1) {
    var random = SceneRandom(seed: seed)
    let shape = CGMutablePath()
    let tall = w * 0.075
    var y = center.y
    var span = w
    var offset = 0.0
    for _ in 0..<3 {
      shape.addRoundedRect(in: CGRect(x: center.x - span / 2 + offset, y: y - tall, width: span, height: tall),
        cornerWidth: tall / 2, cornerHeight: tall / 2)
      y -= tall * 0.72
      offset += random.range(-0.12, 0.12) * span
      span *= random.range(0.52, 0.72)
    }
    for _ in 0..<2 {
      let r = w * random.range(0.07, 0.11)
      shape.addEllipse(in: CGRect(x: center.x + random.range(-0.25, 0.2) * w - r, y: y - r * 0.8, width: r * 2, height: r * 2))
    }
    context.saveGState()
    context.setAlpha(alpha)
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    fill(shape, rim)
    context.addPath(shape); context.clip()
    context.translateBy(x: 0, y: -tall * 0.32)
    fill(shape, lit)
    context.endTransparencyLayer()
    context.restoreGState()
  }

  /// A fire lookout on stilts: tapered legs, cross braces, a cabin and a hipped roof.
  func lookout(base: CGPoint, height h: Double, _ color: ThemeColor, window: ThemeColor? = nil) {
    let cabin = h * 0.22, legTop = base.y - h + cabin + h * 0.06
    let footHalf = h * 0.2, topHalf = h * 0.11
    let line = max(1, h * 0.04)
    context.setStrokeColor(color.cg())
    context.setLineWidth(line)
    context.setLineCap(.round)
    let lf = CGPoint(x: base.x - footHalf, y: base.y), rf = CGPoint(x: base.x + footHalf, y: base.y)
    let lt = CGPoint(x: base.x - topHalf, y: legTop), rt = CGPoint(x: base.x + topHalf, y: legTop)
    context.move(to: lf); context.addLine(to: lt)
    context.move(to: rf); context.addLine(to: rt)
    context.strokePath()
    // At keyboard scale, one strong cross brace reads; a lattice turns to noise.
    context.setLineWidth(line * 0.75)
    let l0 = lf.lerp(lt, 0.25), l1 = lf.lerp(lt, 0.75), r0 = rf.lerp(rt, 0.25), r1 = rf.lerp(rt, 0.75)
    context.move(to: l0); context.addLine(to: r1)
    context.move(to: r0); context.addLine(to: l1)
    context.strokePath()
    let box = CGRect(x: base.x - topHalf * 1.25, y: legTop - cabin, width: topHalf * 2.5, height: cabin)
    fill(box, color)
    let roof = CGMutablePath()
    roof.move(to: CGPoint(x: box.minX - h * 0.04, y: box.minY + 0.5))
    roof.addLine(to: CGPoint(x: base.x, y: box.minY - h * 0.1))
    roof.addLine(to: CGPoint(x: box.maxX + h * 0.04, y: box.minY + 0.5))
    roof.closeSubpath()
    fill(roof, color)
    if let window {
      glow(at: CGPoint(x: base.x, y: box.midY), radius: h * 0.55, window, alpha: 0.45)
      fill(CGRect(x: box.minX + box.width * 0.18, y: box.minY + cabin * 0.22, width: box.width * 0.64, height: cabin * 0.42), window)
    } else {
      fill(CGRect(x: box.minX + box.width * 0.18, y: box.minY + cabin * 0.22, width: box.width * 0.64, height: cabin * 0.42),
        color.lighter(0.12))
    }
  }

}

// MARK: - Authored forms

/// A peak placed by hand: apex and feet as fractions of the canvas (x of width,
/// y of height). Major forms are authored; noise only roughens their edges.
struct PeakSpec {
  let apex: (x: Double, y: Double)
  let feet: (left: Double, right: Double)
}

extension IllustrationCanvas {
  /// The width the authored subject occupies: the full canvas on a phone, a
  /// capped stage on wide layouts, so the hero group keeps its proportions and
  /// the extra width becomes quiet space around it.
  var stageWidth: Double { min(width, height * 1.9) }

  /// Map an authored x (0...1 across the stage) to the canvas. Positions past
  /// either end stay anchored to that canvas edge, so edge forms still reach it.
  func sx(_ f: Double) -> Double {
    let stage = stageWidth, left = (width - stage) / 2
    if f < 0 { return f * stage }
    if f > 1 { return width + (f - 1) * stage }
    return left + f * stage
  }

  /// Framing positions: `f` of the stage width in from the left canvas edge,
  /// so edge framing hugs the screen's edges on wide layouts too.
  func fromLeft(_ f: Double) -> Double { f * stageWidth }
  /// The same, measured from the right edge: `f` is where it would sit on a
  /// phone (0...1), kept at that distance from the right edge.
  func fromRight(_ f: Double) -> Double { width - (1 - f) * stageWidth }

  func authored(_ specs: [PeakSpec], seed: UInt64) -> [ScenePeak] {
    specs.enumerated().map { index, spec in
      ScenePeak(apex: CGPoint(x: sx(spec.apex.x), y: spec.apex.y * height), leftFoot: sx(spec.feet.left),
        rightFoot: sx(spec.feet.right), seed: seed &* 131 &+ UInt64(index))
    }.sorted { $0.apex.y < $1.apex.y }
  }

  /// A distant tree line: an irregular canopy edge (no repeated puffs) over a
  /// solid base, from `x0` to `x1`.
  func treeline(seed: UInt64, base: Double, height h: Double, from x0: Double, to x1: Double, _ color: ThemeColor) {
    let crowns = SceneNoise(seed: seed), clumps = SceneNoise(seed: seed &+ 3)
    let path = CGMutablePath()
    path.move(to: CGPoint(x: x0, y: base))
    var x = x0
    while x <= x1 {
      let edge = min(1, (x - x0) / 10, (x1 - x) / 10)
      let rise = h * (0.45 + 0.55 * (clumps.fractal(x / 70, octaves: 2) + 0.5)) * (0.75 + 0.5 * (crowns.ridged(x / 9, octaves: 2)))
      path.addLine(to: CGPoint(x: x, y: base - rise * max(0, edge)))
      x += 1.5
    }
    path.addLine(to: CGPoint(x: x1, y: base))
    path.addLine(to: CGPoint(x: x1, y: base + 2))
    path.addLine(to: CGPoint(x: x0, y: base + 2))
    path.closeSubpath()
    fill(path, color)
  }

  /// A crown of foliage: overlapping rounded lobes around a core, lit on the
  /// side toward the light over a darker body. With `trunk`, it stands on a
  /// trunk of that length; with `roots`, on stilt roots (mangrove).
  func canopy(center: CGPoint, rx: Double, ry: Double, seed: UInt64, _ color: ThemeColor, lit: ThemeColor,
    lightFromLeft: Bool = true, trunk: Double = 0, roots: Bool = false) {
    var random = SceneRandom(seed: seed)
    if trunk > 0 {
      let stem = CGMutablePath()
      let girth = max(1.2, rx * 0.09)
      stem.addRect(CGRect(x: center.x - girth / 2, y: center.y, width: girth, height: trunk))
      if roots {
        for i in 0..<5 {
          let spread = (Double(i) - 2) / 2 * rx * 0.5
          stem.move(to: CGPoint(x: center.x, y: center.y + trunk * 0.55))
          stem.addQuadCurve(to: CGPoint(x: center.x + spread, y: center.y + trunk),
            control: CGPoint(x: center.x + spread * 0.9, y: center.y + trunk * 0.6))
        }
        context.addPath(stem)
        context.setStrokeColor(color.cg())
        context.setLineWidth(max(0.8, girth * 0.45))
        context.strokePath()
      }
      fill(stem, color)
    }
    let crown = CGMutablePath()
    crown.addEllipse(in: CGRect(x: center.x - rx * 0.72, y: center.y - ry * 0.7, width: rx * 1.44, height: ry * 1.4))
    let lobes = 7
    for i in 0..<lobes {
      let angle = Double(i) / Double(lobes) * .pi * 2 + random.range(-0.25, 0.25)
      let reach = random.range(0.38, 0.6)
      let r = min(rx, ry) * random.range(0.5, 0.7)
      let cx = center.x + cos(angle) * rx * reach, cy = center.y + sin(angle) * ry * reach * (sin(angle) > 0 ? 0.55 : 0.9)
      crown.addEllipse(in: CGRect(x: cx - r * 1.2, y: cy - r, width: r * 2.4, height: r * 2))
    }
    fill(crown, lit)
    let shifted = CGMutablePath()
    shifted.addPath(crown, transform: CGAffineTransform(translationX: (lightFromLeft ? 1 : -1) * rx * 0.14, y: ry * 0.22))
    context.saveGState()
    context.addPath(crown); context.clip()
    fill(shifted, color)
    context.restoreGState()
  }

  /// A nouka: long low hull, a curved thatch roof (chhoi), a boatman with a pole or oar.
  func nouka(at p: CGPoint, length: Double, _ color: ThemeColor, roof: ThemeColor? = nil, poling: Bool = false,
    lantern: ThemeColor? = nil) {
    let s = length / 52
    let hull = CGMutablePath()
    hull.move(to: CGPoint(x: p.x - 26 * s, y: p.y - 6 * s))
    hull.addQuadCurve(to: CGPoint(x: p.x + 26 * s, y: p.y - 7 * s), control: CGPoint(x: p.x, y: p.y + 7 * s))
    hull.addQuadCurve(to: CGPoint(x: p.x - 26 * s, y: p.y - 6 * s), control: CGPoint(x: p.x, y: p.y + 1 * s))
    hull.closeSubpath()
    let chhoi = CGMutablePath()
    chhoi.move(to: CGPoint(x: p.x - 12 * s, y: p.y - 1.5 * s))
    chhoi.addQuadCurve(to: CGPoint(x: p.x + 8 * s, y: p.y - 1.5 * s), control: CGPoint(x: p.x - 2 * s, y: p.y - 17 * s))
    chhoi.closeSubpath()
    let man = CGMutablePath()
    let mx = p.x + (poling ? 16 : 15) * s
    man.addEllipse(in: CGRect(x: mx - 1.8 * s, y: p.y - 17 * s, width: 3.6 * s, height: 3.6 * s))
    man.addRoundedRect(in: CGRect(x: mx - 1.6 * s, y: p.y - 13.6 * s, width: 3.4 * s, height: 8.5 * s),
      cornerWidth: 1.2 * s, cornerHeight: 1.2 * s)
    fill(hull, color)
    fill(chhoi, roof ?? color)
    fill(man, color)
    context.setStrokeColor(color.cg())
    context.setLineWidth(max(0.9, 1.1 * s))
    context.setLineCap(.round)
    if poling {
      context.move(to: CGPoint(x: mx + 1 * s, y: p.y - 22 * s))
      context.addLine(to: CGPoint(x: mx + 9 * s, y: p.y + 6 * s))
    } else {
      context.move(to: CGPoint(x: mx + 2 * s, y: p.y - 10 * s))
      context.addLine(to: CGPoint(x: mx + 12 * s, y: p.y + 2 * s))
    }
    context.strokePath()
    if let lantern {
      glow(at: CGPoint(x: p.x - 2 * s, y: p.y - 5 * s), radius: 14 * s, lantern, alpha: 0.5)
      disc(CGPoint(x: p.x - 2 * s, y: p.y - 5 * s), radius: 1.4 * s, lantern.lighter(0.15))
    }
  }

  /// A pal-tola nouka under sail: a tall rectangular sail hung from a yard on a
  /// bamboo mast, sheeted to a boom at its foot, filled by the wind so the
  /// leech bellies out. Cloth runs in vertical panels with a few repairs; the
  /// belly is shaded from the luff to the leech. `facing` is +1 (right) or -1.
  func sailboat(at p: CGPoint, sail h: Double, facing: Double = 1, _ hullColor: ThemeColor, cloth: ThemeColor,
    shade: ThemeColor, repairs: [ThemeColor], seed: UInt64) {
    var random = SceneRandom(seed: seed)
    let f = facing
    let w = h * 0.56
    // Hull: a long, shallow body with a sheer line rising to a curving bow,
    // deep enough to read as a boat, with the gunwale catching the light.
    // The two ends differ: a low, square-ish stern and a long bow that
    // sweeps up; the keel sits on the water line at `p.y`.
    let half = h * 0.6
    let stern = CGPoint(x: p.x - f * half, y: p.y - h * 0.1)
    let bow = CGPoint(x: p.x + f * half * 1.1, y: p.y - h * 0.19)
    let sheer = CGPoint(x: p.x, y: p.y - h * 0.075)
    let keel = CGPoint(x: p.x + f * half * 0.2, y: p.y + h * 0.008)
    let hull = CGMutablePath()
    hull.move(to: stern)
    hull.addQuadCurve(to: bow, control: sheer)
    hull.addCurve(to: keel, control1: CGPoint(x: bow.x - f * half * 0.12, y: bow.y + h * 0.1),
      control2: CGPoint(x: p.x + f * half * 0.62, y: keel.y))
    hull.addQuadCurve(to: CGPoint(x: stern.x + f * half * 0.08, y: p.y - h * 0.035), control: CGPoint(x: p.x - f * half * 0.55, y: keel.y))
    hull.closeSubpath()
    // Where the sheer line passes the mast, so the mast lands on the deck.
    func sheerY(atX x: Double) -> Double {
      let t = min(1, max(0, (x - stern.x) / (bow.x - stern.x)))
      let u = 1 - t
      return u * u * stern.y + 2 * u * t * sheer.y + t * t * bow.y
    }
    let deck = sheerY(atX: p.x - f * h * 0.08)
    let mast = p.x - f * h * 0.08
    let top = deck - h * 0.98
    // Corners: the luff runs down the mast; the yard tilts up toward the leech.
    let throat = CGPoint(x: mast, y: top + h * 0.06)
    let peak = CGPoint(x: mast + f * w, y: top - h * 0.02)
    let tack = CGPoint(x: mast, y: deck - h * 0.1)
    let clew = CGPoint(x: mast + f * w * 1.08, y: deck - h * 0.14)
    let belly = w * 0.22
    let sail = CGMutablePath()
    sail.move(to: throat)
    sail.addQuadCurve(to: peak, control: CGPoint(x: (throat.x + peak.x) / 2, y: min(throat.y, peak.y) - h * 0.025))
    sail.addCurve(to: clew, control1: CGPoint(x: peak.x + f * belly, y: peak.y + h * 0.3),
      control2: CGPoint(x: clew.x + f * belly * 0.8, y: clew.y - h * 0.3))
    sail.addQuadCurve(to: tack, control: CGPoint(x: (tack.x + clew.x) / 2 + f * w * 0.05, y: max(tack.y, clew.y) + h * 0.03))
    sail.closeSubpath()
    context.saveGState()
    context.addPath(sail); context.clip()
    // Volume: the cloth turns from the luff into the wind's belly.
    context.drawLinearGradient(gradient([(0, shade, 1), (0.45, cloth, 1), (0.85, cloth, 1), (1, shade.mixed(cloth, 0.5), 1)]),
      start: CGPoint(x: mast, y: 0), end: CGPoint(x: mast + f * (w + belly), y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    // Seams run with the panels, curving with the belly. Seam 0 is the luff
    // and seam 4 lies past the leech (the clip trims it).
    func seamX(_ i: Int, atY y: Double) -> Double {
      if i == 0 { return mast }
      if i >= 4 { return mast + f * (w + belly) * 1.4 }
      let t = Double(i) / 4, x0 = mast + f * w * t
      let s = min(1, max(0, (y - top) / (deck - top))), u = 1 - s
      return u * u * x0 + 2 * u * s * (x0 + f * belly * t * 1.2) + s * s * (x0 + f * w * 0.06 * t)
    }
    // Repairs: whole stretches of one panel, sewn in between its seams.
    for panel in repairs.isEmpty ? [] : random.unit() < 0.5 ? [1, 3] : [0, 2] {
      let y0 = top + h * random.range(0.15, 0.55), y1 = y0 + h * random.range(0.12, 0.22)
      let patch = CGMutablePath()
      patch.move(to: CGPoint(x: seamX(panel, atY: y0), y: y0))
      patch.addLine(to: CGPoint(x: seamX(panel + 1, atY: y0), y: y0))
      patch.addLine(to: CGPoint(x: seamX(panel + 1, atY: y1), y: y1))
      patch.addLine(to: CGPoint(x: seamX(panel, atY: y1), y: y1))
      patch.closeSubpath()
      fill(patch, repairs[Int(random.unit() * Double(repairs.count)) % repairs.count], alpha: 0.85)
    }
    context.setStrokeColor(shade.cg(0.45))
    context.setLineWidth(max(0.5, h * 0.007))
    for i in 1..<4 {
      context.move(to: CGPoint(x: seamX(i, atY: top), y: top))
      var y = top
      while y < deck { y = min(deck, y + 2); context.addLine(to: CGPoint(x: seamX(i, atY: y), y: y)) }
    }
    context.strokePath()
    context.restoreGState()
    context.setStrokeColor(hullColor.cg())
    context.setLineCap(.round)
    context.setLineWidth(max(0.9, h * 0.026))
    context.move(to: CGPoint(x: mast, y: top - h * 0.07)); context.addLine(to: CGPoint(x: mast, y: deck + h * 0.015))
    context.strokePath()
    context.setLineWidth(max(0.7, h * 0.014))
    context.move(to: CGPoint(x: throat.x - f * w * 0.04, y: throat.y + h * 0.005)); context.addLine(to: CGPoint(x: peak.x + f * w * 0.03, y: peak.y - h * 0.004))
    context.move(to: tack); context.addLine(to: CGPoint(x: clew.x + f * w * 0.02, y: clew.y))
    context.strokePath()
    context.setLineWidth(max(0.4, h * 0.006))
    let sheetFoot = p.x + f * half * 0.82
    context.move(to: CGPoint(x: clew.x, y: clew.y)); context.addLine(to: CGPoint(x: sheetFoot, y: sheerY(atX: sheetFoot)))
    context.strokePath()
    fill(hull, hullColor)
    let gunwale = CGMutablePath()
    gunwale.move(to: stern)
    gunwale.addQuadCurve(to: bow, control: sheer)
    // A gunwale band catching the light, clipped inside the hull.
    context.saveGState()
    context.addPath(hull); context.clip()
    context.addPath(gunwale)
    context.setStrokeColor(hullColor.mixed(cloth, 0.5).cg())
    context.setLineWidth(max(1.2, h * 0.034))
    context.strokePath()
    context.restoreGState()
  }

  /// A clump of kash (Saccharum spontaneum): slender stems and a few long
  /// grass blades, topped by narrow, feathery plumes that bend with the wind,
  /// widest a little below the middle and tapering to a fine tip.
  func kash(base: CGPoint, height h: Double, spread: Double, count: Int, seed: UInt64, plume: ThemeColor,
    shade: ThemeColor, stem: ThemeColor, lean: Double = 0.35) {
    var random = SceneRandom(seed: seed)
    // Blades first: two or three long, thin leaves that arch over and bend
    // past one another, never a rosette.
    let blades = CGMutablePath()
    let bladeCount = count >= 8 ? 5 : count >= 5 ? 3 : 2
    for i in 0..<bladeCount {
      let side = i % 2 == 0 ? 1.0 : -1.0
      let x = base.x + random.range(-spread, spread) * 0.5
      let length = h * random.range(0.42, 0.62)
      let width = max(0.7, h * 0.007)
      let tip = CGPoint(x: x + side * length * random.range(0.45, 0.65), y: base.y - length * random.range(0.35, 0.5))
      let crown = CGPoint(x: x + side * length * 0.12, y: base.y - length * random.range(0.85, 1.0))
      blades.move(to: CGPoint(x: x - width, y: base.y + 2))
      blades.addQuadCurve(to: tip, control: CGPoint(x: crown.x - side * width, y: crown.y))
      blades.addQuadCurve(to: CGPoint(x: x + width, y: base.y + 2), control: CGPoint(x: crown.x + side * width * 2.2, y: crown.y + width * 3))
      blades.closeSubpath()
    }
    fill(blades, stem)
    var heads: [(spine: [CGPoint], width: Double)] = []
    let stems = CGMutablePath()
    for _ in 0..<count {
      let x = base.x + random.range(-spread, spread)
      let tall = h * random.range(0.55, 1.0)
      let tilt = lean * random.range(0.4, 1.5)
      let neck = CGPoint(x: x + tall * tilt * 0.35, y: base.y - tall * 0.52)
      stems.move(to: CGPoint(x: x, y: base.y + 2))
      stems.addQuadCurve(to: neck, control: CGPoint(x: x + tall * tilt * 0.05, y: base.y - tall * 0.3))
      // The plume's spine continues the stem's curve and droops at the tip.
      let length = tall * random.range(0.34, 0.6)
      let angle = -.pi / 2 + tilt * 1.15
      let droop = random.range(0.08, 0.5)
      var spine: [CGPoint] = []
      for i in 0...14 {
        let t = Double(i) / 14
        let a = angle + droop * t * t
        let prev = spine.last ?? neck
        spine.append(i == 0 ? neck : CGPoint(x: prev.x + cos(a) * length / 14, y: prev.y + sin(a) * length / 14))
      }
      heads.append((spine, length * random.range(0.11, 0.15)))
    }
    context.addPath(stems)
    context.setStrokeColor(stem.cg())
    context.setLineWidth(max(0.6, h * 0.01))
    context.setLineCap(.round)
    context.strokePath()
    // A tussock of short blades hides where the stems leave the ground.
    let feet = (0..<max(2, count / 3)).map { _ in CGPoint(x: base.x + random.range(-spread, spread) * 0.8, y: base.y + 2) }
    tufts(feet, height: h * 0.16, seed: seed &+ 3, stem)
    for head in heads {
      // Feathery edges: the outline breaks into small lobes along its length.
      var left: [CGPoint] = [], right: [CGPoint] = []
      for (i, p) in head.spine.enumerated() {
        let t = Double(i) / Double(head.spine.count - 1)
        let q = i + 1 < head.spine.count ? head.spine[i + 1] : p
        let r = i > 0 ? head.spine[i - 1] : p
        let dx = q.x - r.x, dy = q.y - r.y, len = max(0.001, (dx * dx + dy * dy).squareRoot())
        let n = CGPoint(x: -dy / len, y: dx / len)
        let profile = pow(sin(.pi * pow(t, 0.75)), 0.85)
        // Soft, feathery edges: only a slight unevenness, never a saw.
        let feather = random.range(0.86, 1.02)
        let w = head.width * profile * feather
        left.append(CGPoint(x: p.x + n.x * w, y: p.y + n.y * w))
        right.append(CGPoint(x: p.x - n.x * w * 0.85, y: p.y - n.y * w * 0.85))
      }
      let whole = CGMutablePath()
      whole.move(to: head.spine[0])
      for p in left { whole.addLine(to: p) }
      for p in right.reversed() { whole.addLine(to: p) }
      whole.closeSubpath()
      fill(whole, shade)
      let lit = CGMutablePath()
      lit.move(to: head.spine[0])
      for p in left { lit.addLine(to: p) }
      for p in head.spine.reversed() { lit.addLine(to: p) }
      lit.closeSubpath()
      fill(lit, plume)
    }
  }

  /// A village home: low walls under a chala roof, its ridge gently arched and
  /// its eaves curving down at the corners.
  func hut(base: CGPoint, width w: Double, _ color: ThemeColor, roof: ThemeColor, window: ThemeColor? = nil) {
    let wall = CGRect(x: base.x - w * 0.4, y: base.y - w * 0.34, width: w * 0.8, height: w * 0.34)
    fill(wall, color)
    let thatch = CGMutablePath()
    let eave = base.y - w * 0.3
    thatch.move(to: CGPoint(x: base.x - w * 0.6, y: eave))
    thatch.addLine(to: CGPoint(x: base.x - w * 0.27, y: base.y - w * 0.74))
    thatch.addQuadCurve(to: CGPoint(x: base.x + w * 0.27, y: base.y - w * 0.74), control: CGPoint(x: base.x, y: base.y - w * 0.84))
    thatch.addLine(to: CGPoint(x: base.x + w * 0.6, y: eave))
    thatch.addQuadCurve(to: CGPoint(x: base.x - w * 0.6, y: eave), control: CGPoint(x: base.x, y: eave - w * 0.2))
    thatch.closeSubpath()
    fill(thatch, roof)
    if let window {
      glow(at: CGPoint(x: base.x + w * 0.12, y: base.y - w * 0.15), radius: w * 0.9, window, alpha: 0.45)
      fill(CGRect(x: base.x + w * 0.04, y: base.y - w * 0.24, width: w * 0.16, height: w * 0.13), window)
    }
  }

  /// A monsoon shelf cloud: a heavy, asymmetric bank whose underside sags
  /// lowest where the rain falls and breaks into a ragged edge; a few broad,
  /// uneven billows on top catch the light.
  func stormShelf(base: Double, depth: Double, sagAt: Double, sag: Double, seed: UInt64,
    top: ThemeColor, body: ThemeColor, underside: ThemeColor) {
    let billow = SceneNoise(seed: seed), rag = SceneNoise(seed: seed &+ 7)
    let upper: (Double) -> Double = { x in
      base - depth * (0.6 + 0.8 * (billow.fractal(x / 95, octaves: 3) + 0.5))
    }
    let lower: (Double) -> Double = { x in
      let d = (x - sagAt) / (self.width * 0.32)
      return base + sag * exp(-d * d) + depth * 0.06 * rag.fractal(x / 18, octaves: 3)
    }
    let shape = band(step: 2, top: upper, bottom: lower)
    context.saveGState()
    context.addPath(shape); context.clip()
    fill(nil, top: base - depth * 1.3, bottom: base + sag, [(0, top, 1), (0.35, body, 1), (0.8, body, 1), (1, underside, 1)])
    context.restoreGState()
  }
}

extension IllustrationCanvas {
  /// An aurora curtain: light hanging from a soft, bright hem along `hem`,
  /// made of fine vertical rays of uneven brightness and height that fade
  /// upward from `hemColor` through `color` into `crown`. It's computed as a
  /// small light map and drawn scaled up, so rays stay soft-edged streaks and
  /// the curtain glows (screen blend) over the sky.
  func aurora(hem: (Double) -> Double, height rayHeight: (Double) -> Double, strength: (Double) -> Double,
    seed: UInt64, hemColor: ThemeColor, color: ThemeColor, crown: ThemeColor, cell: Double = 2) {
    var top = Double.infinity, bottom = -Double.infinity
    var x = 0.0
    while x <= width { top = min(top, hem(x) - rayHeight(x) * 1.3); bottom = max(bottom, hem(x) + 8); x += 4 }
    top = max(0, top); bottom = min(height, bottom)
    guard bottom > top else { return }
    let columns = Int((width / cell).rounded(.up)) + 1, rows = Int(((bottom - top) / cell).rounded(.up)) + 1
    let fine = SceneNoise(seed: seed), coarse = SceneNoise(seed: seed &+ 17), drift = SceneNoise(seed: seed &+ 29)
    func rgb(_ c: ThemeColor) -> (Double, Double, Double) { (c.red, c.green, c.blue) }
    let (hr, hg, hb) = rgb(hemColor), (mr, mg, mb) = rgb(color), (cr, cg, cb) = rgb(crown)
    var pixels = [UInt8](repeating: 0, count: columns * rows * 4)
    for i in 0..<columns {
      let px = Double(i) * cell
      // Rays: fine streaks over broader bundles; bright rays also reach higher.
      let ray = max(0, min(1, 0.5 + fine.fractal(px / 2.6, octaves: 3) * 1.6))
      let bundle = max(0, min(1, 0.5 + coarse.fractal(px / 26, octaves: 2) * 1.5))
      let shine = pow(ray, 2) * 0.6 + bundle * 0.4
      let reach = rayHeight(px) * (0.7 + 0.5 * shine) * (0.85 + 0.3 * (drift.value(px / 40) + 0.5))
      let base = hem(px)
      let s = strength(px) * (0.3 + 0.7 * shine)
      guard s > 0.001 else { continue }
      for j in 0..<rows {
        let py = top + Double(j) * cell
        let d = base - py
        var a: Double, t: Double
        if d < 0 {
          a = exp(-pow(d / 3, 2)); t = 0
        } else {
          // Brightest just above the hem, then a long fade up the rays.
          a = (1 - exp(-d / 1.8)) * 0.35 + exp(-pow(d / reach, 1.25) * 2.6) * 0.65 + 0.35 * exp(-d / 3)
          t = min(1, d / reach)
        }
        a = min(1, a * s)
        guard a > 0.002 else { continue }
        let lower = min(1, t / 0.4), upper = max(0, (t - 0.4) / 0.6)
        let r = t < 0.4 ? hr + (mr - hr) * lower : mr + (cr - mr) * upper
        let g = t < 0.4 ? hg + (mg - hg) * lower : mg + (cg - mg) * upper
        let b = t < 0.4 ? hb + (mb - hb) * lower : mb + (cb - mb) * upper
        let k = (j * columns + i) * 4
        pixels[k] = UInt8(min(255, r * a * 255)); pixels[k + 1] = UInt8(min(255, g * a * 255))
        pixels[k + 2] = UInt8(min(255, b * a * 255)); pixels[k + 3] = UInt8(min(255, a * 255))
      }
    }
    guard let provider = CGDataProvider(data: Data(pixels) as CFData),
      let image = CGImage(width: columns, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: columns * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    else { return }
    let rect = CGRect(x: -cell / 2, y: top - cell / 2, width: Double(columns) * cell, height: Double(rows) * cell)
    context.saveGState()
    context.interpolationQuality = .high
    context.setBlendMode(.screen)
    // The canvas runs y-down; images draw y-up, so flip about the rect.
    context.translateBy(x: 0, y: rect.maxY + rect.minY)
    context.scaleBy(x: 1, y: -1)
    context.draw(image, in: rect)
    context.restoreGState()
  }
}

extension IllustrationCanvas {
  /// A flat halo: concentric discs of falling opacity around a light, the
  /// poster way, instead of a soft radial glow.
  func halo(_ center: CGPoint, radius: Double, _ color: ThemeColor, rings: [(scale: Double, alpha: Double)]) {
    for ring in rings.sorted(by: { $0.scale > $1.scale }) {
      disc(center, radius: radius * ring.scale, color, alpha: ring.alpha)
    }
  }

  /// A fine pine ridge: a dense row of small spires along `ground`, with a few
  /// taller accent trees standing out of it. Heights are fractions of the
  /// canvas height; spacing follows the trees' size.
  func pineRidge(seed: UInt64, ground: @escaping (Double) -> Double, height tall: Double, from x0: Double = -10, to x1: Double? = nil,
    accents: Double = 0.08, _ color: ThemeColor, lit: ThemeColor? = nil, litOnRight: Bool = true, groundDepth: Double? = nil) {
    let size = SceneNoise(seed: seed &+ 7)
    forest(seed: seed, ground: ground, height: (tall * height * 0.55)...(tall * height * 1.05), density: 1.15, from: x0, to: x1, color,
      tallness: { x in
        let bump = size.value(x / 7) + 0.5
        return 0.8 + 0.5 * (size.fractal(x / 60, octaves: 2) + 0.5) + (bump > 1 - accents ? 0.9 : 0)
      }, groundDepth: groundDepth, lit: lit, litOnRight: litOnRight)
  }

  /// Flat horizontal bands across a sky: capsules of light at authored
  /// heights and lengths (stage fractions), the poster way of drawing haze.
  func skyBands(_ bands: [(y: Double, from: Double, to: Double, thick: Double)], _ color: ThemeColor, alpha: Double) {
    let path = CGMutablePath()
    for band in bands {
      let t = band.thick * height, x0 = sx(band.from), x1 = sx(band.to)
      path.addRoundedRect(in: CGRect(x: x0, y: band.y * height - t / 2, width: x1 - x0, height: t), cornerWidth: t / 2, cornerHeight: t / 2)
    }
    fill(path, color, alpha: alpha)
  }

  /// Rays: alternating wedges fanning out from a low light.
  func rays(from c: CGPoint, count: Int, from a0: Double, to a1: Double, length: Double, _ color: ThemeColor, alpha: Double) {
    let path = CGMutablePath()
    let step = (a1 - a0) / Double(count * 2 - 1)
    for i in 0..<count {
      let a = a0 + Double(i * 2) * step, b = a + step
      path.move(to: c)
      path.addLine(to: CGPoint(x: c.x + cos(a) * length, y: c.y + sin(a) * length))
      path.addLine(to: CGPoint(x: c.x + cos(b) * length, y: c.y + sin(b) * length))
      path.closeSubpath()
    }
    fill(path, color, alpha: alpha)
  }

  /// A near coconut palm, drawn large: a tapered trunk with growth rings and a
  /// lit side, a crown of fronds whose leaflets hang in a saw edge below the
  /// midrib, and a cluster of nuts. Fronds facing the light take `lit`.
  func nearPalm(base: CGPoint, height h: Double, lean: Double, seed: UInt64, _ color: ThemeColor, lit: ThemeColor,
    nuts: ThemeColor, lightFromRight: Bool = false) {
    var random = SceneRandom(seed: seed)
    let crown = CGPoint(x: base.x + lean * h, y: base.y - h)
    let control = CGPoint(x: base.x + lean * h * 0.1, y: base.y - h * 0.5)
    func spine(_ t: Double) -> CGPoint {
      let u = 1 - t
      return CGPoint(x: u * u * base.x + 2 * u * t * control.x + t * t * crown.x, y: u * u * base.y + 2 * u * t * control.y + t * t * crown.y)
    }
    let w0 = h * 0.04, w1 = h * 0.022
    var left: [CGPoint] = [], right: [CGPoint] = []
    for i in 0...24 {
      let t = Double(i) / 24, p = spine(t), half = w0 + (w1 - w0) * t
      left.append(CGPoint(x: p.x - half, y: p.y)); right.append(CGPoint(x: p.x + half, y: p.y))
    }
    let trunk = CGMutablePath()
    trunk.addLines(between: left + right.reversed())
    trunk.closeSubpath()
    fill(trunk, color)
    // The lit side of the trunk, then rings across it, tilting a little.
    let side = CGMutablePath()
    let litEdge = lightFromRight ? right : left
    side.addLines(between: litEdge + (0...24).reversed().map { i in
      let p = spine(Double(i) / 24); return CGPoint(x: p.x + (lightFromRight ? 0.2 : -0.2) * (w0 + (w1 - w0) * Double(i) / 24), y: p.y)
    })
    side.closeSubpath()
    fill(side, lit)
    let rings = CGMutablePath()
    var t = 0.06
    while t < 0.94 {
      let p = spine(t), half = w0 + (w1 - w0) * t, band = max(0.6, h * 0.006)
      rings.move(to: CGPoint(x: p.x - half, y: p.y - band)); rings.addLine(to: CGPoint(x: p.x + half, y: p.y - band - half * 0.25))
      rings.addLine(to: CGPoint(x: p.x + half, y: p.y - half * 0.25)); rings.addLine(to: CGPoint(x: p.x - half, y: p.y))
      rings.closeSubpath()
      t += 0.055 + 0.02 * t
    }
    fill(rings, color, alpha: 0.55)
    // Fronds: a midrib arching out and drooping, leaflets in a saw edge.
    func frond(angle: Double, length: Double, droop: Double) -> CGPath {
      let tip = CGPoint(x: crown.x + cos(angle) * length, y: crown.y + sin(angle) * length * 0.55 + droop)
      let mid = CGPoint(x: crown.x + cos(angle) * length * 0.55, y: crown.y + sin(angle) * length * 0.55 - droop * 0.35)
      func rib(_ s: Double) -> (CGPoint, CGPoint) {
        let u = 1 - s
        let p = CGPoint(x: u * u * crown.x + 2 * u * s * mid.x + s * s * tip.x, y: u * u * crown.y + 2 * u * s * mid.y + s * s * tip.y)
        let d = CGPoint(x: 2 * u * (mid.x - crown.x) + 2 * s * (tip.x - mid.x), y: 2 * u * (mid.y - crown.y) + 2 * s * (tip.y - mid.y))
        let n = max(0.001, hypot(d.x, d.y))
        return (p, CGPoint(x: d.x / n, y: d.y / n))
      }
      let teeth = 13
      var upper: [CGPoint] = [], lower: [CGPoint] = []
      for i in 0...teeth {
        let s = Double(i) / Double(teeth)
        let (p, d) = rib(s)
        // The normal that hangs down (gravity is +y in this canvas).
        var n = CGPoint(x: -d.y, y: d.x)
        if n.y < 0 { n = CGPoint(x: -n.x, y: -n.y) }
        let leaf = length * 0.2 * pow(1 - s, 0.7) * min(1, s * 5)
        upper.append(CGPoint(x: p.x - n.x * leaf * 0.18, y: p.y - n.y * leaf * 0.18))
        if i > 0 && i < teeth {
          // A leaflet tip swept toward the frond's tip, then back to the rib.
          lower.append(CGPoint(x: p.x + n.x * leaf + d.x * leaf * 0.55, y: p.y + n.y * leaf + d.y * leaf * 0.55))
          lower.append(CGPoint(x: p.x + n.x * leaf * 0.22, y: p.y + n.y * leaf * 0.22))
        }
      }
      let path = CGMutablePath()
      path.addLines(between: upper + [tip] + lower.reversed() + [crown])
      path.closeSubpath()
      return path
    }
    let back = CGMutablePath(), front = CGMutablePath()
    let count = 9
    for i in 0..<count {
      let a = -Double.pi * 0.97 + Double.pi * 0.94 * Double(i) / Double(count - 1) + random.range(-0.07, 0.07)
      let length = h * random.range(0.42, 0.56), droop = h * random.range(0.12, 0.24)
      let path = frond(angle: a, length: length, droop: droop)
      // Fronds reaching toward the light, and the upper ones, catch it.
      let towardLight = lightFromRight ? cos(a) > 0.15 : cos(a) < -0.15
      if towardLight || sin(a) < -0.85 { front.addPath(path) } else { back.addPath(path) }
    }
    fill(back, color)
    let cluster = CGMutablePath()
    for (dx, dy) in [(-0.028, 0.03), (0.012, 0.036), (0.034, 0.022)] {
      let r = h * 0.024
      cluster.addEllipse(in: CGRect(x: crown.x + dx * h - r, y: crown.y + dy * h - r, width: r * 2, height: r * 2))
    }
    fill(cluster, nuts)
    fill(front, lit)
  }

  /// A tea-garden shade tree: a slender trunk that forks high, under a wide,
  /// domed crown of foliage lit on top over a darker underside.
  func shadeTree(base: CGPoint, height h: Double, spread: Double, seed: UInt64, _ color: ThemeColor, lit: ThemeColor,
    lightFromLeft: Bool = true) {
    var random = SceneRandom(seed: seed)
    let fork = CGPoint(x: base.x + random.range(-0.04, 0.04) * h, y: base.y - h * 0.58)
    let crownY = base.y - h * 0.78
    let trunk = CGMutablePath()
    let w0 = max(0.8, h * 0.035), w1 = max(0.5, h * 0.018)
    trunk.move(to: CGPoint(x: base.x - w0, y: base.y + 1))
    trunk.addQuadCurve(to: CGPoint(x: fork.x - w1, y: fork.y), control: CGPoint(x: base.x - w0 * 0.6, y: (base.y + fork.y) / 2))
    trunk.addLine(to: CGPoint(x: fork.x + w1, y: fork.y))
    trunk.addQuadCurve(to: CGPoint(x: base.x + w0, y: base.y + 1), control: CGPoint(x: base.x + w0 * 0.6, y: (base.y + fork.y) / 2))
    trunk.closeSubpath()
    // Two or three limbs spreading up into the crown.
    for reach in [-0.32, 0.05, 0.3] {
      let end = CGPoint(x: fork.x + reach * spread, y: crownY + h * 0.06)
      trunk.move(to: CGPoint(x: fork.x - w1 * 0.8, y: fork.y + 1))
      trunk.addQuadCurve(to: end, control: CGPoint(x: fork.x + reach * spread * 0.3, y: fork.y - h * 0.12))
      trunk.addLine(to: CGPoint(x: end.x + w1 * 0.9, y: end.y))
      trunk.addQuadCurve(to: CGPoint(x: fork.x + w1 * 0.8, y: fork.y + 1), control: CGPoint(x: fork.x + reach * spread * 0.3 + w1, y: fork.y - h * 0.1))
      trunk.closeSubpath()
    }
    fill(trunk, color)
    // The umbrella: overlapping flattened lobes along one wide, flat band.
    let crown = CGMutablePath()
    let lobes = 5
    for i in 0..<lobes {
      let t = Double(i) / Double(lobes - 1) - 0.5
      // A domed crown: lobes rise toward the middle, the sides fall away.
      let rx = spread * random.range(0.22, 0.3), ry = h * random.range(0.13, 0.17) * (1 - abs(t) * 0.4)
      let cx = base.x + t * spread * 0.75, cy = crownY - (0.5 - abs(t)) * h * 0.16 + abs(t) * h * 0.03
      crown.addEllipse(in: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2))
    }
    crown.addRoundedRect(in: CGRect(x: base.x - spread * 0.5, y: crownY - h * 0.02, width: spread, height: h * 0.07),
      cornerWidth: h * 0.035, cornerHeight: h * 0.035)
    context.saveGState()
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    fill(crown, color)
    context.addPath(crown); context.clip()
    context.translateBy(x: (lightFromLeft ? -1 : 1) * spread * 0.04, y: -h * 0.05)
    fill(crown, lit)
    context.endTransparencyLayer()
    context.restoreGState()
  }

  /// Boulders and stones: blunt polygons lit along their upper edge on the
  /// light's side, the body a step darker.
  func boulders(_ stones: [(x: Double, y: Double, r: Double)], seed: UInt64, _ color: ThemeColor, lit: ThemeColor,
    lightFromRight: Bool = true) {
    var random = SceneRandom(seed: seed)
    for stone in stones {
      let path = CGMutablePath()
      let corners = 7
      var points: [CGPoint] = []
      for i in 0..<corners {
        // Flat underside: the lower half of the outline is squashed onto the ground.
        let a = Double.pi + Double.pi * 2 * Double(i) / Double(corners) + random.range(-0.2, 0.2)
        let rr = stone.r * random.range(0.82, 1.08)
        points.append(CGPoint(x: stone.x + cos(a) * rr * 1.25, y: stone.y + min(sin(a) * rr * 0.85, stone.r * 0.15)))
      }
      path.addLines(between: points)
      path.closeSubpath()
      fill(path, lit)
      context.saveGState()
      context.addPath(path); context.clip()
      context.translateBy(x: (lightFromRight ? -1 : 1) * stone.r * 0.32, y: stone.r * 0.34)
      fill(path, color)
      context.restoreGState()
    }
  }

  /// Grass tufts: a few tapered blades fanning from each foot.
  /// `fan` sets how wide the blades open; `lean` bends them all one way
  /// (positive to the right), as reeds in a wind.
  func tufts(_ feet: [CGPoint], height t: Double, seed: UInt64, _ color: ThemeColor, fan: Double = 0.45, lean: Double = 0) {
    var random = SceneRandom(seed: seed)
    let path = CGMutablePath()
    for foot in feet {
      let blades = 3 + Int(random.unit() * 3)
      for b in 0..<blades {
        let spread = (Double(b) / Double(max(1, blades - 1)) - 0.5) * 2
        let tall = t * random.range(0.6, 1.1) * (1 - abs(spread) * 0.35)
        let tip = CGPoint(x: foot.x + spread * t * fan + lean * tall * random.range(0.6, 1.2) + random.range(-1, 1), y: foot.y - tall)
        let w = max(0.7, t * 0.09)
        path.move(to: CGPoint(x: foot.x - w + spread * 1.2, y: foot.y + 0.5))
        path.addQuadCurve(to: tip, control: CGPoint(x: foot.x + spread * t * 0.1, y: foot.y - tall * 0.55))
        path.addQuadCurve(to: CGPoint(x: foot.x + w + spread * 1.2, y: foot.y + 0.5),
          control: CGPoint(x: foot.x + spread * t * 0.1 + w, y: foot.y - tall * 0.5))
        path.closeSubpath()
      }
    }
    fill(path, color)
  }

  /// A four-pointed sparkle with concave sides.
  func sparkle(at p: CGPoint, size r: Double, _ color: ThemeColor, alpha: Double = 1) {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: p.x, y: p.y - r))
    path.addQuadCurve(to: CGPoint(x: p.x + r, y: p.y), control: p)
    path.addQuadCurve(to: CGPoint(x: p.x, y: p.y + r), control: p)
    path.addQuadCurve(to: CGPoint(x: p.x - r, y: p.y), control: p)
    path.addQuadCurve(to: CGPoint(x: p.x, y: p.y - r), control: p)
    path.closeSubpath()
    fill(path, color, alpha: alpha)
  }

  /// A setting sun: a disc whose lower part is cut by horizontal gaps that
  /// widen toward the horizon.
  func stripedSun(_ c: CGPoint, radius r: Double, _ color: ThemeColor, cuts: Int = 4, floor: Double = 0.4) {
    context.saveGState()
    let mask = CGMutablePath()
    mask.addRect(CGRect(x: c.x - r - 2, y: c.y - r - 2, width: r * 2 + 4, height: r * 2 + 4))
    // Cuts run from just above the centre down to `floor` (a fraction of the
    // radius below the centre: where the horizon hides the rest).
    for i in 0..<cuts {
      let t = Double(i) / Double(max(1, cuts - 1))
      let y = c.y + r * (-0.32 + (floor + 0.32) * t)
      let gap = r * (0.04 + 0.06 * t)
      mask.addRect(CGRect(x: c.x - r - 2, y: y, width: r * 2 + 4, height: gap))
    }
    context.addPath(mask)
    context.clip(using: .evenOdd)
    disc(c, radius: r, color)
    context.restoreGState()
  }

  /// Crisp glints on water: solid capsules in rows, a column of them under a
  /// light when `around` is given, each row a little wider and further apart.
  func glints(around x: Double, top: Double, rows: Int, width w: Double, grow: Double = 1.0, _ color: ThemeColor, alpha: Double,
    seed: UInt64) {
    var random = SceneRandom(seed: seed)
    let path = CGMutablePath()
    var y = top
    for i in 0..<rows {
      let t = Double(i) / Double(max(1, rows - 1))
      let span = w * (1 - 0.6 * t) * grow * random.range(0.55, 1.15)
      let thick = (0.7 + 0.8 * t) * random.range(0.7, 1.2)
      let drift = span * random.range(-0.22, 0.22)
      // Some rows break into two unequal pieces.
      if random.unit() < 0.35 {
        let gap = span * random.range(0.08, 0.3), split = random.range(0.25, 0.7)
        let left = x - span / 2 + drift
        path.addRoundedRect(in: CGRect(x: left, y: y, width: span * split - gap / 2, height: thick), cornerWidth: thick / 2,
          cornerHeight: thick / 2)
        path.addRoundedRect(in: CGRect(x: left + span * split + gap / 2, y: y, width: span * (1 - split) - gap / 2, height: thick),
          cornerWidth: thick / 2, cornerHeight: thick / 2)
      } else {
        path.addRoundedRect(in: CGRect(x: x - span / 2 + drift, y: y, width: span, height: thick), cornerWidth: thick / 2,
          cornerHeight: thick / 2)
      }
      y += (3 + 3.2 * Double(i)) * random.range(0.7, 1.4)
    }
    fill(path, color, alpha: alpha)
  }
}
