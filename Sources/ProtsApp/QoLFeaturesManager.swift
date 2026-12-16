import AppKit
import Foundation
import WebKit

/// Manages power-user Quality-of-Life (QoL) features for ProtsApp:
/// - Quick Chat Switcher Palette (`Cmd + K`)
/// - Direct chat switching (`Cmd + 1..9`)
/// - Always-on-Top Floating Window (`Cmd + Shift + P`)
/// - Stealth / Ghost Mode toggles (off by default)
/// - Picture-in-Picture (PiP) video call detachment
@MainActor
public final class QoLFeaturesManager: ObservableObject {
    @Published public var isAlwaysOnTop: Bool = false
    @Published public var isQuickSwitcherPresented: Bool = false
    @Published public var quickSwitcherQuery: String = ""
    @Published public var stealthBlockReadReceipts: Bool = false
    @Published public var stealthBlockTypingIndicator: Bool = false

    public init() {}

    /// Applies the floating window level (`.floating` vs `.normal`) with `.fullScreenAuxiliary` support.
    public func toggleAlwaysOnTop(on window: NSWindow?) {
        isAlwaysOnTop.toggle()
        applyWindowLevel(to: window)
    }

    public func setAlwaysOnTop(_ enabled: Bool, on window: NSWindow?) {
        isAlwaysOnTop = enabled
        applyWindowLevel(to: window)
    }

    private func applyWindowLevel(to window: NSWindow?) {
        window?.level = isAlwaysOnTop ? .floating : .normal
        if isAlwaysOnTop {
            window?.collectionBehavior.insert(.fullScreenAuxiliary)
        }
    }

    /// Generates a safe JS snippet to toggle WhatsApp Web's "Unread" chat filter pill (`Cmd + U`).
    public nonisolated static func unreadFilterToggleScript() -> String {
        """
        (function() {
            const buttons = Array.from(document.querySelectorAll('#side button, [role="tab"]'));
            const unreadBtn = buttons.find(function(b) {
                const txt = (b.textContent || b.getAttribute('aria-label') || '').trim().toLowerCase();
                return txt === 'unread' || txt.includes('unread');
            });
            if (unreadBtn) { unreadBtn.click(); }
        })();
        """
    }

    /// Generates a safe JS snippet to select conversation `index` (1-based, 1...9) in WhatsApp's chat list.
    public nonisolated static func chatSwitchScript(index: Int) -> String? {
        guard (1...9).contains(index) else { return nil }
        let zeroBased = index - 1
        return """
        (function() {
            const rows = document.querySelectorAll('#pane-side [role="listitem"]');
            if (rows && rows[\(zeroBased)]) {
                const target = rows[\(zeroBased)].querySelector('[role="row"], [tabindex]') || rows[\(zeroBased)];
                target.click();
            }
        })();
        """
    }

    /// Generates a safe JS snippet that focuses WhatsApp's search input and optionally enters a query.
    public nonisolated static func quickSearchScript(query: String) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let encodedQuery = jsonEncodedString(trimmed)
        return """
        (function() {
            const query = \(encodedQuery);
            const searchBox = document.querySelector('#side [contenteditable="true"], [data-testid="chat-list-search"]');
            if (!searchBox) { return; }
            searchBox.focus();
            if (query) {
                document.execCommand('selectAll', false, null);
                document.execCommand('insertText', false, query);
            }
        })();
        """
    }

    /// Generates a JS snippet to pop an active WhatsApp `<video>` element into native macOS Picture-in-Picture.
    public nonisolated static func pictureInPictureScript() -> String {
        """
        (function() {
            const videos = Array.from(document.querySelectorAll('video'));
            const active = videos.find(function(v) { return !v.paused && v.readyState >= 2; }) || videos[0];
            if (active && typeof active.requestPictureInPicture === 'function') {
                active.requestPictureInPicture().catch(function() {});
            }
        })();
        """
    }

    /// Installs toggleable Stealth Mode configuration in the page world (disabled by default).
    public static func makeStealthUserScript() -> WKUserScript {
        let source = """
        (function() {
            'use strict';
            window.__protsAppStealth = {
                blockReadReceipts: false,
                blockTypingIndicator: false
            };
        })();
        """
        return WKUserScript(
            source: source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .page
        )
    }

    public nonisolated static func updateStealthScript(blockReadReceipts: Bool, blockTypingIndicator: Bool) -> String {
        """
        (function() {
            window.__protsAppStealth = {
                blockReadReceipts: \(blockReadReceipts ? "true" : "false"),
                blockTypingIndicator: \(blockTypingIndicator ? "true" : "false")
            };
        })();
        """
    }

    private nonisolated static func jsonEncodedString(_ string: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [string], options: []),
              let arrayString = String(data: data, encoding: .utf8),
              arrayString.count >= 2 else {
            return "\"\""
        }
        return String(arrayString.dropFirst().dropLast())
    }
}

/// Optional compact macOS Menu Bar status item showing unread count and quick-open/lock actions.
@MainActor
public final class MenuBarStatusController: NSObject {
    private var statusItem: NSStatusItem?
    private let onOpenWindow: () -> Void
    private let onLockApp: () -> Void

    public init(onOpenWindow: @escaping () -> Void, onLockApp: @escaping () -> Void) {
        self.onOpenWindow = onOpenWindow
        self.onLockApp = onLockApp
        super.init()
    }

    public func install() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "P"
        item.button?.toolTip = "ProtsApp"

        let menu = NSMenu()
        let openItem = NSMenuItem(title: "Open ProtsApp", action: #selector(handleOpen), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let lockItem = NSMenuItem(title: "Lock ProtsApp", action: #selector(handleLock), keyEquivalent: "l")
        lockItem.target = self
        menu.addItem(lockItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit ProtsApp", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)

        item.menu = menu
        statusItem = item
    }

    public func updateUnreadCount(_ count: Int) {
        guard let button = statusItem?.button else { return }
        button.title = count > 0 ? "P (\(count))" : "P"
    }

    @objc private func handleOpen() {
        onOpenWindow()
    }

    @objc private func handleLock() {
        onLockApp()
    }
}
