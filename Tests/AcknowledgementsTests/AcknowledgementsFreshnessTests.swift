import CryptoKit
import Foundation
import XCTest

/// The bundled acknowledgements record a SHA-256 of every input that decides what
/// ships (the bridge's Cargo.toml and Cargo.lock, the sherpa-onnx pin, the voice
/// model catalog). If one changes without `scripts/generate-acknowledgements.py`
/// being rerun, the app would ship a stale license list; this fails instead.
/// The script's own `--check` is the full comparison; this one needs no cargo.
final class AcknowledgementsFreshnessTests: XCTestCase {
    private struct Bundled: Decodable {
        struct Section: Decodable { let shipped: Bool; let components: [Component] }
        struct Component: Decodable { let name: String; let license: String; let texts: [Int] }
        let inputs: [String: String]
        let sections: [Section]
        let texts: [String]
    }

    private let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func bundled() throws -> Bundled {
        let data = try Data(contentsOf: root.appendingPathComponent("ObadhApp/Resources/Acknowledgements.json"))
        return try JSONDecoder().decode(Bundled.self, from: data)
    }

    func testInputsMatchWhatTheAcknowledgementsWereGeneratedFrom() throws {
        let acknowledgements = try bundled()
        XCTAssertFalse(acknowledgements.inputs.isEmpty)
        for (path, recorded) in acknowledgements.inputs.sorted(by: { $0.key < $1.key }) {
            let data = try Data(contentsOf: root.appendingPathComponent(path))
            let current = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(
                current, recorded,
                "\(path) changed since the acknowledgements were generated. Run scripts/generate-acknowledgements.py."
            )
        }
    }

    func testEveryShippedComponentHasItsLicenseText() throws {
        let acknowledgements = try bundled()
        let shipped = acknowledgements.sections.filter(\.shipped)
        XCTAssertFalse(shipped.isEmpty)
        for component in shipped.flatMap(\.components) {
            XCTAssertFalse(component.license.isEmpty, component.name)
            XCTAssertFalse(component.texts.isEmpty, "\(component.name) has no license text")
            for index in component.texts {
                XCTAssertTrue(acknowledgements.texts.indices.contains(index), component.name)
            }
        }
    }
}
