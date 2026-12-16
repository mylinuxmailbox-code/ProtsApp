import AppKit
import Foundation

/// Native AppKit application delegate managing launch pre-warming, activation policy,
/// Amethyst crystal window controls, Dock reopen behavior, and notification click restoration.
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    public let coordinator = WebKitCoordinator()
    private weak var primaryWindow: NSWindow?
    private weak var amethystControls: AmethystWindowControlsView?
    private var menuBarStatus: MenuBarStatusController?

    public func registerPrimaryWindow(_ window: NSWindow) {
        primaryWindow = window
        window.isReleasedWhenClosed = false
        let controls = AmethystWindowControls.install(on: window)
        controls.updateSessionMode(coordinator.switchManager.activeMode)
        amethystControls = controls
        coordinator.switchManager.applyWindowSharingProtection(to: window)
        coordinator.resourceLifecycleManager.attachWindow(window)

        coordinator.onSessionModeChanged = { [weak self] mode in
            self?.amethystControls?.updateSessionMode(mode)
            self?.coordinator.switchManager.applyWindowSharingProtection(to: self?.primaryWindow)
        }
        coordinator.switchManager.onScreenMirroringDetectedInVault = { [weak self] in
            self?.coordinator.privacyManager.lock()
        }
    }

    public func toggleAlwaysOnTop() {
        coordinator.qolManager.toggleAlwaysOnTop(on: primaryWindow ?? NSApp.keyWindow)
    }

    /// Launch pre-warming: begin DNS/TLS handshake to https://web.whatsapp.com/ before window animation finishes.
    public func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        coordinator.loadInitialURLIfNeeded()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        coordinator.notificationManager.onNotificationClicked = { [weak self] in
            self?.activateAndRestoreMainWindow()
        }
        coordinator.notificationManager.requestAuthorizationIfNeeded()

        let status = MenuBarStatusController(
            onOpenWindow: { [weak self] in self?.activateAndRestoreMainWindow() },
            onLockApp: { [weak self] in self?.coordinator.privacyManager.lock() }
        )
        status.install()
        menuBarStatus = status
        coordinator.onUnreadCountChanged = { [weak status] count in
            status?.updateUnreadCount(count)
        }

        NSApp.activate(ignoringOtherApps: true)
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            activateAndRestoreMainWindow()
        } else {
            NSApp.activate(ignoringOtherApps: true)
            primaryWindow?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        coordinator.teardown()
    }

    public func activateAndRestoreMainWindow() {
        NSApp.activate(ignoringOtherApps: true)

        if let window = primaryWindow ?? NSApp.windows.first(where: { $0.canBecomeMain }) {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            coordinator.focusWebView()
        }
    }
}
