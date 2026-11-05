import Foundation

/// How catalog artwork is composed on the iOS keyboard.
///
/// The iOS keyboard's art has two soft edges that are part of its look: at the
/// top it rises out of the system band (native material the extension can
/// neither paint nor remove), and at the bottom it dissolves into the system
/// dock (globe, mic). Catalog themes were sampled straight down a reference
/// keyboard without either, so they are recomposed for them:
///
/// - The first few percent of a catalog column are the reference keyboard's
///   toolbar. On iOS that place belongs to the rising top edge, so the toolbar
///   strip is dropped.
/// - The body is fitted to what the keyboard shows: its last colour lands where
///   the art is still half opaque instead of deep in the fade, where it would
///   never be seen.
/// - A distinct strip at the very bottom (Bluegrass Aurora's green, Twilight
///   Ember's ember) sat where iOS has its dock. It becomes a glow that rises
///   from the dock through the lower keys as the art dissolves.
/// - Fitting and glow only happen when the colour they bring carries light or
///   hue the native material does not already have; plain darkness ending a
///   dark theme stays in the fade, which already goes dark.
/// - Colours too bright (or too dark) for the ink are softened locally, along
///   a soft knee in lightness, rather than dimming the whole keyboard with a
///   uniform scrim for the sake of one highlight.
enum KeyboardThemeComposition {
  /// The backdrop's visible extent, in points from the top of the keyboard view.
  struct Geometry: Equatable, Sendable {
    let height: Double
    /// Where the art starts to rise in (the top of our suggestion strip).
    let revealTop: Double
    /// Where it is fully opaque (the first key row).
    let revealFull: Double

    init(height: Double, revealTop: Double, revealFull: Double) {
      self.height = max(1, height)
      self.revealTop = min(self.height, max(0, revealTop))
      self.revealFull = min(self.height, max(self.revealTop + 1, revealFull))
    }

    /// Where the art starts dissolving into the system dock.
    var fadeStart: Double {
      let fadeLength = max(72, min(125, height * 0.4))
      return max(revealFull, height - fadeLength)
    }
    /// Halfway through the dissolve: the art is half opaque here.
    var fadeMiddle: Double { fadeStart + (height - fadeStart) / 2 }

    /// Opacity of the artwork at `y`. Smootherstep ramps keep both the opacity
    /// and its rate of change continuous, so no ramp edge reads as a line.
    func maskAlpha(at y: Double) -> Double {
      if y <= revealTop { return 0 }
      if y < revealFull { return KeyboardThemeComposition.ease((y - revealTop) / (revealFull - revealTop)) }
      if y <= fadeStart { return 1 }
      return 1 - KeyboardThemeComposition.ease((y - fadeStart) / (height - fadeStart))
    }

    /// Which point of the theme's body shows at `y`, 0...1. Fitted: linear
    /// through the fully opaque keys, then easing to a stop (no kink) where the
    /// art is half opaque. `fit` blends from the catalog's own spacing (0) to
    /// fully fitted (1).
    func bodyPosition(at y: Double, fit: Double = 1) -> Double {
      let knee = fadeStart, end = fadeMiddle
      let span = knee + (end - knee) / 2
      let fitted: Double
      if y <= knee {
        fitted = y / span
      } else if y >= end {
        fitted = 1
      } else {
        let d = y - knee
        fitted = (knee + d - d * d / (2 * (end - knee))) / span
      }
      return fit * fitted + (1 - fit) * min(1, max(0, y / height))
    }

    /// How far the colour has turned toward the bottom glow at `y`: rising
    /// gently from the middle rows, complete where the art is half opaque.
    func glowMix(at y: Double) -> Double {
      let end = fadeMiddle
      let start = fadeStart - (end - fadeStart) * 1.5
      return KeyboardThemeComposition.ease((y - start) / (end - start))
    }

    /// Representative layouts the readability scrim must hold for: an iPhone
    /// portrait keyboard and a taller iPad one, where less of the art fades.
    static let readabilityReferences = [
      Geometry(height: 256, revealTop: 0, revealFull: 36),
      Geometry(height: 400, revealTop: 0, revealFull: 50),
    ]
  }

  /// Smootherstep: zero slope and curvature at both ends.
  static func ease(_ t: Double) -> Double {
    let t = min(1, max(0, t))
    return t * t * t * (t * (t * 6 - 15) + 10)
  }

