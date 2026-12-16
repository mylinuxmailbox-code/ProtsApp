import AppKit
import Foundation
import WebKit

/// Pure, testable parser for WhatsApp Web document titles such as "(3) WhatsApp".
public enum DockBadgeParser {
    /// Parses the unread count from a WhatsApp Web document title.
    /// - Returns: Non-negative unread count for valid WhatsApp titles, or `nil` for invalid/unrecognized titles.
    public static func parseUnreadCount(from title: String) -> Int? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Pattern: "(12) WhatsApp" or "(12) WhatsApp - ..."
        if trimmed.hasPrefix("(") {
            guard let closeIndex = trimmed.firstIndex(of: ")") else { return nil }
            let countStart = trimmed.index(after: trimmed.startIndex)
            let countSubstring = trimmed[countStart..<closeIndex]
            let remainder = trimmed[trimmed.index(after: closeIndex)...]
                .trimmingCharacters(in: .whitespaces)

            guard remainder.localizedCaseInsensitiveContains("WhatsApp") else {
                return nil
            }

            // Strictly digits only (rejects negative numbers, letters, etc.)
            guard !countSubstring.isEmpty,
                  countSubstring.allSatisfy(\.isASCII),
                  countSubstring.allSatisfy(\.isNumber),
                  let value = Int(countSubstring),
                  value >= 0 else {
                return nil
            }
            return value
        }

        // Plain "WhatsApp" title indicates zero unread messages.
        if trimmed.localizedCaseInsensitiveContains("WhatsApp") {
            return 0
        }

        return nil
    }
}

/// Manages the native macOS Dock tile unread badge on the MainActor.
@MainActor
public final class DockBadgeManager {
    public static let messageHandlerName = "badgeHandler"

    private(set) public var currentCount: Int = 0
    private var lastAppliedLabel: String?

    public init() {}

    /// Updates the Dock badge from a raw document title string.
    @discardableResult
    public func updateBadge(fromTitle title: String) -> Bool {
        guard let parsedCount = DockBadgeParser.parseUnreadCount(from: title) else {
            return false
        }
        return updateBadge(count: parsedCount)
    }

    /// Updates the Dock badge from a non-negative unread count, suppressing duplicate updates.
    @discardableResult
    public func updateBadge(count: Int) -> Bool {
        let sanitized = max(0, count)
        let newLabel: String? = sanitized > 0 ? "\(sanitized)" : nil

        if newLabel == lastAppliedLabel && sanitized == currentCount {
            return false
        }

        currentCount = sanitized
        lastAppliedLabel = newLabel

        if let app = NSApp {
            app.dockTile.badgeLabel = newLabel
            app.dockTile.display()
        }
        return true
    }

    public func clearBadge() {
        _ = updateBadge(count: 0)
    }

    /// WKUserScript that observes `<title>` changes via MutationObserver and posts them to `badgeHandler`.
    public static func makeObserverUserScript() -> WKUserScript {
        let source = """
        (function() {
            'use strict';
            let lastSentTitle = null;

            function postTitle() {
                const title = document.title || '';
                if (title === lastSentTitle) { return; }
                lastSentTitle = title;
                try {
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(messageHandlerName)) {
                        window.webkit.messageHandlers.\(messageHandlerName).postMessage({ title: title });
                    }
                } catch (_) {}
            }

            function attachTitleObserver() {
                const titleEl = document.querySelector('title');
                if (titleEl) {
                    const titleObserver = new MutationObserver(postTitle);
                    titleObserver.observe(titleEl, { childList: true, characterData: true, subtree: true });
                    postTitle();
                    return true;
                }
                return false;
            }

            if (!attachTitleObserver()) {
                const headObserver = new MutationObserver(function() {
                    if (attachTitleObserver()) {
                        headObserver.disconnect();
                    }
                });
                const root = document.head || document.documentElement || document;
                headObserver.observe(root, { childList: true, subtree: true });
            }

            document.addEventListener('DOMContentLoaded', postTitle, { once: true });
        })();
        """

        return WKUserScript(
            source: source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .defaultClient
        )
    }
}
