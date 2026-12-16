import Foundation
#if canImport(Translation)
import Translation
#endif

public struct TranslationResult: Equatable, Sendable {
    public let originalText: String
    public let translatedText: String?
    public let targetLanguageCode: String
    public let statusMessage: String
    public let isAvailable: Bool
}

/// On-device message & draft translation manager (`Cmd + Shift + L`).
/// Uses Apple's native `Translation` framework on macOS 15+; never sends chat text to cloud APIs.
@MainActor
public final class TranslationManager: ObservableObject {
    @Published public var targetLanguageCode: String = "en"
    @Published private(set) public var latestResult: TranslationResult?
    @Published public var isPopoverPresented: Bool = false

    public init() {}

    /// Normalizes a BCP-47 language code (e.g., "en_US" -> "en", "es-ES" -> "es").
    public nonisolated static func normalizeLanguageCode(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return "en" }
        let base = trimmed.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? "en"
        return base.isEmpty ? "en" : base
    }

    /// Reports whether Apple's native Translation framework is available on this OS.
    public nonisolated static func isFrameworkAvailable() -> Bool {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            return true
        }
        #endif
        return false
    }

    public func purgeInMemoryState() {
        latestResult = nil
        isPopoverPresented = false
    }

    /// Evaluates translation request with privacy & OS checks. Never calls external network APIs.
    public func prepareTranslation(
        text: String,
        isVaultLocked: Bool,
        isEphemeralMode: Bool,
        osMajorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    ) -> TranslationResult {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = Self.normalizeLanguageCode(targetLanguageCode)

        guard !isVaultLocked else {
            return TranslationResult(
                originalText: "",
                translatedText: nil,
                targetLanguageCode: target,
                statusMessage: "Translation is disabled while Encrypted Vault is locked.",
                isAvailable: false
            )
        }

        guard !cleaned.isEmpty else {
            return TranslationResult(
                originalText: "",
                translatedText: nil,
                targetLanguageCode: target,
                statusMessage: "Select a message or open a chat to translate.",
                isAvailable: false
            )
        }

        guard osMajorVersion >= 15 && Self.isFrameworkAvailable() else {
            return TranslationResult(
                originalText: cleaned,
                translatedText: nil,
                targetLanguageCode: target,
                statusMessage: "Offline translation requires macOS 15 or later with Apple Translation language packs downloaded.",
                isAvailable: false
            )
        }

        let result = TranslationResult(
            originalText: cleaned,
            translatedText: nil,
            targetLanguageCode: target,
            statusMessage: "Ready for on-device Apple Translation (\(target.uppercased())). Download the language pack in System Settings → General → Language & Region → Translation Languages if prompted.",
            isAvailable: true
        )

        if !isEphemeralMode {
            latestResult = result
        } else {
            latestResult = result
        }
        isPopoverPresented = true
        return result
    }

    /// Extracts selected text or the latest incoming message bubble from the active chat.
    public nonisolated static func extractTextForTranslationScript() -> String {
        """
        (function() {
            const sel = window.getSelection ? String(window.getSelection()).trim() : '';
            if (sel) { return sel; }
            const nodes = Array.from(document.querySelectorAll('#main .selectable-text.copyable-text span'));
            const last = nodes.length > 0 ? (nodes[nodes.length - 1].innerText || '').trim() : '';
            return last;
        })();
        """
    }
}
