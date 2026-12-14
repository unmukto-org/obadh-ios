import SwiftUI

/// The opt-in for online GIFs and stickers. This screen exists only in builds
/// made with a KLIPY key; without one, nothing about the feature is shown.
struct MediaSettingsView: View {
    private let preferences = MediaPreferences()

    @State private var isEnabled: Bool
    @State private var didClear = false

    init() {
        _isEnabled = State(initialValue: MediaPreferences().onlineMediaEnabled)
    }

    static var isAvailable: Bool { !MediaPreferences.appKey().isEmpty }

    var body: some View {
        Form {
            Section {
                Toggle("Online GIFs & Stickers", isOn: $isEnabled)
                    .accessibilityIdentifier("online-media-toggle")
                    .onChange(of: isEnabled) { _, enabled in
                        preferences.onlineMediaEnabled = enabled
                        didClear = false
                    }
            } footer: {
                Text("Open GIFs & Stickers from the emoji panel. Tap an item to copy it, then paste it into your message. Requires Full Access.")
            }

            Section("What is sent") {
                paragraph("When You Search", "KLIPY receives your search and a random ID for this installation.")
                paragraph("When You Copy", "KLIPY receives the item you copy, the search that found it, and the same ID.")
                paragraph("What Stays Private", "Obadh sends no other typing, app names, contacts, clipboard contents, or device or advertising IDs to KLIPY. Obadh shows no ads.")
                paragraph("Turning It Off", "Removes the ID and recents from this device. Turning it on again creates a new ID.")
            }

            Section {
                Button("Clear Recent GIFs & Stickers", role: .destructive) {
                    MediaPreferences.clearRecents()
                    withAnimation { didClear = true }
                }
            } footer: {
                Text(didClear
                    ? "Recents cleared."
                    : "Obadh saves a list of recent items. The images aren't stored.")
            }

            Section {
                Link("KLIPY Privacy Policy", destination: URL(string: "https://klipy.com/support/privacy-policy")!)
                Link("KLIPY Terms", destination: URL(string: "https://klipy.com/support/terms-services")!)
            } header: {
                Text("Powered by KLIPY")
            } footer: {
                Text("GIFs and stickers belong to their owners. Unmukto develops Obadh independently. It is not a KLIPY product, and KLIPY does not support it.")
            }
        }
        .navigationTitle("GIFs & Stickers")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func paragraph(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(body).font(.callout).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
