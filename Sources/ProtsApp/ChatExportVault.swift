import CryptoKit
import Foundation

public enum ChatExportFormat: String, CaseIterable, Equatable, Sendable {
    case markdown = "md"
    case html = "html"
    case protsVault = "protsvault"

    public var displayName: String {
        switch self {
        case .markdown: return "Markdown (.md)"
        case .html: return "Offline HTML (.html)"
        case .protsVault: return "Encrypted Vault (.protsvault)"
        }
    }
}

public struct ExportedChatMessage: Codable, Equatable, Sendable {
    public let sender: String
    public let text: String
    public let timestamp: String

    public init(sender: String, text: String, timestamp: String) {
        self.sender = sender
        self.text = text
        self.timestamp = timestamp
    }
}

public enum ChatExportError: Error, Equatable {
    case emptyPassphrase
    case invalidArchiveFormat
    case decryptionFailed
    case vaultLocked
}

/// Offline chat exporter supporting Markdown, standalone HTML, and AES-GCM + HKDF encrypted `.protsvault` archives.
public enum ChatExportVault {
    private static let magicHeader = Data("PROTSV1".utf8)
    private static let saltByteCount = 16

    public static func formatMarkdown(chatTitle: String, messages: [ExportedChatMessage]) -> String {
        var lines: [String] = ["# \(chatTitle)", ""]
        for msg in messages {
            lines.append("- **\(msg.sender)** _(\(msg.timestamp))_: \(msg.text)")
        }
        return lines.joined(separator: "\n")
    }

    public static func formatHTML(chatTitle: String, messages: [ExportedChatMessage]) -> String {
        let escapedTitle = escapeHTML(chatTitle)
        let rows = messages.map { msg in
            "<div class=\"msg\"><strong>\(escapeHTML(msg.sender))</strong> <small>\(escapeHTML(msg.timestamp))</small><p>\(escapeHTML(msg.text))</p></div>"
        }.joined(separator: "\n")

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head><meta charset="utf-8"><title>\(escapedTitle)</title>
        <style>body{font-family:-apple-system,sans-serif;background:#111;color:#eee;padding:24px;max-width:760px;margin:auto}.msg{background:#1c1c22;padding:12px 16px;border-radius:10px;margin-bottom:10px}small{color:#999}</style>
        </head>
        <body><h1>\(escapedTitle)</h1>\(rows)</body>
        </html>
        """
    }

    /// Encrypts arbitrary UTF-8/JSON/HTML archive data using `HKDF<SHA256>` + `AES.GCM` with a random 16-byte salt.
    public static func encryptArchive(plaintext: Data, passphrase: String) throws -> Data {
        guard !passphrase.isEmpty else { throw ChatExportError.emptyPassphrase }
        var saltBytes = [UInt8](repeating: 0, count: saltByteCount)
        for i in 0..<saltByteCount {
            saltBytes[i] = UInt8.random(in: 0...255)
        }
        let salt = Data(saltBytes)
        let key = deriveKey(passphrase: passphrase, salt: salt)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else {
            throw ChatExportError.invalidArchiveFormat
        }
        var output = Data()
        output.append(magicHeader)
        output.append(salt)
        output.append(combined)
        return output
    }

    /// Decrypts a `.protsvault` archive created by `encryptArchive`.
    public static func decryptArchive(archiveData: Data, passphrase: String) throws -> Data {
        guard !passphrase.isEmpty else { throw ChatExportError.emptyPassphrase }
        let minLength = magicHeader.count + saltByteCount + 28
        guard archiveData.count >= minLength,
              archiveData.prefix(magicHeader.count) == magicHeader else {
            throw ChatExportError.invalidArchiveFormat
        }

        let saltStart = magicHeader.count
        let saltEnd = saltStart + saltByteCount
        let salt = archiveData[saltStart..<saltEnd]
        let ciphertext = archiveData[saltEnd...]

        let key = deriveKey(passphrase: passphrase, salt: Data(salt))
        do {
            let box = try AES.GCM.SealedBox(combined: Data(ciphertext))
            return try AES.GCM.open(box, using: key)
        } catch {
            throw ChatExportError.decryptionFailed
        }
    }

    private static func deriveKey(passphrase: String, salt: Data) -> SymmetricKey {
        let inputKey = SymmetricKey(data: Data(passphrase.utf8))
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: inputKey,
            salt: salt,
            info: Data("com.protsapp.vault.export.v1".utf8),
            outputByteCount: 32
        )
    }

    private static func escapeHTML(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