  /// Rows the composed artwork is sampled at, top to bottom.
  static let rows = 64

  /// One vertical line of the theme: its body and, when it has one, the bottom
  /// strip's colour.
  struct Column: Equatable, Sendable {
    let body: [ThemeColor]
    let positions: [Double]
    let glow: ThemeColor?

    func bodyColor(at position: Double) -> ThemeColor {
      guard body.count > 1, let first = positions.first, let last = positions.last else {
        return body.first ?? .black
      }
      let p = first + min(1, max(0, position)) * (last - first)
      guard let upper = positions.firstIndex(where: { $0 >= p }), upper > 0 else { return body[0] }
      let lower = upper - 1
      let width = positions[upper] - positions[lower]
      let t = width > 0 ? (p - positions[lower]) / width : 0
      return body[upper].blended(over: body[lower], opacity: t)
    }
  }

  /// Everything about how one theme is composed under one ink.
  struct Plan: Equatable, Sendable {
    let columns: [Column]
    /// The ink is white (dark host and native material) or black.
    let whiteInk: Bool
    /// Soften too-bright or too-dark spots instead of relying on the scrim.
    let softens: Bool
    /// 0...1: how much the body is fitted to the visible keyboard.
    let fit: Double
    /// 0...1: how strongly the bottom strip glows up from the dock.
    let glow: Double

    init(preset: KeyboardThemePreset, whiteInk: Bool) {
      // Illustrated scenes are composed for the keyboard already: no fitting,
      // no glow, no softening; the readability check sees the drawing itself.
      if let scene = preset.illustratedScene {
        columns = IllustratedSceneSampler.columns(scene, night: whiteInk)
        self.whiteInk = whiteInk
        softens = false
        fit = 0
        glow = 0
        return
      }
      let columns = KeyboardThemeComposition.columns(for: preset)
      self.columns = columns
      self.whiteInk = whiteInk
      let designedWhite = preset.palette[3] & 0xFF_FFFF == 0xFF_FFFF
      softens = designedWhite == whiteInk && (!preset.gradient.isEmpty || !preset.mesh.isEmpty)
      func strength(_ colors: [ThemeColor]) -> Double {
        guard !colors.isEmpty else { return 0 }
        let presence = colors.map { KeyboardThemeComposition.presence(of: $0, whiteInk: whiteInk) }
          .reduce(0, +) / Double(colors.count)
        return KeyboardThemeComposition.ease((presence - 0.03) / 0.08)
      }
      fit = strength(columns.map { $0.bodyColor(at: 1) })
      glow = strength(columns.compactMap(\.glow))
    }

    func color(in column: Column, at y: Double, in geometry: Geometry) -> ThemeColor {
      var color = column.bodyColor(at: geometry.bodyPosition(at: y, fit: fit))
      if let tint = column.glow, glow > 0 {
        color = tint.blended(over: color, opacity: glow * geometry.glowMix(at: y))
      }
      return softens ? KeyboardThemeComposition.readable(color, whiteInk: whiteInk) : color
    }

    /// Composed colours, row-major (`rows` × columns).
    func rows(in geometry: Geometry) -> [[ThemeColor]] {
      KeyboardThemeComposition.rowPositions(in: geometry).map { y in
        columns.map { color(in: $0, at: y, in: geometry) }
      }
    }

    /// What the keyboard actually shows at each row: the scrimmed art at the
    /// mask's opacity over the native material.
    func displayedRows(in geometry: Geometry, scrim: Double, surface: ThemeColor) -> [[ThemeColor]] {
      let ys = KeyboardThemeComposition.rowPositions(in: geometry)
      let material = KeyboardThemeComposition.material(whiteInk: whiteInk)
      return rows(in: geometry).enumerated().map { index, row in
        let alpha = geometry.maskAlpha(at: ys[index])
        return row.map { surface.blended(over: $0, opacity: scrim).blended(over: material, opacity: alpha) }
      }
    }
  }

  /// The native keyboard material the art dissolves into. The themed keyboard
  /// follows the host's appearance, and so do its ink and this material, so
  /// one decides the other. Measured on device.
  static func material(whiteInk: Bool) -> ThemeColor {
    whiteInk ? ThemeColor(0xFF1F_1F1F) : ThemeColor(0xFFC0_C0C0)
  }

