import notify
import SwiftUI

struct PrivacyView: View {
    private enum ClearState { case idle, clearing, cleared, failed }

    @State private var isConfirmingClear = false
    @State private var clearState = ClearState.idle

    var body: some View {
        Form {
            Section {
                paragraph(
                    "Typing",
                    "Obadh processes typing, corrections, suggestions, and emoji searches on this device."
                )
                if MediaSettingsView.isAvailable {
                    paragraph(
                        "GIFs and stickers",
                        "Off by default. When enabled, KLIPY receives GIF searches, items you copy, and a random ID. No other typing is sent. Turning the feature off removes the ID from this device."
                    )
                }
                paragraph(
                    "Voice typing",
                    "Obadh recognizes speech on this device and never saves or sends audio. It clears the transcript it shares with the keyboard after insertion. Bangla Voice requires a one-time download from GitHub."
                )
                paragraph(
                    "Stored data",
                    "Obadh saves recent emoji and learns words from your typing on this device."
                )
                paragraph(
                    "Full Access",
                    MediaSettingsView.isAvailable
                        ? "Required for the keyboard to use app settings, play sounds and haptics, use voice typing, and load or copy online GIFs and stickers."
                        : "Required for the keyboard to use app settings, play sounds and haptics, and use voice typing."
                )
            }

            Section {
                Button("Clear Learned Words", role: .destructive) {
                    isConfirmingClear = true
                }
                .disabled(clearState == .clearing)
            } footer: {
                switch clearState {
                case .cleared:
                    Text("Learned words cleared.")
                case .failed:
                    Text("Couldn't clear learned words. Try again.")
                case .idle, .clearing:
                    Text("Built-in suggestions stay available.")
                }
            }
        }
        .navigationTitle("Privacy")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Clear learned words?",
            isPresented: $isConfirmingClear,
            titleVisibility: .visible
        ) {
            Button("Clear", role: .destructive) {
                clearLearnedWords()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone.")
        }
    }

    /// The keyboard is the store's one writer: the app raises the clear marker
    /// and deletes the files in one locked step, and a running keyboard drops
    /// what it holds when told. The file work (a durable write, a lock the
    /// keyboard may hold while saving) runs off the main thread.
    private func clearLearnedWords() {
        clearState = .clearing
        Task.detached(priority: .userInitiated) {
            let store = PersonalStore.shared()
            let outcome = store.requestClear()
            store.removeLegacyData(defaults: KeyboardPreferences.sharedDefaults)
            // A running keyboard honours a marker that moved, even when
            // something could not be deleted.
            if outcome.generation != nil { notify_post(PersonalStore.clearedNotification) }
            let cleared = if case .cleared = outcome { true } else { false }
            await MainActor.run {
                withAnimation { clearState = cleared ? .cleared : .failed }
            }
        }
    }

    private func paragraph(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(body).font(.callout).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}
