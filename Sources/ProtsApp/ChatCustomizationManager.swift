import AppKit
import CryptoKit
import Foundation

/// Per-chat customization rule storing optional Metal-preprocessed wallpaper and custom alert sound.
public struct ChatCustomizationRule: Codable, Equatable, Sendable {
    public let chatKey: String
    public var customWallpaperPath: String?
    public var wallpaperOpacity: Double
    public var wallpaperBlurRadius: Float
    public var customSoundName: String?

    public init(
        chatKey: String,
        customWallpaperPath: String? = nil,
        wallpaperOpacity: Double = 0.25,
        wallpaperBlurRadius: Float = 0.0,
        customSoundName: String? = nil
    ) {
        self.chatKey = chatKey
        self.customWallpaperPath = customWallpaperPath
        self.wallpaperOpacity = wallpaperOpacity
        self.wallpaperBlurRadius = wallpaperBlurRadius
        self.customSoundName = customSoundName
    }
}

/// Manages per-chat custom wallpapers (preprocessed via Metal MPS) and custom `NSSound` alerts.
/// Hashes contact names with SHA-256 in Vault mode and keeps rules RAM-only in Ephemeral mode.
@MainActor
public final class ChatCustomizationManager: ObservableObject {
    public static let availableSystemSounds: [String] = [
        "Glass", "Hero", "Submarine", "Ping", "Purr", "Pop", "Tink"
    ]

    @Published private(set) public var rules: [String: ChatCustomizationRule] = [:]
    private let storageStore: StorageStore?

    public init(storageStore: StorageStore? = nil) {
        self.storageStore = storageStore
    }

    /// Normalizes a contact/chat title, or hashes it with SHA-256 when in Encrypted Vault mode.
    public nonisolated static func key(forChatTitle title: String, isVaultMode: Bool) -> String {
        let normalized = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard isVaultMode else { return normalized }
        let digest = SHA256.hash(data: Data(normalized.utf8))
        return "vault_" + digest.map { String(format: "%02x", $0) }.joined()
    }

    public func setRule(
        forChatTitle title: String,
        wallpaperPath: String? = nil,
        opacity: Double = 0.25,
        blurRadius: Float = 0.0,
        soundName: String? = nil,
        mode: ProtsAppSessionMode
    ) {
        let chatKey = Self.key(forChatTitle: title, isVaultMode: mode == .encryptedVault)
        let rule = ChatCustomizationRule(
            chatKey: chatKey,
            customWallpaperPath: wallpaperPath,
            wallpaperOpacity: opacity,
            wallpaperBlurRadius: blurRadius,
            customSoundName: soundName
        )
        rules[chatKey] = rule

        // Never persist Ephemeral-mode rules to disk.
        if mode.isPersistent, let storageStore {
            Task(priority: .utility) {
                await storageStore.saveChatCustomization(rule)
            }
        }
    }

    public func rule(forChatTitle title: String, isVaultMode: Bool) -> ChatCustomizationRule? {
        let chatKey = Self.key(forChatTitle: title, isVaultMode: isVaultMode)
        return rules[chatKey]
    }

    public func purgeInMemoryRules() {
        rules.removeAll()
    }

    /// Plays the configured custom macOS `NSSound` for a sender if one is mapped.
    @discardableResult
    public func playCustomSoundIfConfigured(forSender title: String, isVaultMode: Bool) -> Bool {
        guard let soundName = rule(forChatTitle: title, isVaultMode: isVaultMode)?.customSoundName,
              !soundName.isEmpty else {
            return false
        }
        if let systemSound = NSSound(named: NSSound.Name(soundName)) {
            systemSound.play()
            return true
        }
        if FileManager.default.fileExists(atPath: soundName),
           let fileSound = NSSound(contentsOfFile: soundName, byReference: true) {
            fileSound.play()
            return true
        }
        return false
    }
}
