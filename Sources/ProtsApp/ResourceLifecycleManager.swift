import AppKit
import Dispatch
import Foundation
import WebKit

/// Pure, testable state machine for reactive thermal, Low Power Mode, memory-pressure,
/// cache-pruning, and window-occlusion lifecycle transitions.
public struct ResourceLifecycleState: Equatable, Sendable {
    public var userSelectedProfile: PerformanceProfile
    public var effectiveProfile: PerformanceProfile
    public var thermalState: ProcessInfo.ThermalState
    public var isLowPowerModeEnabled: Bool
    public var isBackgroundThrottled: Bool
    public var memoryPressureEventCount: Int
    public var cachePruneEventCount: Int

    public init(
        userSelectedProfile: PerformanceProfile = .balanced,
        thermalState: ProcessInfo.ThermalState = .nominal,
        isLowPowerModeEnabled: Bool = false,
        isBackgroundThrottled: Bool = false,
        memoryPressureEventCount: Int = 0,
        cachePruneEventCount: Int = 0
    ) {
        self.userSelectedProfile = userSelectedProfile
        self.thermalState = thermalState
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.isBackgroundThrottled = isBackgroundThrottled
        self.memoryPressureEventCount = memoryPressureEventCount
        self.cachePruneEventCount = cachePruneEventCount
        self.effectiveProfile = Self.resolveEffectiveProfile(
            userSelected: userSelectedProfile,
            thermal: thermalState,
            lowPowerMode: isLowPowerModeEnabled
        )
    }

    public static func resolveEffectiveProfile(
        userSelected: PerformanceProfile,
        thermal: ProcessInfo.ThermalState,
        lowPowerMode: Bool = false
    ) -> PerformanceProfile {
        if lowPowerMode {
            return .aggressive
        }
        switch thermal {
        case .serious, .critical:
            return .aggressive
        case .nominal, .fair:
            return userSelected
        @unknown default:
            return userSelected
        }
    }

    public mutating func updateUserProfile(_ profile: PerformanceProfile) {
        userSelectedProfile = profile
        effectiveProfile = Self.resolveEffectiveProfile(
            userSelected: profile,
            thermal: thermalState,
            lowPowerMode: isLowPowerModeEnabled
        )
    }

    public mutating func updateThermalState(_ thermal: ProcessInfo.ThermalState) -> Bool {
        thermalState = thermal
        let next = Self.resolveEffectiveProfile(
            userSelected: userSelectedProfile,
            thermal: thermal,
            lowPowerMode: isLowPowerModeEnabled
        )
        let changed = next != effectiveProfile
        effectiveProfile = next
        return changed
    }

    public mutating func updateLowPowerMode(_ enabled: Bool) -> Bool {
        isLowPowerModeEnabled = enabled
        let next = Self.resolveEffectiveProfile(
            userSelected: userSelectedProfile,
            thermal: thermalState,
            lowPowerMode: enabled
        )
        let changed = next != effectiveProfile
        effectiveProfile = next
        return changed
    }

    public mutating func updateWindowVisibility(isVisibleAndUnoccluded: Bool) -> Bool {
        let shouldThrottle = !isVisibleAndUnoccluded
        guard shouldThrottle != isBackgroundThrottled else { return false }
        isBackgroundThrottled = shouldThrottle
        return true
    }

    public mutating func recordMemoryPressure() {
        memoryPressureEventCount += 1
    }

    public mutating func recordCachePrune() {
        cachePruneEventCount += 1
    }
}

/// Event-driven system resource manager with coalesced idle cache pruning.
/// Observes macOS memory pressure, thermal state, Low Power Mode, and window occlusion.
@MainActor
public final class ResourceLifecycleManager: ObservableObject {
    /// Disposable cache types safe to prune without ever touching login cookies, localStorage, or IndexedDB.
    public static let prunableCacheDataTypes: Set<String> = [
        WKWebsiteDataTypeDiskCache,
        WKWebsiteDataTypeMemoryCache,
        WKWebsiteDataTypeFetchCache,
        WKWebsiteDataTypeOfflineWebApplicationCache
    ]

    @Published private(set) public var state: ResourceLifecycleState

    public var onEffectiveProfileChanged: ((PerformanceProfile) -> Void)?
    public var onBackgroundThrottlingChanged: ((Bool) -> Void)?
    public var onMemoryPressureTrimRequested: (() -> Void)?
    public var onWindowWillClose: (() -> Void)?

    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var idlePruneTimer: DispatchSourceTimer?
    private var backgroundEnteredAt: Date?
    private var isInFullScreenTransition: Bool = false
    private var thermalObserver: NSObjectProtocol?
    private var powerModeObserver: NSObjectProtocol?
    private var windowObservers: [NSObjectProtocol] = []

