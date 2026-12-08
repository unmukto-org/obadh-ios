import Foundation

/// Opt-in state for online GIFs and stickers, shared by the app and the keyboard.
///
/// Nothing here is sent anywhere except `customerID`, which KLIPY asks for so a
/// user's requests can be told apart. It is a random value made on this device
/// when the feature is first turned on, tied to nothing else, and deleted when
/// the feature is turned off.
struct MediaPreferences {
    private static let enabledKey = "media.onlineEnabled"
    private static let customerIDKey = "media.customerID"
    static let appKeyInfoKey = "OBADHKlipyAppKey"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = KeyboardPreferences.sharedDefaults) {
        self.defaults = defaults
    }

    /// The KLIPY app key this build was made with, or "" when it was built
    /// without one. It comes from an untracked xcconfig; see docs/klipy.md.
    static func appKey(in bundle: Bundle = .main) -> String {
        let value = (bundle.object(forInfoDictionaryKey: appKeyInfoKey) as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // An unexpanded build setting is not a key.
        return value.hasPrefix("$(") ? "" : value
    }

    /// Off until the user turns it on. Turning it off forgets the identifier
    /// and the recents, so a later opt-in starts from nothing.
    var onlineMediaEnabled: Bool {
        get { defaults.bool(forKey: Self.enabledKey) }
        nonmutating set {
            defaults.set(newValue, forKey: Self.enabledKey)
            if !newValue {
                defaults.removeObject(forKey: Self.customerIDKey)
                Self.clearRecents(in: defaults)
            }
        }
    }

    /// Created on first use after opting in. Never derived from the device.
    var customerID: String {
        if let existing = defaults.string(forKey: Self.customerIDKey), existing.count == 36 { return existing }
        let created = UUID().uuidString.lowercased()
        defaults.set(created, forKey: Self.customerIDKey)
        return created
    }

    var hasCustomerID: Bool { defaults.string(forKey: Self.customerIDKey) != nil }

    /// Where the keyboard keeps the list of recently copied items, per catalog.
    /// References only; see `MediaRecentStore`.
    static let recentsKeys = ["media.recents.gifs", "media.recents.stickers"]

    static func clearRecents(in defaults: UserDefaults = KeyboardPreferences.sharedDefaults) {
        for key in recentsKeys { defaults.removeObject(forKey: key) }
    }

    var hasRecents: Bool { Self.recentsKeys.contains { defaults.object(forKey: $0) != nil } }
}
