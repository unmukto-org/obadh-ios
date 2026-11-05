import XCTest

@testable import ObadhKeyboardCore

/// Writes every theme's composition for visual review when THEME_DUMP is set.
final class ThemeCompositionDumpTests: XCTestCase {
  func testDumpCompositionForReview() throws {
    guard let path = ProcessInfo.processInfo.environment["THEME_DUMP"] else { throw XCTSkip("THEME_DUMP not set") }
    let geometry = KeyboardThemeComposition.Geometry(height: 256, revealTop: 0, revealFull: 36)
    func hex(_ c: ThemeColor) -> String {
      String(format: "%02X%02X%02X", Int((c.red * 255).rounded()), Int((c.green * 255).rounded()), Int((c.blue * 255).rounded()))
    }
    var out: [[String: Any]] = []
    for preset in KeyboardThemeCatalog.presets {
      var entry: [String: Any] = ["id": preset.id, "name": preset.name, "group": preset.group]
      for scheme in [ThemeColorScheme.dark, .light] {
        let palette = KeyboardThemePalette(preset: preset, scheme: scheme)
        let plan = KeyboardThemeComposition.Plan(preset: preset, whiteInk: scheme.isDark)
        let rows = plan.rows(in: geometry)
        entry[scheme.isDark ? "dark" : "light"] = [
          "scrim": palette.backdropScrimOpacity, "softens": palette.softensArt,
          "fit": plan.fit, "glow": plan.glow,
          "rows": rows.map { $0.map(hex) },
        ]
      }
      out.append(entry)
    }
    try JSONSerialization.data(withJSONObject: out).write(to: URL(fileURLWithPath: path))
  }
}
