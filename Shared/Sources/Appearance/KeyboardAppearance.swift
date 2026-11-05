import Foundation

struct KeyboardAppearance: Codable, Equatable, Sendable {
  enum Mode: String, Codable, CaseIterable, Sendable { case automatic, light, dark }
  var themeID = "system"
  var mode: Mode = .automatic
  var keyOutlines = false
  /// Fraction of the themed key surface that reveals the artwork beneath it.
  var keyTransparency = 0.0
  var keyBorderStrength = 0.5
  var revision: UUID?

  init(themeID: String = "system", mode: Mode = .automatic, keyOutlines: Bool = false,
    keyTransparency: Double = 0, keyBorderStrength: Double = 0.5, revision: UUID? = nil) {
    self.themeID = themeID
    self.mode = mode
    self.keyOutlines = keyOutlines
    self.keyTransparency = keyTransparency
    self.keyBorderStrength = keyBorderStrength
    self.revision = revision
  }

  private enum CodingKeys: String, CodingKey {
    case themeID, mode, keyOutlines, keyTransparency, keyBorderStrength, revision
  }
  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    themeID = try values.decode(String.self, forKey: .themeID)
    mode = try values.decode(Mode.self, forKey: .mode)
    keyOutlines = try values.decode(Bool.self, forKey: .keyOutlines)
    keyTransparency = try values.decodeIfPresent(Double.self, forKey: .keyTransparency) ?? 0
    keyBorderStrength = try values.decodeIfPresent(Double.self, forKey: .keyBorderStrength) ?? 0.5
    revision = try values.decodeIfPresent(UUID.self, forKey: .revision)
  }

  var photoID: UUID? {
    guard themeID.hasPrefix("photo.") else { return nil }
    return UUID(uuidString: String(themeID.dropFirst(6)))
  }
  var isSystem: Bool { themeID == "system" }
  var isRecognized: Bool {
    keyTransparency.isFinite && (0...0.85).contains(keyTransparency)
      && keyBorderStrength.isFinite && (0...1).contains(keyBorderStrength)
      && (isSystem || photoID != nil || KeyboardThemeCatalog.preset(themeID) != nil)
  }
}

struct KeyboardThemePreset: Equatable, Identifiable, Sendable {
  let id: String
  let name: String
  let group: String
  /// ARGB reference colors: background, key, utility, ink, accent.
  let palette: [UInt32]
  let gradient: [UInt32]
  let positions: [Double]
  /// Row-major square color grid, with bilinear filtering between sample nodes.
  let mesh: [UInt32]
  /// An Illustrated scene (`IllustratedScene` raw value), drawn in code instead
  /// of from catalog colours.
  var scene: String? = nil
  var samples: [UInt32] { !mesh.isEmpty ? mesh : (!gradient.isEmpty ? gradient : [palette[0]]) }
  var illustratedScene: IllustratedScene? { scene.flatMap(IllustratedScene.init(rawValue:)) }
}

enum KeyboardThemeCatalog {
  static let groups = ["Colors", "Light gradient", "Dark gradient", "Illustrated"]
  static let presets = referencePresets + illustratedPresets
  /// Scenes drawn in code. IDs are stable; names follow the catalog's voice.
  static let illustratedPresets: [KeyboardThemePreset] = IllustratedScene.allCases.map { scene in
    KeyboardThemePreset(id: "illustrated_" + scene.rawValue, name: scene.title, group: "Illustrated",
      palette: [scene.fallback, 0x40FF_FFFF, 0x40FF_FFFF, 0xFFFF_FFFF, scene.accent],
      gradient: [], positions: [], mesh: [], scene: scene.rawValue)
  }
  private static let index = Dictionary(uniqueKeysWithValues: presets.map { ($0.id, $0) })
  static func preset(_ id: String) -> KeyboardThemePreset? { index[id] }
}

enum ThemeColorScheme: Sendable, Equatable {
  case light, dark
  var isDark: Bool { self == .dark }
}

/// Exact sRGB calculations shared by palette selection and its acceptance tests.
struct ThemeColor: Equatable, Sendable {
  let red: Double
  let green: Double
  let blue: Double
  init(_ argb: UInt32) {
    red = Double((argb >> 16) & 255) / 255
    green = Double((argb >> 8) & 255) / 255
    blue = Double(argb & 255) / 255
  }
  init(red: Double, green: Double, blue: Double) {
    self.red = red
    self.green = green
    self.blue = blue
  }
  static let black = ThemeColor(0xFF00_0000)
  static let white = ThemeColor(0xFFFF_FFFF)
  func blended(over background: ThemeColor, opacity: Double) -> ThemeColor {
    let a = min(1, max(0, opacity))
    return ThemeColor(
      red: red * a + background.red * (1 - a),
      green: green * a + background.green * (1 - a),
      blue: blue * a + background.blue * (1 - a))
  }
  var luminance: Double {
    func linear(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
    return linear(red) * 0.2126 + linear(green) * 0.7152 + linear(blue) * 0.0722
  }
  func contrast(with other: ThemeColor) -> Double {
    (max(luminance, other.luminance) + 0.05) / (min(luminance, other.luminance) + 0.05)
  }
}

struct KeyboardThemePalette: Equatable, Sendable {
  let ink: ThemeColor
  let surface: ThemeColor
  let tintOpacity: Double
  let accent: ThemeColor
  let actionInk: ThemeColor
  let backdropScrimOpacity: Double
  let prefersDark: Bool
  let opaqueKey: ThemeColor
  /// Whether the composed art is softened for `ink` instead of relying on the
  /// scrim alone (see `KeyboardThemeComposition.softensArt`).
  let softensArt: Bool

