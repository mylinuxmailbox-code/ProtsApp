import AppKit
import Foundation
import UserNotifications
import WebKit

/// Validated notification payload forwarded from WhatsApp Web.
public struct NotificationPayload: Equatable, Sendable {
    public let title: String
    public let body: String
    public let tag: String?
    public let iconURL: String?

    public init(title: String, body: String, tag: String? = nil, iconURL: String? = nil) {
        self.title = title
        self.body = body
        self.tag = tag
        self.iconURL = iconURL
    }

    /// Parses and validates a dictionary payload from `WKScriptMessage.body`.
    public static func parse(from rawBody: Any) -> NotificationPayload? {
        guard let dict = rawBody as? [String: Any] else { return nil }

        let rawTitle = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawBodyText = (dict["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // Require at least a title or body.
        guard !rawTitle.isEmpty || !rawBodyText.isEmpty else { return nil }

        let title = rawTitle.isEmpty ? "WhatsApp" : rawTitle
        let rawTag = (dict["tag"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let tag = (rawTag?.isEmpty == false) ? rawTag : nil

        let rawIcon = (dict["icon"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let iconURL = (rawIcon?.isEmpty == false) ? rawIcon : nil

        return NotificationPayload(title: title, body: rawBodyText, tag: tag, iconURL: iconURL)
    }
}

/// Pure, testable deduplicator and identifier resolver for notifications.
public struct NotificationDeduplicator: Sendable {
    private var recentHashes: [String: Date] = [:]
    private let deduplicationWindow: TimeInterval

    public init(deduplicationWindow: TimeInterval = 5.0) {
        self.deduplicationWindow = deduplicationWindow
    }

    /// Returns `true` if the notification should be delivered, or `false` if it is a recent duplicate.
    public mutating func shouldDeliver(_ payload: NotificationPayload, now: Date = Date()) -> Bool {
        // Prune expired entries
        recentHashes = recentHashes.filter { now.timeIntervalSince($0.value) < deduplicationWindow }

        let key = "\(payload.tag ?? "")|\(payload.title)|\(payload.body)"
        if let previous = recentHashes[key], now.timeIntervalSince(previous) < deduplicationWindow {
            return false
        }
        recentHashes[key] = now
        return true
    }

    /// Produces a deterministic identifier when a tag is present so macOS replaces prior tagged notifications.
    public static func requestIdentifier(for payload: NotificationPayload) -> String {
        if let tag = payload.tag, !tag.isEmpty {
            return "protsapp.tag.\(tag)"
        }
        return "protsapp.msg.\(UUID().uuidString)"
    }
}

/// Manages native macOS notifications via UNUserNotificationCenter.
@MainActor
public final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    public static let messageHandlerName = "notificationHandler"
    public nonisolated static let messageCategoryIdentifier = "PROTSAPP_MESSAGE_CATEGORY"
    public nonisolated static let quickReplyActionIdentifier = "QUICK_REPLY_ACTION"
    public nonisolated static let markReadActionIdentifier = "MARK_READ_ACTION"

    public var onNotificationClicked: (() -> Void)?
    public var onQuickReplySubmitted: ((String, String) -> Void)?
    public var isQuickReplyAllowedProvider: (() -> Bool)?
    private(set) public var authorizationStatus: UNAuthorizationStatus = .notDetermined
    private var deduplicator = NotificationDeduplicator()
    private let isBundledApp: Bool

    public override init() {
        self.isBundledApp = Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
        super.init()
        if isBundledApp {
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            center.setNotificationCategories([Self.makeMessageNotificationCategory()])
        }
    }

    public nonisolated static func makeMessageNotificationCategory() -> UNNotificationCategory {
        let replyAction = UNTextInputNotificationAction(
            identifier: quickReplyActionIdentifier,
            title: "Reply",
            options: [],
            textInputButtonTitle: "Send",
            textInputPlaceholder: "Message..."
        )
        let markReadAction = UNNotificationAction(
            identifier: markReadActionIdentifier,
            title: "Mark as Read",
            options: []
        )
        return UNNotificationCategory(
            identifier: messageCategoryIdentifier,
            actions: [replyAction, markReadAction],
            intentIdentifiers: [],
            options: []
        )
    }

    /// Pure privacy check for inline Quick Reply: blocked when locked or in Ephemeral mode.
    public nonisolated static func canUseQuickReply(
        isVaultLocked: Bool,
        sessionMode: ProtsAppSessionMode
    ) -> Bool {
        !isVaultLocked && sessionMode != .ephemeral
    }

    /// Requests notification authorization if running inside an `.app` bundle.
    public func requestAuthorizationIfNeeded() {
        guard isBundledApp else { return }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            self.authorizationStatus = settings.authorizationStatus
            if settings.authorizationStatus == .notDetermined {
                do {
                    let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
                    self.authorizationStatus = granted ? .authorized : .denied
                } catch {
                    self.authorizationStatus = .denied
                }
            }
        }
    }

    /// Handles a web notification payload from `window.webkit.messageHandlers.notificationHandler`.
    /// Masks message preview text when `maskPreview` is true (Ephemeral / Encrypted Vault mode).
    public func handleWebNotification(
        _ payload: NotificationPayload,
        isAppActiveAndFocused: Bool,
        maskPreview: Bool = false
    ) {
        // Suppress native notifications when ProtsApp is active and its main window is focused.
        guard !isAppActiveAndFocused else { return }
        guard deduplicator.shouldDeliver(payload) else { return }
        guard isBundledApp else { return }
        guard authorizationStatus != .denied else { return }

        let content = UNMutableNotificationContent()
        content.title = maskPreview ? "ProtsApp" : payload.title
        content.body = maskPreview ? "New encrypted message" : payload.body
        content.sound = .default
        if !maskPreview {
            content.categoryIdentifier = Self.messageCategoryIdentifier
            content.userInfo = ["chatTitle": payload.title]
        }

        if let tag = payload.tag {
            content.threadIdentifier = tag
        }

        let identifier = NotificationDeduplicator.requestIdentifier(for: payload)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)

        UNUserNotificationCenter.current().add(request) { _ in
            // Errors (e.g., user revoked permission) are handled gracefully without crashing.
        }
    }

    /// Pure helper returning the display title/body after applying Vault/Ephemeral preview masking.
    public nonisolated static func maskedContent(
        for payload: NotificationPayload,
        maskPreview: Bool
    ) -> (title: String, body: String) {
        if maskPreview {
            return ("ProtsApp", "New encrypted message")
        }
        return (payload.title, payload.body)
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        Task { @MainActor in
            let isFocused = NSApp?.isActive == true && (NSApp?.keyWindow?.isVisible == true)
            if isFocused {
                completionHandler([])
            } else {
                completionHandler([.banner, .sound, .list])
            }
        }
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actionID = response.actionIdentifier
        let userText = (response as? UNTextInputNotificationResponse)?.userText
        let chatTitle = response.notification.request.content.userInfo["chatTitle"] as? String

        Task { @MainActor [weak self] in
            guard let self else {
                completionHandler()
                return
            }
            if actionID == Self.quickReplyActionIdentifier,
               let text = userText?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty,
               let chat = chatTitle,
               self.isQuickReplyAllowedProvider?() == true {
                self.onQuickReplySubmitted?(chat, text)
            } else {
                self.onNotificationClicked?()
            }
            completionHandler()
        }
    }

    /// JavaScript bridge forwarding `window.Notification` calls to `notificationHandler` without recursion.
    public static func makeNotificationBridgeUserScript() -> WKUserScript {
        let source = """
        (function() {
            'use strict';
            if (window.__protsAppNotificationBridgeInstalled) { return; }
            window.__protsAppNotificationBridgeInstalled = true;

            const NativeNotification = window.Notification;

            function ProtsAppNotification(title, options) {
                const opts = options || {};
                this.title = String(title || '');
                this.body = String(opts.body || '');
                this.tag = opts.tag ? String(opts.tag) : '';
                this.icon = opts.icon ? String(opts.icon) : '';
                this.onclick = null;
                this.onclose = null;
                this.onerror = null;
                this.onshow = null;

                try {
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(messageHandlerName)) {
                        window.webkit.messageHandlers.\(messageHandlerName).postMessage({
                            title: this.title,
                            body: this.body,
                            tag: this.tag,
                            icon: this.icon
                        });
                    }
                } catch (_) {}
            }

            ProtsAppNotification.prototype.close = function() {
                if (typeof this.onclose === 'function') {
                    try { this.onclose(); } catch (_) {}
                }
            };

            Object.defineProperty(ProtsAppNotification, 'permission', {
                get: function() { return 'granted'; },
                configurable: true
            });

            ProtsAppNotification.requestPermission = function(callback) {
                const result = 'granted';
                if (typeof callback === 'function') {
                    try { callback(result); } catch (_) {}
                }
                return Promise.resolve(result);
            };

            ProtsAppNotification.maxActions = NativeNotification && NativeNotification.maxActions ? NativeNotification.maxActions : 0;

            window.Notification = ProtsAppNotification;
        })();
        """

        return WKUserScript(
            source: source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
    }
}
