import AppKit
import ApplicationServices
import Foundation

/// Configurable global Quick-Peek summon hotkey.
public enum QuickPeekHotkey: String, Codable, CaseIterable, Equatable, Sendable {
    case optionSpace
    case cmdShiftSpace

    public var displayName: String {
        switch self {
        case .optionSpace: return "Option + Space"
        case .cmdShiftSpace: return "Cmd + Shift + Space"
        }
    }
}

/// Global & local hotkey monitor to summon or hide ProtsApp instantly from anywhere on macOS.
@MainActor
public final class QuickPeekDrawer: ObservableObject {
    public nonisolated static let spaceKeyCode: UInt16 = 49

    @Published public var hotkey: QuickPeekHotkey = .optionSpace
    @Published public var isEnabled: Bool = true
    @Published private(set) public var hasAccessibilityPermission: Bool = false

    public var onSummonRequested: (() -> Void)?

    private var globalMonitor: Any?
    private var localMonitor: Any?

    public init() {
        self.hasAccessibilityPermission = AXIsProcessTrusted()
    }

    deinit {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    }

    /// Pure, testable hotkey matcher.
    public nonisolated static func matchesHotkey(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        hotkey: QuickPeekHotkey
    ) -> Bool {
        guard keyCode == spaceKeyCode else { return false }
        let clean = modifiers.intersection(.deviceIndependentFlagsMask)
        switch hotkey {
        case .optionSpace:
            return clean == .option
        case .cmdShiftSpace:
            return clean == [.command, .shift]
        }
    }

    /// Pure guard determining whether Quick-Peek should reveal messages directly or show the Touch ID lock screen.
    public nonisolated static func shouldPresentLockScreenOnSummon(isVaultLocked: Bool) -> Bool {
        isVaultLocked
    }

    public func installMonitors() {
        hasAccessibilityPermission = AXIsProcessTrusted()
        removeMonitors()

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isEnabled else { return event }
            if Self.matchesHotkey(keyCode: event.keyCode, modifiers: event.modifierFlags, hotkey: self.hotkey) {
                self.onSummonRequested?()
                return nil
            }
            return event
        }

        if hasAccessibilityPermission {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                Task { @MainActor [weak self] in
                    guard let self, self.isEnabled else { return }
                    if Self.matchesHotkey(keyCode: event.keyCode, modifiers: event.modifierFlags, hotkey: self.hotkey) {
                        self.onSummonRequested?()
                    }
                }
            }
        }
    }

    public func removeMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }
}