  /// How much a colour would add over the native material, in OKLab. Over the
  /// dark material, being darker still adds nothing: the fade already goes dark.
  static func presence(of color: ThemeColor, whiteInk: Bool) -> Double {
    let m = material(whiteInk: whiteInk).oklab, p = color.oklab
    let l = whiteInk ? max(p.l, m.l) : p.l
    return ((l - m.l) * (l - m.l) + (p.a - m.a) * (p.a - m.a) + (p.b - m.b) * (p.b - m.b)).squareRoot()
  }

  /// Adjacent samples further apart than this (OKLab) are a strip edge, not
  /// part of a gradient. Catalog gradients move at most ~0.03 per sample; the
  /// strip edges measure 0.08–0.29.
  static let stripEdge = 0.06
  /// Strips are only looked for this close to either end.
  static let stripReach = 0.1

  /// Where the body starts and ends in a vertical run of samples, dropping a
  /// toolbar strip at the top and setting a bottom strip aside as the glow.
  static func bodyRange(of colors: [ThemeColor], positions: [Double]) -> ClosedRange<Int> {
    guard colors.count > 2 else { return 0...max(0, colors.count - 1) }
    var start = 0, end = colors.count - 1
    for i in 0..<(colors.count - 1) where positions[i + 1] <= stripReach {
      if colors[i].oklabDistance(to: colors[i + 1]) > stripEdge { start = i + 1 }
    }
    for i in stride(from: colors.count - 2, through: 0, by: -1) where positions[i] >= 1 - stripReach {
      if colors[i].oklabDistance(to: colors[i + 1]) > stripEdge { end = i }
    }
    return start <= end ? start...end : 0...(colors.count - 1)
  }

  static func column(colors: [ThemeColor], positions: [Double], body: ClosedRange<Int>) -> Column {
    let tail = Array(colors.suffix(from: body.upperBound + 1))
    return Column(body: Array(colors[body]), positions: Array(positions[body]),
      glow: tail.isEmpty ? nil : ThemeColor.mean(tail))
  }

  /// Cells this far (OKLab lightness) from their neighbourhood's median are
  /// sampling artifacts. The catalog's colour grids were sampled from a
  /// rendered keyboard, and the same cells light up in every one of them where
  /// that keyboard's key legends sat.
  static let speckle = 0.035

  /// The grid with artifact cells replaced by their neighbourhood's median.
  static func despeckled(_ grid: [ThemeColor], side: Int) -> [ThemeColor] {
    func median(_ values: [Double]) -> Double {
      let sorted = values.sorted()
      let mid = sorted.count / 2
      return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }
    let lightness = grid.map { $0.oklab.l }
    return grid.indices.map { index in
      let row = index / side, col = index % side
      var neighbours: [Int] = []
      for r in max(0, row - 1)...min(side - 1, row + 1) {
        for c in max(0, col - 1)...min(side - 1, col + 1) where r != row || c != col {
          neighbours.append(r * side + c)
        }
      }
      guard abs(lightness[index] - median(neighbours.map { lightness[$0] })) > speckle else {
        return grid[index]
      }
      return ThemeColor(red: median(neighbours.map { grid[$0].red }),
        green: median(neighbours.map { grid[$0].green }),
        blue: median(neighbours.map { grid[$0].blue }))
    }
  }

  /// The preset's columns, left to right: one for a vertical gradient or a
  /// solid colour, one per grid column for a two-dimensional (mesh) theme.
  static func columns(for preset: KeyboardThemePreset) -> [Column] {
    if !preset.mesh.isEmpty {
      let side = Int(Double(preset.mesh.count).squareRoot())
      guard side > 1, side * side == preset.mesh.count else { return [] }
      let grid = despeckled(preset.mesh.map(ThemeColor.init), side: side)
      let positions = (0..<side).map { Double($0) / Double(side - 1) }
      // One strip decision for the whole grid, from each row's mean, so every
      // column drops and keeps the same rows.
      let means = (0..<side).map { row in ThemeColor.mean(Array(grid[(row * side)..<((row + 1) * side)])) }
      let body = bodyRange(of: means, positions: positions)
      return (0..<side).map { col in
        column(colors: (0..<side).map { grid[$0 * side + col] }, positions: positions, body: body)
      }
    }
    if !preset.gradient.isEmpty, preset.gradient.count == preset.positions.count {
      let colors = preset.gradient.map(ThemeColor.init)
      return [column(colors: colors, positions: preset.positions,
        body: bodyRange(of: colors, positions: preset.positions))]
    }
    return [Column(body: [ThemeColor(preset.palette[0])], positions: [0], glow: nil)]
  }

