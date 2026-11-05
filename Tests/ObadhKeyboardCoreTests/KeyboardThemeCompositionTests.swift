import XCTest

@testable import ObadhKeyboardCore

final class KeyboardThemeCompositionTests: XCTestCase {
  private typealias Composition = KeyboardThemeComposition
  private let phone = Composition.Geometry(height: 256, revealTop: 0, revealFull: 36)

  private func preset(_ name: String) throws -> KeyboardThemePreset {
    try XCTUnwrap(KeyboardThemeCatalog.presets.first { $0.name == name })
  }

  func testEdgeStripsAreFoundExactlyWhereTheCatalogHasThem() {
    let withGlow = KeyboardThemeCatalog.presets.filter {
      Composition.columns(for: $0).contains { $0.glow != nil }
    }.map(\.name)
    // Only these four gradients end in a distinct strip. The five mesh themes
    // brighten toward the bottom instead (a highlight band, not a strip), which
    // the body fit brings into view on its own.
    XCTAssertEqual(Set(withGlow), ["Lagoon Current", "Eclipse Smoke", "Bluegrass Aurora", "Twilight Ember"])
  }

  func testBluegrassAuroraShowsItsGreenWhileTheArtIsStillVisible() throws {
    let column = try XCTUnwrap(Composition.columns(for: preset("Bluegrass Aurora")).first)
    let green = try XCTUnwrap(column.glow)
    XCTAssertGreaterThan(green.green, green.blue)
    // The body itself stays blue: the green is only the strip.
    XCTAssertTrue(column.body.allSatisfy { $0.blue > $0.green })
    // Where the art is still half opaque, the colour has fully turned green.
    let y = phone.fadeMiddle
    XCTAssertEqual(phone.maskAlpha(at: y), 0.5, accuracy: 0.001)
    let plan = KeyboardThemeComposition.Plan(preset: try preset("Bluegrass Aurora"), whiteInk: true)
    XCTAssertEqual(plan.glow, 1, accuracy: 0.001)
    // Softening may ease its lightness, never its hue.
    let shown = plan.color(in: column, at: y, in: phone).oklab, g = green.oklab
    XCTAssertEqual(atan2(shown.b, shown.a), atan2(g.b, g.a), accuracy: 0.02)
  }

  func testBodyIsFittedToTheVisibleKeyboardWithoutKinks() {
    for geometry in Composition.Geometry.readabilityReferences + [phone] {
      let ys = stride(from: 0.0, through: geometry.height, by: 0.5).map { $0 }
      let positions = ys.map { geometry.bodyPosition(at: $0) }
      XCTAssertEqual(positions.first, 0)
      XCTAssertEqual(geometry.bodyPosition(at: geometry.fadeMiddle), 1, accuracy: 1e-9)
      XCTAssertEqual(positions.last, 1)
      let steps = zip(positions, positions.dropFirst()).map { $1 - $0 }
      XCTAssertTrue(steps.allSatisfy { $0 >= -1e-12 }, "never runs backwards")
      // Continuous slope: neighbouring steps differ by a hair, so there is no
      // corner for the eye to catch as a line.
      let bends = zip(steps, steps.dropFirst()).map { abs($1 - $0) }
      XCTAssertLessThan(bends.max() ?? 1, 0.0002)
    }
  }

  func testThemesWithoutStripsAreOnlyFittedNotRecoloured() throws {
    let preset = try preset("Violet Supernova")
    let column = try XCTUnwrap(Composition.columns(for: preset).first)
    XCTAssertNil(column.glow)
    XCTAssertEqual(column.body.count, preset.gradient.count)
    // Its pink end now lands where the art is half opaque.
    let end = ThemeColor(preset.gradient.last!)
    let plan = KeyboardThemeComposition.Plan(preset: preset, whiteInk: true)
    XCTAssertEqual(plan.fit, 1, accuracy: 0.001)
    XCTAssertLessThan(column.bodyColor(at: phone.bodyPosition(at: phone.fadeMiddle, fit: plan.fit))
      .oklabDistance(to: end), 0.001)
  }

  func testDarknessAlreadyGivenByTheFadeIsNotPulledIntoView() throws {
    // Eclipse Smoke ends (body and strip) in black, darker than the dark dock:
    // fitting would draw a black band above a lighter fade.
    let plan = KeyboardThemeComposition.Plan(preset: try preset("Eclipse Smoke"), whiteInk: true)
    XCTAssertEqual(plan.fit, 0, accuracy: 0.001)
    XCTAssertEqual(plan.glow, 0, accuracy: 0.001)
  }

  func testMeshSamplingArtifactsAreRemoved() throws {
    // The same cells are lit in every mesh theme where the reference
    // keyboard's legends sat; (14, 5) is the brightest of them.
    for name in ["Sunset Mosaic", "Aurora Rift", "Cerulean Meridian", "Velvet Cosmos", "Ember Nebula"] {
      let preset = try preset(name)
      let raw = preset.mesh.map(ThemeColor.init)
      let clean = KeyboardThemeComposition.despeckled(raw, side: 17)
      XCTAssertGreaterThan(raw[14 * 17 + 5].oklab.l - clean[14 * 17 + 5].oklab.l, 0.2, name)
      // Most of the artwork is untouched.
      XCTAssertGreaterThan(zip(raw, clean).filter { $0 == $1 }.count, 260, name)
    }
  }

  func testHiddenStripsNoLongerDarkenTheWholeKeyboard() throws {
    for name in ["Ember Nebula", "Velvet Cosmos", "Aurora Rift", "Bluegrass Aurora"] {
      let palette = KeyboardThemePalette(preset: try preset(name), scheme: .dark)
      XCTAssertLessThanOrEqual(palette.backdropScrimOpacity, 0.3, name)
    }
  }
}
