import AppKit
import CryptoKit
import Foundation
import WebKit

/// Isolated execution modes for ProtsApp Switch (`Cmd + Shift + N`).
public enum ProtsAppSessionMode: String, Codable, CaseIterable, Equatable, Sendable {
    case standard
    case ephemeral
    case encryptedVault

    public var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .ephemeral: return "Ephemeral (RAM-Only)"
        case .encryptedVault: return "Encrypted Vault"
        }
    }

    public var shortBadgeText: String? {
        switch self {
        case .standard: return nil
        case .ephemeral: return "RAM"
        case .encryptedVault: return "VAULT"
        }
    }

    public var isIsolated: Bool {
        self != .standard
    }

    public var isPersistent: Bool {
        self != .ephemeral
    }

    public var nextMode: ProtsAppSessionMode {
        switch self {
        case .standard: return .ephemeral
        case .ephemeral: return .encryptedVault
        case .encryptedVault: return .standard
        }
    }
}

/// Metadata for the secondary Encrypted Vault profile, encrypted at rest with CryptoKit AES-GCM.
public struct VaultMetadata: Codable, Equatable, Sendable {
    public let vaultUUID: UUID
    public let createdAt: Date

    public init(vaultUUID: UUID = UUID(), createdAt: Date = Date()) {
        self.vaultUUID = vaultUUID
        self.createdAt = createdAt
    }

    public static func encrypt(_ metadata: VaultMetadata, using key: SymmetricKey) throws -> Data {
        let plaintext = try JSONEncoder().encode(metadata)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else {
            throw CocoaError(.coderInvalidValue)
        }
        return combined
    }

    public static func decrypt(_ combinedData: Data, using key: SymmetricKey) throws -> VaultMetadata {
        let box = try AES.GCM.SealedBox(combined: combinedData)
        let plaintext = try AES.GCM.open(box, using: key)
        return try JSONDecoder().decode(VaultMetadata.self, from: plaintext)
    }
}

/// Manages ProtsApp Switch (`Standard`, `Ephemeral RAM-Only`, `Encrypted Vault`),
/// strictly caching `WKWebsiteDataStore` instances, managing screen-share protection,
/// and executing one-keystroke Panic Wipe (`Cmd + Shift + W`).
@MainActor
public final class ProtsAppSwitchManager: ObservableObject {
    @Published private(set) public var activeMode: ProtsAppSessionMode = .standard
    @Published private(set) public var vaultUUID: UUID

    public var onScreenMirroringDetectedInVault: (() -> Void)?

    private let standardStore: WKWebsiteDataStore = .default()
    private var ephemeralStore: WKWebsiteDataStore?
    private var vaultStore: WKWebsiteDataStore?
    private var screenObserver: NSObjectProtocol?
    private var lastScreenCount: Int = NSScreen.screens.count

    public init(vaultUUID: UUID? = nil) {
        if let vaultUUID {
            self.vaultUUID = vaultUUID
        } else {
            // Deterministic fallback UUID stored in UserDefaults if Keychain vault metadata not yet created.
            let key = "protsapp.vault.uuid"
            if let existing = UserDefaults.standard.string(forKey: key), let parsed = UUID(uuidString: existing) {
                self.vaultUUID = parsed
            } else {
                let fresh = UUID()
                UserDefaults.standard.set(fresh.uuidString, forKey: key)
                self.vaultUUID = fresh
            }
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let count = NSScreen.screens.count
                if count > self.lastScreenCount && self.activeMode == .encryptedVault {
                    self.onScreenMirroringDetectedInVault?()
                }
                self.lastScreenCount = count
            }
        }
    }

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
    }

    /// Returns the cached `WKWebsiteDataStore` for the requested mode without allocating duplicates.
    public func dataStore(for mode: ProtsAppSessionMode) -> WKWebsiteDataStore {
        switch mode {
        case .standard:
            return standardStore
        case .ephemeral:
            if let existing = ephemeralStore {
                return existing
            }
            let created = WKWebsiteDataStore.nonPersistent()
            ephemeralStore = created
            return created
        case .encryptedVault:
            if let existing = vaultStore {
                return existing
            }
            let created = WKWebsiteDataStore(forIdentifier: vaultUUID)
            vaultStore = created
            return created
        }
    }

    /// Transitions to a new session mode, releasing the ephemeral RAM store when leaving Ephemeral mode.
    public func switchToMode(_ mode: ProtsAppSessionMode) {
        if activeMode == .ephemeral && mode != .ephemeral {
            ephemeralStore = nil
        }
        activeMode = mode
    }

    /// Applies `window.sharingType = .none` in isolated modes (Ephemeral / Vault) and `.readOnly` in Standard.
    public func applyWindowSharingProtection(to window: NSWindow?) {
        window?.sharingType = activeMode.isIsolated ? .none : .readOnly
    }

    /// One-keystroke Panic Wipe (`Cmd + Shift + W`): destroys ephemeral RAM store, sweeps temp media,
    /// and resets to Standard mode.
    public func panicWipe() {
        ephemeralStore = nil
        activeMode = .standard
        _ = StorageGarbageCollector.sweepTempMediaDirectory(olderThan: 0)
    }

    /// Releases cached Vault store and removes persistent Vault data from WebKit with retry backoff.
    public func purgeVaultDataStore() {
        let targetID = vaultUUID
        vaultStore = nil
        if activeMode == .encryptedVault {
            activeMode = .standard
        }
        Task { @MainActor in
            for attempt in 0..<3 {
                do {
                    try await WKWebsiteDataStore.remove(forIdentifier: targetID)
                    break
                } catch {
                    if attempt < 2 {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                    }
                }
            }
        }
    }
}