  /// The y of each composed row, top to bottom.
  static func rowPositions(in geometry: Geometry) -> [Double] {
    (0..<rows).map { Double($0) / Double(rows - 1) * geometry.height }
  }

  /// Contrast the softening aims for: a hair above the 4.5 the scrim checks,
  /// so interpolation between composed rows cannot dip under it.
  static let softenedContrast = 4.6
  /// Width of the soft knee, in OKLab lightness. Colours further than this
  /// from the readable limit are untouched; closer ones bend toward the limit
  /// smoothly and never reach past it.
  static let softKnee = 0.08

  /// Ease a colour's lightness so the ink stays readable on it, keeping its hue
  /// and as much of its saturation as fits in sRGB.
  static func readable(_ color: ThemeColor, whiteInk: Bool) -> ThemeColor {
    let lab = color.oklab
    // Luminance the ink needs: white ink ≥ softenedContrast means Y at most
    // 1.05/c − 0.05; black ink means Y at least 0.05·c − 0.05.
    let limitY = whiteInk ? 1.05 / softenedContrast - 0.05 : 0.05 * softenedContrast - 0.05
    // Lightness at which this hue reaches that luminance.
    var lo = 0.0, hi = 1.0
    for _ in 0..<32 {
      let mid = (lo + hi) / 2
      if ThemeColor(oklab: (mid, lab.a, lab.b)).luminance < limitY { lo = mid } else { hi = mid }
    }
    let limitL = (lo + hi) / 2
    let l: Double
    if whiteInk {
      let knee = limitL - softKnee
      l = lab.l <= knee ? lab.l : knee + softKnee * (1 - exp(-(lab.l - knee) / softKnee))
    } else {
      let knee = limitL + softKnee
      l = lab.l >= knee ? lab.l : knee - softKnee * (1 - exp(-(knee - lab.l) / softKnee))
    }
    guard l != lab.l else { return color }
    // Bring it back into sRGB by giving up chroma, never lightness or hue.
    var chroma = 1.0
    for _ in 0..<24 where !ThemeColor.inGamut(oklab: (l, lab.a * chroma, lab.b * chroma)) {
      chroma *= 0.92
    }
    return ThemeColor(oklab: (l, lab.a * chroma, lab.b * chroma))
  }
}

extension ThemeColor {
  static func mean(_ colors: [ThemeColor]) -> ThemeColor {
    let n = Double(max(1, colors.count))
    return ThemeColor(red: colors.map(\.red).reduce(0, +) / n,
      green: colors.map(\.green).reduce(0, +) / n, blue: colors.map(\.blue).reduce(0, +) / n)
  }

  /// OKLab, for perceptual distances and lightness edits.
  var oklab: (l: Double, a: Double, b: Double) {
    func linear(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
    let r = linear(red), g = linear(green), b = linear(blue)
    let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
    let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
    let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
    return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
  }

  /// From OKLab; components outside sRGB are clamped.
  init(oklab lab: (l: Double, a: Double, b: Double)) {
    let rgb = ThemeColor.linearRGB(oklab: lab)
    func encode(_ x: Double) -> Double {
      let x = min(1, max(0, x))
      return x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055
    }
    self.init(red: encode(rgb.r), green: encode(rgb.g), blue: encode(rgb.b))
  }

  static func inGamut(oklab lab: (l: Double, a: Double, b: Double)) -> Bool {
    let rgb = linearRGB(oklab: lab)
    let range = -0.0001...1.0001
    return range.contains(rgb.r) && range.contains(rgb.g) && range.contains(rgb.b)
  }

  private static func linearRGB(oklab lab: (l: Double, a: Double, b: Double)) -> (r: Double, g: Double, b: Double) {
    let l = pow(lab.l + 0.3963377774 * lab.a + 0.2158037573 * lab.b, 3)
    let m = pow(lab.l - 0.1055613458 * lab.a - 0.0638541728 * lab.b, 3)
    let s = pow(lab.l - 0.0894841775 * lab.a - 1.2914855480 * lab.b, 3)
    return (4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
  }

  func oklabDistance(to other: ThemeColor) -> Double {
    let p = oklab, q = other.oklab
    return ((p.l - q.l) * (p.l - q.l) + (p.a - q.a) * (p.a - q.a) + (p.b - q.b) * (p.b - q.b)).squareRoot()
  }
}
