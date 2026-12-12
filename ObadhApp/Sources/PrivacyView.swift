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
                    "On your device",
                    MediaSettingsView.isAvailable
                        ? "Transliteration, autocorrect, suggestions and emoji search all run inside the keyboard. Nothing you type in a text field leaves your device."
                        : "Transliteration, autocorrect, suggestions and emoji search all run inside the keyboard. The keyboard has no network access, so nothing you type can leave your device."
                )
                if MediaSettingsView.isAvailable {
                    paragraph(
                        "GIFs and stickers",
                        "Optional, and off until you turn it on. While it is on, the keyboard contacts KLIPY only when you open the GIF panel: it sends the words you type in the GIF search field, which item you copy, and a random ID made on this iPhone. It sends nothing else you type. Turning it off deletes the ID."
                    )
                }
                paragraph(
                    "Voice typing",
                    "Speech is recognized by models running on this iPhone. Audio is never recorded to storage or sent anywhere; each phrase is held in memory only until it is transcribed. The text passes from the app to the keyboard through Obadh's own container and is deleted once it reaches your text field. The one-time model download from GitHub is the only network request \(MediaSettingsView.isAvailable ? "voice typing" : "Obadh") makes, and it carries nothing about you."
                )
                paragraph(
                    "What Obadh remembers",
                    "The emoji you use most recently, and the words you type — kept so suggestions improve as you write. Both are stored in Obadh's own container on this device."
                )
                paragraph(
                    "Full Access",
                    MediaSettingsView.isAvailable
                        ? "iOS requires it before a keyboard may play typing sounds and haptics, read the settings you choose in this app, open this app to start voice typing and receive the dictated text, or load and copy GIFs and stickers when you have turned those on. Obadh uses it for nothing else."
                        : "iOS requires it before a keyboard may play typing sounds and haptics, read the settings you choose in this app, or open this app to start voice typing and receive the dictated text. Obadh uses it for nothing else. Granting it does not send anything anywhere."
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
                    Text("Learned words cleared. Obadh starts fresh the next time you type.")
                case .failed:
                    Text("Learned words could not be cleared. Please try again.")
                case .idle, .clearing:
                    Text("Removes the words Obadh has learned from your typing. Suggestions from the built-in dictionary are unaffected.")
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
            Text("Obadh will forget everything it has learned from your typing. This can't be undone.")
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
