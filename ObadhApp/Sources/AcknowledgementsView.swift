import SwiftUI

/// The third-party components Obadh ships, and their license texts.
///
/// Read from `Acknowledgements.json`, which `scripts/generate-acknowledgements.py`
/// generates from the engine bridge's Cargo graph and
/// `scripts/acknowledgements/config.json`. `THIRD_PARTY_NOTICES.md` comes from the
/// same run, so the two cannot disagree. Do not edit the JSON by hand.
struct Acknowledgements: Decodable, Sendable {
    struct Section: Decodable, Sendable, Identifiable {
        let title: String
        let footer: String
        let components: [Component]
        var id: String { title }
    }

    struct Component: Decodable, Sendable, Identifiable {
        let name: String
        let version: String
        let license: String
        let url: String
        let note: String
        /// Indices into `texts`; identical license texts are stored once.
        let texts: [Int]
        var id: String { "\(name) \(version)" }
    }

    let sections: [Section]
    let texts: [String]

    /// Decoded once, on first use. About is visited rarely, so this never costs
    /// launch time.
    static let bundled: Acknowledgements? = {
        guard let url = Bundle.main.url(forResource: "Acknowledgements", withExtension: "json"),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return try? JSONDecoder().decode(Acknowledgements.self, from: data)
    }()
}

struct AcknowledgementsView: View {
    private let acknowledgements = Acknowledgements.bundled

    var body: some View {
        List {
            if let acknowledgements {
                ForEach(acknowledgements.sections) { section in
                    Section {
                        ForEach(section.components) { component in
                            NavigationLink {
                                AcknowledgementDetailView(
                                    component: component,
                                    texts: component.texts.map { acknowledgements.texts[$0] }
                                )
                            } label: {
                                row(component)
                            }
                        }
                    } header: {
                        Text(section.title)
                    } footer: {
                        if !section.footer.isEmpty {
                            Text(section.footer)
                        }
                    }
                }
            } else {
                ContentUnavailableView("Acknowledgements Unavailable", systemImage: "doc.text")
            }
        }
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ component: Acknowledgements.Component) -> some View {
        LabeledContent {
            Text(component.license)
        } label: {
            Text(component.name)
            if !component.version.isEmpty {
                Text(component.version)
            }
        }
    }
}

struct AcknowledgementDetailView: View {
    let component: Acknowledgements.Component
    let texts: [String]

    var body: some View {
        List {
            Section {
                if !component.version.isEmpty {
                    LabeledContent("Version", value: component.version)
                }
                LabeledContent("License", value: component.license)
                if let url = URL(string: component.url) {
                    LabeledContent("Source") {
                        Link(url.host() ?? component.url, destination: url)
                    }
                }
            } footer: {
                Text(component.note)
            }

            ForEach(Array(texts.enumerated()), id: \.offset) { index, text in
                Section(texts.count > 1 ? "License Text \(index + 1)" : "License Text") {
                    // One row per paragraph, so the longest text (ONNX Runtime's
                    // notices, about 300 KB) is laid out lazily as it scrolls.
                    ForEach(Array(LicenseParagraphs.split(text).enumerated()), id: \.offset) { _, paragraph in
                        Text(paragraph)
                            .font(.footnote)
                            .textSelection(.enabled)
                            .listRowSeparator(.hidden)
                    }
                }
            }
        }
        .navigationTitle(component.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// License files are hard-wrapped at about 80 columns, which wraps badly on a
/// phone. Prose paragraphs are rejoined into one line each; anything laid out by
/// hand (lists, tables, rules, aligned columns) keeps its line breaks.
enum LicenseParagraphs {
    static func split(_ text: String) -> [String] {
        text.components(separatedBy: "\n\n")
            .map(reflow)
            .filter { !$0.isEmpty }
    }

    static func reflow(_ paragraph: String) -> String {
        let lines = paragraph.split(separator: "\n")
            .map(String.init)
            .filter { !$0.allSatisfy(\.isWhitespace) }
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        if trimmed.count > 1, !trimmed.contains(where: isLaidOut) {
            return trimmed.joined(separator: " ")
        }
        let indent = lines.map { $0.prefix(while: { $0 == " " }).count }.min() ?? 0
        return lines.map { String($0.dropFirst(indent)) }.joined(separator: "\n")
    }

    private static func isLaidOut(_ line: String) -> Bool {
        if line.contains("   ") { return true }
        if let first = line.first, "*-•=_#|+".contains(first) { return true }
        return false
    }
}
