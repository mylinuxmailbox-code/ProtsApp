import Foundation
#if canImport(AppIntents)
import AppIntents
#endif

/// Validation errors for ProtsApp Shortcuts & Focus automation.
public enum ProtsAppIntentError: Error, Equatable, LocalizedError {
    case vaultLocked
    case ephemeralRestricted
    case invalidParameter(String)
    case confirmationRequired
    case featureUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .vaultLocked:
            return "Action blocked: ProtsApp Encrypted Vault is currently locked."
        case .ephemeralRestricted:
            return "Action blocked: Persistent automation is disabled in Ephemeral RAM-Only mode."
        case .invalidParameter(let detail):
            return "Invalid parameter: \(detail)"
        case .confirmationRequired:
            return "Panic Wipe requires explicit confirmation."
        case .featureUnavailable(let reason):
            return reason
        }
    }
}

/// Shared, testable validation and execution bridge for AppIntents & Focus Filters.
/// Ensures external Shortcuts never read locked Vault data or persist Ephemeral state.
@MainActor
public final class ProtsAppIntentBridge {
    public static let shared = ProtsAppIntentBridge()

    public weak var coordinator: WebKitCoordinator?

    public init() {}

    public func executeSwitchMode(_ target: ProtsAppSessionMode) throws {
        coordinator?.switchSessionMode(target)
    }

    public func executeLock() {
        coordinator?.privacyManager.lock()
    }

    public func executePanicWipe(confirmed: Bool) throws {
        guard confirmed else {
            throw ProtsAppIntentError.confirmationRequired
        }
        coordinator?.panicWipe()
    }

    public func executeScheduleMessage(
        chatQuery: String,
        body: String,
        delayMinutes: Int,
        isVaultLocked: Bool,
        activeMode: ProtsAppSessionMode
    ) throws -> ScheduledMessage? {
        guard !isVaultLocked else {
            throw ProtsAppIntentError.vaultLocked
        }
        guard activeMode != .ephemeral else {
            throw ProtsAppIntentError.ephemeralRestricted
        }
        let cleanChat = chatQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanChat.isEmpty else {
            throw ProtsAppIntentError.invalidParameter("Chat name cannot be empty.")
        }
        guard !cleanBody.isEmpty else {
            throw ProtsAppIntentError.invalidParameter("Message body cannot be empty.")
        }
        guard (1...10_080).contains(delayMinutes) else {
            throw ProtsAppIntentError.invalidParameter("Delay must be between 1 and 10080 minutes.")
        }

        let targetDate = Date().addingTimeInterval(TimeInterval(delayMinutes * 60))
        return coordinator?.messageScheduler.scheduleMessage(
            chatQuery: cleanChat,
            body: cleanBody,
            at: targetDate,
            mode: activeMode
        )
    }

    public func executeSummarizeActiveChat(isVaultLocked: Bool) throws {
        guard !isVaultLocked else {
            throw ProtsAppIntentError.vaultLocked
        }
        coordinator?.summarizeCurrentChat()
    }
}

#if canImport(AppIntents)
@available(macOS 14.0, *)
public struct SwitchProtsAppModeIntent: AppIntent {
    public static var title: LocalizedStringResource = "Switch ProtsApp Mode"
    public static var openAppWhenRun: Bool = true

    @Parameter(title: "Mode (standard, ephemeral, encryptedVault)")
    public var modeRawValue: String

    public init() {
        self.modeRawValue = ProtsAppSessionMode.standard.rawValue
    }

    public init(modeRawValue: String) {
        self.modeRawValue = modeRawValue
    }

    public func perform() async throws -> some IntentResult {
        guard let mode = ProtsAppSessionMode(rawValue: modeRawValue) else {
            throw ProtsAppIntentError.invalidParameter("Unsupported mode '\(modeRawValue)'.")
        }
        try await MainActor.run {
            try ProtsAppIntentBridge.shared.executeSwitchMode(mode)
        }
        return .result()
    }
}

@available(macOS 14.0, *)
public struct LockProtsAppIntent: AppIntent {
    public static var title: LocalizedStringResource = "Lock ProtsApp"
    public static var openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        await MainActor.run {
            ProtsAppIntentBridge.shared.executeLock()
        }
        return .result()
    }
}

@available(macOS 14.0, *)
public struct PanicWipeProtsAppIntent: AppIntent {
    public static var title: LocalizedStringResource = "Panic Wipe ProtsApp"
    public static var openAppWhenRun: Bool = false

    @Parameter(title: "Confirm Wipe", default: false)
    public var confirmed: Bool

    public init() {
        self.confirmed = false
    }

    public func perform() async throws -> some IntentResult {
        try await MainActor.run {
            try ProtsAppIntentBridge.shared.executePanicWipe(confirmed: confirmed)
        }
        return .result()
    }
}

@available(macOS 14.0, *)
public struct ScheduleWhatsAppMessageIntent: AppIntent {
    public static var title: LocalizedStringResource = "Schedule WhatsApp Message"
    public static var openAppWhenRun: Bool = false

    @Parameter(title: "Chat Name")
    public var chatQuery: String

    @Parameter(title: "Message")
    public var messageBody: String

    @Parameter(title: "Delay Minutes", default: 15)
    public var delayMinutes: Int

    public init() {
        self.chatQuery = ""
        self.messageBody = ""
        self.delayMinutes = 15
    }

    public func perform() async throws -> some IntentResult {
        try await MainActor.run {
            let bridge = ProtsAppIntentBridge.shared
            let isLocked = bridge.coordinator?.privacyManager.isLocked ?? false
            let mode = bridge.coordinator?.switchManager.activeMode ?? .standard
            _ = try bridge.executeScheduleMessage(
                chatQuery: chatQuery,
                body: messageBody,
                delayMinutes: delayMinutes,
                isVaultLocked: isLocked,
                activeMode: mode
            )
        }
        return .result()
    }
}

@available(macOS 14.0, *)
public struct SummarizeActiveChatIntent: AppIntent {
    public static var title: LocalizedStringResource = "Summarize Active WhatsApp Chat"
    public static var openAppWhenRun: Bool = true

    public init() {}

    public func perform() async throws -> some IntentResult {
        try await MainActor.run {
            let isLocked = ProtsAppIntentBridge.shared.coordinator?.privacyManager.isLocked ?? false
            try ProtsAppIntentBridge.shared.executeSummarizeActiveChat(isVaultLocked: isLocked)
        }
        return .result()
    }
}
#endif
