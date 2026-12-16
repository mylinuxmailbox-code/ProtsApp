import AppKit
import CryptoKit
import Foundation

/// Local-only private contact CRM note & VIP priority record.
public struct ContactCRMRecord: Codable, Equatable, Sendable {
    public let contactKey: String
    public var notes: String
    public var tags: String
    public var isVIP: Bool
    public var vipSoundName: String?
    public var updatedAt: Date

    public init(
        contactKey: String,
        notes: String = "",
        tags: String = "",
        isVIP: Bool = false,
        vipSoundName: String? = "Hero",
        updatedAt: Date = Date()
    ) {
        self.contactKey = contactKey
        self.notes = notes
        self.tags = tags
        self.isVIP = isVIP
        self.vipSoundName = vipSoundName
        self.updatedAt = updatedAt
    }
}

/// Manages VIP priority alerts and private per-contact markdown notes (`Cmd + Option + N`).
/// Persisted in SQLite WAL (`contact_crm`), SHA-256 keyed in Vault mode, RAM-only in Ephemeral mode.
@MainActor
public final class ContactCRMManager: ObservableObject {
    @Published private(set) public var records: [String: ContactCRMRecord] = [:]
    @Published public var isDrawerPresented: Bool = false
    @Published public var activeContactTitle: String = ""
    @Published public var draftNotes: String = ""
    @Published public var draftTags: String = ""
    @Published public var draftIsVIP: Bool = false

    private let storageStore: StorageStore?

    public init(storageStore: StorageStore? = nil) {
        self.storageStore = storageStore
    }

    public var vipCount: Int {
        records.values.filter(\.isVIP).count
    }

    public nonisolated static func key(forContact title: String, isVaultMode: Bool) -> String {
        let normalized = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard isVaultMode else { return normalized }
        let digest = SHA256.hash(data: Data(normalized.utf8))
        return "vault_" + digest.map { String(format: "%02x", $0) }.joined()
    }

    public func upsertRecord(
        forContact title: String,
        notes: String,
        tags: String,
        isVIP: Bool,
        vipSoundName: String? = "Hero",
        mode: ProtsAppSessionMode
    ) -> ContactCRMRecord {
        let contactKey = Self.key(forContact: title, isVaultMode: mode == .encryptedVault)
        let record = ContactCRMRecord(
            contactKey: contactKey,
            notes: notes,
            tags: tags,
            isVIP: isVIP,
            vipSoundName: vipSoundName,
            updatedAt: Date()
        )
        records[contactKey] = record

        if mode.isPersistent, let storageStore {
            Task(priority: .utility) {
                await storageStore.saveContactCRM(record)
            }
        }
        return record
    }

    public func record(forContact title: String, isVaultMode: Bool) -> ContactCRMRecord? {
        let contactKey = Self.key(forContact: title, isVaultMode: isVaultMode)
        return records[contactKey]
    }

    public func isVIP(contact title: String, isVaultMode: Bool) -> Bool {
        record(forContact: title, isVaultMode: isVaultMode)?.isVIP ?? false
    }

    public func purgeInMemoryRecords() {
        records.removeAll()
        draftNotes = ""
        draftTags = ""
        draftIsVIP = false
        isDrawerPresented = false
    }
}
