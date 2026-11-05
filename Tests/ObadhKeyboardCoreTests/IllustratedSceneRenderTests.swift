import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import ObadhKeyboardCore

final class IllustratedSceneRenderTests: XCTestCase {
  func testEverySceneRendersBothVariantsQuickly() {
    for scene in IllustratedScene.allCases {
      for night in [false, true] {
        let start = Date()
        let image = IllustrationRenderer.image(scene, night: night, width: 440, height: 256, scale: 3)
        XCTAssertNotNil(image, scene.rawValue)
        XCTAssertEqual(image?.width, 1320)
        let elapsed = Date().timeIntervalSince(start)
        if ProcessInfo.processInfo.environment["SCENE_TIMING"] != nil {
          print("SCENE-TIMING \(scene.rawValue) \(night ? "night" : "day") \(Int(elapsed * 1000)) ms")
        }
        XCTAssertLessThan(elapsed, 1.5, scene.rawValue)
      }
    }
  }

  /// Writes PNGs for visual review when SCENE_DUMP names a directory.
  func testDumpScenesForReview() throws {
    guard let directory = ProcessInfo.processInfo.environment["SCENE_DUMP"] else { throw XCTSkip("SCENE_DUMP not set") }
    let only = ProcessInfo.processInfo.environment["SCENE_ONLY"]
    for scene in IllustratedScene.allCases where only == nil || only == scene.rawValue {
      for night in [false, true] {
        for (label, w, h) in [("phone", 440.0, 256.0), ("wide", 900.0, 200.0)] {
          guard let image = IllustrationRenderer.image(scene, night: night, width: w, height: h, scale: 2) else { continue }
          let url = URL(fileURLWithPath: directory).appendingPathComponent("\(scene.rawValue)-\(night ? "night" : "day")-\(label).png")
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
          CGImageDestinationAddImage(destination, image, nil)
          CGImageDestinationFinalize(destination)
        }
      }
    }
  }
}
