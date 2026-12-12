import Foundation

/// A controller under test learns into an engine and a store of its own, so
/// what one test types never changes another test's suggestions, and nothing
/// is written to the App Group.
enum IsolatedPersonalData {
    static func engine() -> KeyboardEngine { ObadhEngineClient() }

    static func store() -> PersonalStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("obadh-personal-\(UUID().uuidString)", isDirectory: true)
        return PersonalStore(directory: directory)
    }
}
