import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Slash-command text expansion snippet.
public struct SlashSnippet: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var command: String
    public var expansion: String
    public var isEnabled: Bool

    public init(id: String = UUID().uuidString, command: String, expansion: String, isEnabled: Bool = true) {
        self.id = id
        self.command = command
        self.expansion = expansion
        self.isEnabled = isEnabled
    }
}

/// Manages slash-command snippets (backed by SQLite WAL, RAM-only in Ephemeral mode)
/// and drag-and-drop media compression validation (Metal/ImageIO for images, AVFoundation for video).
@MainActor
public final class SnippetAndDropManager: ObservableObject {
    public nonisolated static let defaultSnippets: [SlashSnippet] = [
        SlashSnippet(id: "default-shrug", command: "/shrug", expansion: "¯\\_(ツ)_/¯"),
        SlashSnippet(id: "default-check", command: "/check", expansion: "✅"),
        SlashSnippet(id: "default-brb", command: "/brb", expansion: "Be right back!")
    ]

    @Published private(set) public var snippets: [SlashSnippet]
    @Published private(set) public var expansionCount: Int = 0
    @Published public var stripMetadataOnDrop: Bool = true

    private let storageStore: StorageStore?

    public init(storageStore: StorageStore? = nil) {
        self.storageStore = storageStore
        self.snippets = Self.defaultSnippets
    }

    /// Safely matches a slash command without ever interfering with `@mentions`, emojis, or mid-sentence text.
    public nonisolated static func matchSlashCommand(in text: String, snippets: [SlashSnippet]) -> SlashSnippet? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/"), !trimmed.hasPrefix("@"), !trimmed.contains(" ") else {
            return nil
        }
        let lower = trimmed.lowercased()
        return snippets.first { $0.isEnabled && $0.command.lowercased() == lower }
    }

    public func upsertSnippet(command: String, expansion: String, isEnabled: Bool = true, mode: ProtsAppSessionMode) -> SlashSnippet? {
        let cleanCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanExp = expansion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanCmd.hasPrefix("/"), cleanCmd.count > 1, !cleanExp.isEmpty else { return nil }

        if let idx = snippets.firstIndex(where: { $0.command.lowercased() == cleanCmd.lowercased() }) {
            snippets[idx].expansion = cleanExp
            snippets[idx].isEnabled = isEnabled
            let updated = snippets[idx]
            if mode.isPersistent, let storageStore {
                Task(priority: .utility) { await storageStore.saveSnippet(updated) }
            }
            return updated
        }

        let created = SlashSnippet(command: cleanCmd, expansion: cleanExp, isEnabled: isEnabled)
        snippets.append(created)
        if mode.isPersistent, let storageStore {
            Task(priority: .utility) { await storageStore.saveSnippet(created) }
        }
        return created
    }

    public func deleteSnippet(id: String, mode: ProtsAppSessionMode) {
        snippets.removeAll { $0.id == id }
        if mode.isPersistent, let storageStore {
            Task(priority: .utility) { await storageStore.deleteSnippet(id: id) }
        }
    }

    public func resetToDefaults() {
        snippets = Self.defaultSnippets
    }

    public func recordExpansion() {
        expansionCount += 1
    }

    /// Validates a processed file before handing it to WebKit (exists, readable, non-zero size).
    public nonisolated static func validateProcessedFile(at url: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path),
              fm.isReadableFile(atPath: url.path),
              let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              size.int64Value > 0 else {
            return false
        }
        return true
    }

    /// Compresses dropped images via MetalAccelerator (preserving originals) and passes through non-images safely.
    public func processDroppedFiles(
        urls: [URL],
        compressAndStrip: Bool,
        metalAccelerator: MetalAccelerator
    ) async -> [URL] {
        guard compressAndStrip else {
            return urls.filter { Self.validateProcessedFile(at: $0) }
        }

        let processed = await metalAccelerator.preprocessAttachments(urls: urls)
        return zip(urls, processed).compactMap { original, candidate in
            if Self.validateProcessedFile(at: candidate) {
                return candidate
            }
            return Self.validateProcessedFile(at: original) ? original : nil
        }
    }
}