  /// Share of an Illustrated scene that may be accent (moon, sun, lit sail)
  /// brighter or darker than the ink's 4.5:1 limit.
  static let sceneAccentAllowance = 0.02

  init(preset: KeyboardThemePreset, scheme: ThemeColorScheme? = nil) {
    let whiteInk = scheme?.isDark ?? (preset.palette[3] & 0xFFFFFF == 0xFFFFFF)
    prefersDark = whiteInk
    let chosenInk: ThemeColor = whiteInk ? .white : .black
    ink = chosenInk
    let tint: ThemeColor = whiteInk ? .black : .white
    // Establish a readable entire backdrop first (suggestions and flick
    // legends live outside the key surfaces), then use native glass above it.
    // Judged on what the keyboard actually shows (the composed art at the
    // mask's opacity over the native material), not on every catalog sample:
    // colours that only exist where the art has faded out would otherwise
    // darken the whole keyboard for nothing.
    let plan = KeyboardThemeComposition.Plan(preset: preset, whiteInk: whiteInk)
    softensArt = plan.softens
    // Illustrated scenes may carry small bright accents (a moon, a lit sail) that
    // would otherwise dim the whole keyboard; up to this share of the canvas may
    // fall short. Everything else must read at 4.5:1.
    let accentAllowance = preset.illustratedScene == nil ? 0 : KeyboardThemePalette.sceneAccentAllowance
    func readable(at scrim: Double) -> Bool {
      KeyboardThemeComposition.Geometry.readabilityReferences.allSatisfy { geometry in
        let samples = plan.displayedRows(in: geometry, scrim: scrim, surface: tint).joined()
        let failing = samples.filter { chosenInk.contrast(with: $0) < 4.5 }.count
        return Double(failing) <= Double(samples.count) * accentAllowance
      }
    }
    var scrim = 0.0
    while !readable(at: scrim), scrim < 0.75 {
      scrim += 0.025
    }
    backdropScrimOpacity = scrim
    surface = tint
    tintOpacity = whiteInk ? 0.24 : 0.42
    opaqueKey = whiteInk ? ThemeColor(0xFF1C_1C1E) : ThemeColor(0xFFF2_F2F7)
    let originalAccent = ThemeColor(preset.palette[4])
    accent = originalAccent
    actionInk =
      ThemeColor.white.contrast(with: originalAccent)
        >= ThemeColor.black.contrast(with: originalAccent) ? .white : .black
  }

  /// Both treatments remain readable over the worst-case opposing photo color.
  static func photo(for scheme: ThemeColorScheme) -> KeyboardThemePalette {
    KeyboardThemePalette(photoScheme: scheme)
  }
  private init(photoScheme scheme: ThemeColorScheme) {
    ink = scheme.isDark ? .white : .black
    surface = scheme.isDark ? .black : .white
    tintOpacity = scheme.isDark ? 0.24 : 0.42
    accent = ThemeColor(0xFF0A_84FF)
    actionInk = .black
    backdropScrimOpacity = 0.55
    prefersDark = scheme.isDark
    opaqueKey = scheme.isDark ? ThemeColor(0xFF1C_1C1E) : ThemeColor(0xFFF2_F2F7)
    softensArt = false
  }
}

struct ThemePhotoCrop: Codable, Equatable, Sendable {
  var centerX = 0.5
  var centerY = 0.5
  var zoom = 1.0
  static let aspectRatio = 1.5

  func rectangle(imageWidth: Double, imageHeight: Double) -> (
    x: Double, y: Double, width: Double, height: Double
  ) {
    guard imageWidth > 0, imageHeight > 0 else { return (0, 0, 1, 1) }
    let aspect = imageWidth / imageHeight
    let z = zoom.isFinite ? min(4, max(1, zoom)) : 1
    let w = min(1, Self.aspectRatio / aspect) / z
    let h = min(1, aspect / Self.aspectRatio) / z
    let cx = centerX.isFinite ? min(1 - w / 2, max(w / 2, centerX)) : 0.5
    let cy = centerY.isFinite ? min(1 - h / 2, max(h / 2, centerY)) : 0.5
    return (cx - w / 2, cy - h / 2, w, h)
  }
}
