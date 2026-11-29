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
                Text("Adds a GIF button to the emoji panel. Tap a GIF or sticker to copy it, then paste it in your message. Needs Full Access, because iOS requires it for the internet and the clipboard.")
            }

            Section("What is sent") {
                paragraph("When you search", "The words you type in the GIF search field, and a random ID made on this iPhone for this feature. KLIPY uses the ID to tell one keyboard's requests from another's.")
                paragraph("When you copy one", "Which GIF or sticker it was, the search that found it, and the same random ID.")
                paragraph("Never", "Anything else you type, the app you are typing in, your contacts, your clipboard, or any device or advertising identifier. Obadh shows no ads.")
                paragraph("Turning this off", "Deletes the random ID and your recents from this iPhone. Turning it on again starts with a new ID.")
            }

            Section {
                Button("Clear Recent GIFs & Stickers", role: .destructive) {
                    MediaPreferences.clearRecents()
                    withAnimation { didClear = true }
                }
            } footer: {
                Text(didClear
                    ? "Recents cleared."
                    : "Recents are a short list of what you copied, kept on this iPhone. The images themselves are not stored.")
            }

            Section {
                Link("KLIPY Privacy Policy", destination: URL(string: "https://klipy.com/support/privacy-policy")!)
                Link("KLIPY Terms", destination: URL(string: "https://klipy.com/support/terms-services")!)
            } header: {
                Text("Powered by KLIPY")
            } footer: {
                Text("GIFs and stickers are provided by KLIPY and belong to their owners. Obadh is developed independently by Unmukto. It is not a KLIPY product, and KLIPY does not provide support for it.")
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
