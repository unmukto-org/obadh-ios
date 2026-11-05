import CoreGraphics
import Foundation
import Synchronization

/// A scene reduced to the composition's columns (17 across, one sample per
/// composed row), for the readability check and the fallback colour. Rendered
/// once at about 104 × 64 pixels per scene and variant, then cached.
enum IllustratedSceneSampler {
  private static let cache = Mutex<[String: [KeyboardThemeComposition.Column]]>([:])
  static let columnCount = 17

  static func columns(_ scene: IllustratedScene, night: Bool) -> [KeyboardThemeComposition.Column] {
    let key = scene.rawValue + (night ? "-night" : "-day")
    if let hit = cache.withLock({ $0[key] }) { return hit }
    let rows = KeyboardThemeComposition.rows
    let width = 414.0, height = 256.0
    guard let image = IllustrationRenderer.image(scene, night: night, width: width, height: height,
      scale: Double(rows) / height, dither: false),
      let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data)
    else { return [] }
    let pixelWidth = image.width, pixelHeight = image.height, stride = image.bytesPerRow
    let positions = (0..<pixelHeight).map { Double($0) / Double(max(1, pixelHeight - 1)) }
    let result = (0..<columnCount).map { column -> KeyboardThemeComposition.Column in
      let x0 = column * pixelWidth / columnCount, x1 = max(x0 + 1, (column + 1) * pixelWidth / columnCount)
      let body = (0..<pixelHeight).map { row -> ThemeColor in
        var r = 0, g = 0, b = 0
        for x in x0..<x1 {
          let i = row * stride + x * 4
          r += Int(bytes[i]); g += Int(bytes[i + 1]); b += Int(bytes[i + 2])
        }
        let n = Double((x1 - x0) * 255)
        return ThemeColor(red: Double(r) / n, green: Double(g) / n, blue: Double(b) / n)
      }
      return KeyboardThemeComposition.Column(body: body, positions: positions, glow: nil)
    }
    cache.withLock { $0[key] = result }
    return result
  }

  /// The scene's average colour through its clear middle: what to show for the
  /// instant before the full drawing is ready.
  static func averageColor(_ scene: IllustratedScene, night: Bool) -> ThemeColor {
    let columns = columns(scene, night: night)
    let middle = columns.flatMap { column in
      column.body.enumerated().filter { (0.2...0.6).contains(column.positions[$0.offset]) }.map(\.element)
    }
    return middle.isEmpty ? .black : ThemeColor.mean(middle)
  }
}