    public init(initialProfile: PerformanceProfile = .balanced) {
        self.state = ResourceLifecycleState(
            userSelectedProfile: initialProfile,
            thermalState: ProcessInfo.processInfo.thermalState,
            isLowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
        setupMemoryPressureSource()
        setupThermalAndPowerObservers()
        setupCoalescedIdlePruneTimer()
    }

    deinit {
        memoryPressureSource?.cancel()
        idlePruneTimer?.cancel()
        if let thermalObserver {
            NotificationCenter.default.removeObserver(thermalObserver)
        }
        if let powerModeObserver {
            NotificationCenter.default.removeObserver(powerModeObserver)
        }
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func setUserSelectedProfile(_ profile: PerformanceProfile) {
        state.updateUserProfile(profile)
        onEffectiveProfileChanged?(state.effectiveProfile)
    }

    public func triggerManualMemoryTrim() {
        state.recordMemoryPressure()
        pruneDisposableWebKitCaches()
        onMemoryPressureTrimRequested?()
    }

    /// Prunes disposable disk/memory/fetch caches while strictly preserving cookies, localStorage, and IndexedDB.
    public func pruneDisposableWebKitCaches() {
        state.recordCachePrune()
        WKWebsiteDataStore.default().removeData(
            ofTypes: Self.prunableCacheDataTypes,
            modifiedSince: .distantPast,
            completionHandler: {}
        )
    }

    /// Attaches occlusion, miniaturization, and close observers to the primary NSWindow.
    public func attachWindow(_ window: NSWindow) {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers.removeAll()

        let center = NotificationCenter.default

        let occlusionObs = center.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: window,
            queue: .main
        ) { [weak self, weak window] _ in
            Task { @MainActor [weak self, weak window] in
                guard let self, let window else { return }
                // Never throttle during macOS fullscreen transitions (prevents video call cut / white screen).
                guard !self.isInFullScreenTransition else { return }
                let isFullScreen = window.styleMask.contains(.fullScreen)
                let visible = isFullScreen || (window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible))
                self.applyVisibility(visible)
            }
        }

        let willEnterFS = center.addObserver(
            forName: NSWindow.willEnterFullScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isInFullScreenTransition = true
                self?.applyVisibility(true)
            }
        }

        let didEnterFS = center.addObserver(
            forName: NSWindow.didEnterFullScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isInFullScreenTransition = false
                self?.applyVisibility(true)
            }
        }

        let willExitFS = center.addObserver(
            forName: NSWindow.willExitFullScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isInFullScreenTransition = true
                self?.applyVisibility(true)
            }
        }

        let didExitFS = center.addObserver(
            forName: NSWindow.didExitFullScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isInFullScreenTransition = false
                self?.applyVisibility(true)
            }
        }

        let miniObs = center.addObserver(
            forName: NSWindow.didMiniaturizeNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.applyVisibility(false)
            }
        }

        let deminiObs = center.addObserver(
            forName: NSWindow.didDeminiaturizeNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.applyVisibility(true)
            }
        }

        let closeObs = center.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isInFullScreenTransition else { return }
                self.applyVisibility(false)
                self.onWindowWillClose?()
            }
        }

        let keyObs = center.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.applyVisibility(true)
            }
        }

        windowObservers = [occlusionObs, willEnterFS, didEnterFS, willExitFS, didExitFS, miniObs, deminiObs, closeObs, keyObs]
    }

    private func applyVisibility(_ isVisibleAndUnoccluded: Bool) {
        if isVisibleAndUnoccluded {
            backgroundEnteredAt = nil
        } else if backgroundEnteredAt == nil {
            backgroundEnteredAt = Date()
        }

        if state.updateWindowVisibility(isVisibleAndUnoccluded: isVisibleAndUnoccluded) {
            onBackgroundThrottlingChanged?(state.isBackgroundThrottled)
        }
    }

    private func setupMemoryPressureSource() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.state.recordMemoryPressure()
                self.pruneDisposableWebKitCaches()
                self.onMemoryPressureTrimRequested?()
            }
        }
        source.resume()
        self.memoryPressureSource = source
    }

    /// Coalesced timer (15-minute interval, 3-minute leeway) for Apple Silicon E-core residency.
    /// Prunes disposable caches if the window has been backgrounded for >10 minutes.
    private func setupCoalescedIdlePruneTimer() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 900, repeating: 900, leeway: .seconds(180))
        timer.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                guard let self,
                      self.state.isBackgroundThrottled,
                      let enteredAt = self.backgroundEnteredAt,
                      Date().timeIntervalSince(enteredAt) >= 600 else {
                    return
                }
                self.pruneDisposableWebKitCaches()
            }
        }
        timer.resume()
        self.idlePruneTimer = timer
    }

    private func setupThermalAndPowerObservers() {
        let center = NotificationCenter.default

        thermalObserver = center.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let thermal = ProcessInfo.processInfo.thermalState
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.state.updateThermalState(thermal) {
                    self.onEffectiveProfileChanged?(self.state.effectiveProfile)
                }
            }
        }

        powerModeObserver = center.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.state.updateLowPowerMode(lowPower) {
                    self.onEffectiveProfileChanged?(self.state.effectiveProfile)
                }
            }
        }
    }
}
