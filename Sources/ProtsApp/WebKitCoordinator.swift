import AVFoundation
import AppKit
import Foundation
import UniformTypeIdentifiers
import WebKit

/// Pure, testable URL routing and origin validation policy for ProtsApp.
public enum URLPolicy {
    public static let whatsAppHomeURL = URL(string: "https://web.whatsapp.com/")!

    public enum NavigationDecision: Equatable, Sendable {
        case allowInApp
        case openExternally
        case cancel
    }

    private static let allowedNavigationHosts: Set<String> = [
        "web.whatsapp.com",
        "whatsapp.com",
        "www.whatsapp.com"
    ]

    private static let allowedNavigationSuffixes: [String] = [
        ".whatsapp.com",
        ".whatsapp.net"
    ]

    /// Strict origin validation for camera/microphone media capture permissions.
    public static func isAllowedMediaOrigin(scheme: String?, host: String?) -> Bool {
        guard let scheme = scheme?.lowercased(), scheme == "https",
              let host = host?.lowercased(), host == "web.whatsapp.com" else {
            return false
        }
        return true
    }

    /// Validates whether a URL belongs to WhatsApp Web and should stay inside ProtsApp.
    public static func isWhatsAppURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        if allowedNavigationHosts.contains(host) {
            return true
        }
        return allowedNavigationSuffixes.contains { host.hasSuffix($0) }
    }

    /// Determines how a navigation request should be handled.
    public static func decideNavigation(for url: URL?) -> NavigationDecision {
        guard let url, let scheme = url.scheme?.lowercased() else {
            return .cancel
        }

        switch scheme {
        case "about", "blob", "data":
            return .allowInApp
        case "https":
            return isWhatsAppURL(url) ? .allowInApp : .openExternally
        case "http":
            return .openExternally
        case "mailto", "tel":
            return .openExternally
        default:
            return .cancel
        }
    }
}

/// Pure, testable WebContent recovery limiter to prevent infinite reload loops.
public struct RecoveryController: Sendable, Equatable {
    public let maxRecoveriesInWindow: Int
    public let windowSeconds: TimeInterval
    private var recoveryTimestamps: [Date] = []

    public init(maxRecoveriesInWindow: Int = 3, windowSeconds: TimeInterval = 60.0) {
        self.maxRecoveriesInWindow = maxRecoveriesInWindow
        self.windowSeconds = windowSeconds
    }

    public var recentRecoveryCount: Int {
        recoveryTimestamps.count
    }

    public mutating func shouldAttemptRecovery(now: Date = Date()) -> Bool {
        recoveryTimestamps = recoveryTimestamps.filter { now.timeIntervalSince($0) < windowSeconds }
        guard recoveryTimestamps.count < maxRecoveriesInWindow else {
            return false
        }
        recoveryTimestamps.append(now)
        return true
    }

    public mutating func recordSuccessfulLoad() {
        recoveryTimestamps.removeAll()
    }
}

/// Observable loading and recovery state for the minimal native HUD overlay.
public enum WebViewState: Equatable, Sendable {
    case loading
    case loaded
    case offline(String)
    case error(String)
    case recovering
}

/// Weak proxy preventing retain cycles between WKUserContentController and WebKitCoordinator.
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

/// Owns the single persistent WKWebView (backed by a single WKProcessPool) and coordinates
/// navigation, Metal MPS image pre-processing, media permissions, notifications, Dock badge,
/// reactive resource lifecycle, and process recovery.
@MainActor
public final class WebKitCoordinator: NSObject, ObservableObject {
    @Published private(set) public var state: WebViewState = .loading
    @Published private(set) public var isInspectorEnabled: Bool = false
    @Published private(set) public var performanceConfig: PerformanceConfiguration
    @Published public var gpuImageOptimizationEnabled: Bool = true
    @Published private(set) public var webViewGeneration: Int = 0

    private(set) public var webView: WKWebView
    public let switchManager: ProtsAppSwitchManager
    public let notificationManager: NotificationManager
    public let dockBadgeManager: DockBadgeManager
    public let privacyManager: PrivacySecurityManager
    public let storageGC: StorageGarbageCollector
    public let qolManager: QoLFeaturesManager
    public let aiAssistant: LocalAIAssistant
    public let messageScheduler: MessageScheduler
    public let themeEngine: ThemeEngine
    public let chatCustomization: ChatCustomizationManager
    public let voiceNoteStudio: VoiceNoteStudio
    public let capabilityManager: CapabilityManager
    public let translationManager: TranslationManager
    public let privacyBlurShield: PrivacyBlurShield
    public let snippetManager: SnippetAndDropManager
    public let mediaLightbox: MediaLightboxController
    public let offlineOutbox: OfflineOutboxManager
    public let quickPeekDrawer: QuickPeekDrawer
    public let contactCRM: ContactCRMManager
    public let metalAccelerator: MetalAccelerator
    public let storageStore: StorageStore
    public let resourceLifecycleManager: ResourceLifecycleManager
    public let performanceMonitor: PerformanceMonitor

    public var onUnreadCountChanged: ((Int) -> Void)?
    public var onSessionModeChanged: ((ProtsAppSessionMode) -> Void)?

    private var recoveryController = RecoveryController()
    private var hasLoadedInitialURL = false

    public init(
        switchManager: ProtsAppSwitchManager? = nil,
        notificationManager: NotificationManager? = nil,
        dockBadgeManager: DockBadgeManager? = nil,
        privacyManager: PrivacySecurityManager? = nil,
        storageGC: StorageGarbageCollector? = nil,
        qolManager: QoLFeaturesManager? = nil,
        metalAccelerator: MetalAccelerator? = nil,
        storageStore: StorageStore? = nil,
        resourceLifecycleManager: ResourceLifecycleManager? = nil,
        performanceConfig: PerformanceConfiguration = .safeDefault
    ) {
        let resolvedSwitch = switchManager ?? ProtsAppSwitchManager()
        let resolvedMetal = metalAccelerator ?? MetalAccelerator()
        let resolvedStorage = storageStore ?? StorageStore()
        let resolvedLifecycle = resourceLifecycleManager ?? ResourceLifecycleManager(initialProfile: performanceConfig.profile)
        let resolvedPrivacy = privacyManager ?? PrivacySecurityManager()

        self.switchManager = resolvedSwitch
        self.notificationManager = notificationManager ?? NotificationManager()
        self.dockBadgeManager = dockBadgeManager ?? DockBadgeManager()
        self.privacyManager = resolvedPrivacy
        self.storageGC = storageGC ?? StorageGarbageCollector()
        self.qolManager = qolManager ?? QoLFeaturesManager()
        self.aiAssistant = LocalAIAssistant()
        self.messageScheduler = MessageScheduler(storageStore: resolvedStorage)
        self.themeEngine = ThemeEngine()
        self.chatCustomization = ChatCustomizationManager(storageStore: resolvedStorage)
        self.voiceNoteStudio = VoiceNoteStudio()
        self.capabilityManager = CapabilityManager()
        self.translationManager = TranslationManager()
        self.privacyBlurShield = PrivacyBlurShield()
        self.snippetManager = SnippetAndDropManager(storageStore: resolvedStorage)
        self.mediaLightbox = MediaLightboxController()
        self.offlineOutbox = OfflineOutboxManager(storageStore: resolvedStorage, startMonitoring: false)
        self.quickPeekDrawer = QuickPeekDrawer()
        self.contactCRM = ContactCRMManager(storageStore: resolvedStorage)
        self.metalAccelerator = resolvedMetal
        self.storageStore = resolvedStorage
        self.resourceLifecycleManager = resolvedLifecycle
        self.performanceMonitor = PerformanceMonitor(
            metalCapabilities: resolvedMetal.capabilities,
            storageStore: resolvedStorage
        )
        self.performanceConfig = performanceConfig

        let initialStore = resolvedSwitch.dataStore(for: resolvedSwitch.activeMode)
        let view = Self.buildWebView(
            dataStore: initialStore,
            performanceConfig: performanceConfig,
            isInspectable: false
        )
        self.webView = view
        super.init()

        attachHandlers(to: view)
        resolvedPrivacy.compileAndAttachRuleList(to: view.configuration.userContentController)
        ProtsAppIntentBridge.shared.coordinator = self
        self.notificationManager.isQuickReplyAllowedProvider = { [weak self] in
            guard let self else { return false }
            return NotificationManager.canUseQuickReply(
                isVaultLocked: self.privacyManager.isLocked,
                sessionMode: self.switchManager.activeMode
            )
        }
        wireLifecycleCallbacks()
    }

    private static func buildWebView(
        dataStore: WKWebsiteDataStore,
        performanceConfig: PerformanceConfiguration,
        isInspectable: Bool
    ) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.applicationNameForUserAgent = "Version/18.2 Safari/605.1.15"
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.mediaTypesRequiringUserActionForPlayback = []

        let contentController = WKUserContentController()
        contentController.addUserScript(PerformanceTweaks.makeUserScript(config: performanceConfig))
        contentController.addUserScript(NotificationManager.makeNotificationBridgeUserScript())
        contentController.addUserScript(DockBadgeManager.makeObserverUserScript())
        contentController.addUserScript(PrivacySecurityManager.makeMediaStreamCleanupUserScript())
        contentController.addUserScript(PrivacySecurityManager.makeFingerprintNormalizationUserScript())
        contentController.addUserScript(QoLFeaturesManager.makeStealthUserScript())
        contentController.addUserScript(ThemeEngine.makeUserScript(theme: .defaultNative))
        contentController.addUserScript(VoiceNoteStudio.makeVoiceNoteUserScript())
        configuration.userContentController = contentController

        let view = WKWebView(frame: .zero, configuration: configuration)
        view.allowsBackForwardNavigationGestures = false
        view.allowsMagnification = true
        view.isInspectable = isInspectable
        return view
    }

    private func attachHandlers(to view: WKWebView) {
        let weakProxy = WeakScriptMessageHandler(delegate: self)
        let controller = view.configuration.userContentController
        controller.add(weakProxy, contentWorld: .page, name: NotificationManager.messageHandlerName)
        controller.add(weakProxy, contentWorld: .defaultClient, name: DockBadgeManager.messageHandlerName)
        controller.add(weakProxy, contentWorld: .page, name: StorageGarbageCollector.messageHandlerName)
        view.navigationDelegate = self
        view.uiDelegate = self
    }

    // MARK: - ProtsApp Switch (Mode Hot-Swap & Panic Wipe)

    public func cycleSessionMode() {
        switchSessionMode(switchManager.activeMode.nextMode)
    }

    public func switchSessionMode(_ targetMode: ProtsAppSessionMode) {
        guard targetMode != switchManager.activeMode else { return }

        // Stop any active media streams and cleanly tear down outgoing WebView before allocating replacement.
        webView.evaluateJavaScript(PrivacySecurityManager.stopAllMediaStreamsScript(), completionHandler: nil)
        teardown()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil

        if switchManager.activeMode == .ephemeral && targetMode != .ephemeral {
            aiAssistant.purgeInMemoryState()
            messageScheduler.purgeEphemeralMessages()
            chatCustomization.purgeInMemoryRules()
            translationManager.purgeInMemoryState()
            snippetManager.resetToDefaults()
            offlineOutbox.purgeEphemeralItems()
            contactCRM.purgeInMemoryRecords()
        }

        switchManager.switchToMode(targetMode)
        capabilityManager.refreshCapabilities(
            sessionMode: targetMode,
            isVaultLocked: privacyManager.isLocked
        )
        let nextStore = switchManager.dataStore(for: targetMode)
        let replacement = Self.buildWebView(
            dataStore: nextStore,
            performanceConfig: performanceConfig,
            isInspectable: isInspectorEnabled
        )
        attachHandlers(to: replacement)
        privacyManager.compileAndAttachRuleList(to: replacement.configuration.userContentController)

        self.webView = replacement
        self.webViewGeneration += 1
        onSessionModeChanged?(targetMode)

        if targetMode == .encryptedVault {
            privacyManager.lock()
        }
        loadWhatsApp()
    }

    public func panicWipe() {
        webView.evaluateJavaScript(PrivacySecurityManager.stopAllMediaStreamsScript(), completionHandler: nil)
        teardown()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil

        switchManager.panicWipe()
        aiAssistant.purgeInMemoryState()
        messageScheduler.purgeEphemeralMessages()
        chatCustomization.purgeInMemoryRules()
        translationManager.purgeInMemoryState()
        snippetManager.resetToDefaults()
        offlineOutbox.purgeEphemeralItems()
        contactCRM.purgeInMemoryRecords()
        capabilityManager.refreshCapabilities(sessionMode: .standard, isVaultLocked: privacyManager.isLocked)
        NSPasteboard.general.clearContents()

        let standardStore = switchManager.dataStore(for: .standard)
        let replacement = Self.buildWebView(
            dataStore: standardStore,
            performanceConfig: performanceConfig,
            isInspectable: isInspectorEnabled
        )
        attachHandlers(to: replacement)
        privacyManager.compileAndAttachRuleList(to: replacement.configuration.userContentController)

        self.webView = replacement
        self.webViewGeneration += 1
        onSessionModeChanged?(.standard)
        dockBadgeManager.clearBadge()
        loadWhatsApp()
    }

    public func toggleUnreadFilter() {
        webView.evaluateJavaScript(QoLFeaturesManager.unreadFilterToggleScript(), completionHandler: nil)
    }

    // MARK: - v2 Power-User Actions (AI, Themes, Voice-Note Speed)

    public func summarizeCurrentChat() {
        guard !privacyManager.isLocked else { return }
        let script = LocalAIAssistant.makeExtractRecentMessagesScript()
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
            guard let self else { return }
            let messages: [String]
            if case .success(let value) = result, let list = value as? [String] {
                messages = list
            } else {
                messages = []
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.aiAssistant.summarize(
                    messages: messages,
                    isLocked: self.privacyManager.isLocked,
                    isEphemeralMode: self.switchManager.activeMode == .ephemeral
                )
            }
        }
    }

    public func insertSmartReply(_ draft: String) {
        aiAssistant.isPanelPresented = false
        webView.evaluateJavaScript(LocalAIAssistant.insertDraftIntoComposerScript(draft), completionHandler: nil)
        focusWebView()
    }

    public func cycleTheme() {
        let next = themeEngine.cycleTheme()
        applyTheme(next)
    }

    public func applyTheme(_ theme: ProtsAppTheme) {
        themeEngine.activeTheme = theme
        let script = ThemeEngine.dynamicUpdateScript(for: theme)
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient, completionHandler: nil)
    }

    public func stepVoiceSpeedUp() {
        let speed = voiceNoteStudio.stepSpeedUp()
        webView.evaluateJavaScript(VoiceNoteStudio.applyPlaybackSpeedScript(speed), in: nil, in: .defaultClient, completionHandler: nil)
    }

    public func stepVoiceSpeedDown() {
        let speed = voiceNoteStudio.stepSpeedDown()
        webView.evaluateJavaScript(VoiceNoteStudio.applyPlaybackSpeedScript(speed), in: nil, in: .defaultClient, completionHandler: nil)
    }

    public func resetVoiceSpeed() {
        let speed = voiceNoteStudio.resetSpeed()
        webView.evaluateJavaScript(VoiceNoteStudio.applyPlaybackSpeedScript(speed), in: nil, in: .defaultClient, completionHandler: nil)
    }

    // MARK: - V3 Actions (Privacy Blur, UI Declutter, On-Device Translation)

    public func togglePrivacyBlur() {
        _ = privacyBlurShield.toggleBlur()
        applyPrivacyBlurAndDeclutter()
    }

    public func setPrivacyBlurMode(_ mode: PrivacyBlurMode) {
        privacyBlurShield.blurMode = mode
        applyPrivacyBlurAndDeclutter()
    }

    public func applyPrivacyBlurAndDeclutter() {
        let script = PrivacyBlurShield.dynamicUpdateScript(
            blurMode: privacyBlurShield.blurMode,
            declutter: privacyBlurShield.declutter
        )
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient, completionHandler: nil)
    }

    public func translateSelectionOrLatest() {
        let script = TranslationManager.extractTextForTranslationScript()
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
            let text: String
            if case .success(let val) = result, let str = val as? String {
                text = str
            } else {
                text = ""
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = self.translationManager.prepareTranslation(
                    text: text,
                    isVaultLocked: self.privacyManager.isLocked,
                    isEphemeralMode: self.switchManager.activeMode == .ephemeral
                )
            }
        }
    }

    private func wireLifecycleCallbacks() {
        resourceLifecycleManager.onEffectiveProfileChanged = { [weak self] effectiveProfile in
            self?.applyPerformanceProfile(effectiveProfile)
        }

        resourceLifecycleManager.onBackgroundThrottlingChanged = { [weak self] throttled in
            guard let self else { return }
            self.performanceMonitor.setBackgroundThrottled(throttled)
            let script = PerformanceTweaks.backgroundThrottleScript(throttled: throttled)
            self.webView.evaluateJavaScript(script, completionHandler: nil)
        }

        resourceLifecycleManager.onMemoryPressureTrimRequested = { [weak self] in
            guard let self else { return }
            self.performanceMonitor.recordMemoryPressureEvent()
            let script = PerformanceTweaks.memoryTrimScript()
            self.webView.evaluateJavaScript(script, completionHandler: nil)
            Task(priority: .utility) { [storageStore = self.storageStore] in
                await storageStore.trimTransientData()
            }
        }
        resourceLifecycleManager.onWindowWillClose = { [weak self] in
            self?.webView.evaluateJavaScript(PrivacySecurityManager.stopAllMediaStreamsScript(), completionHandler: nil)
        }
    }

    public func setTrackerBlockingEnabled(_ enabled: Bool) {
        privacyManager.setTrackerBlockingEnabled(enabled, contentController: webView.configuration.userContentController)
    }

    /// Removes registered script message handlers cleanly during application termination.
    public func teardown() {
        let controller = webView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: NotificationManager.messageHandlerName, contentWorld: .page)
        controller.removeScriptMessageHandler(forName: DockBadgeManager.messageHandlerName, contentWorld: .defaultClient)
        controller.removeScriptMessageHandler(forName: StorageGarbageCollector.messageHandlerName, contentWorld: .page)
    }

    // MARK: - Storage GC & QoL Actions

    public func purgeStaleMediaNow(dryRun: Bool = false) {
        let days = storageGC.retentionPolicy == .off ? 14 : storageGC.retentionPolicy.rawValue
        let script = StorageGarbageCollector.makeIndexedDBPruneScript(retentionDays: days, dryRun: dryRun)
        if !script.isEmpty {
            webView.evaluateJavaScript(script, completionHandler: nil)
        }
        Task(priority: .utility) { [weak self] in
            let removed = StorageGarbageCollector.sweepTempMediaDirectory()
            await MainActor.run { [weak self] in
                self?.storageGC.recordReport(dryRun: dryRun, purgedRecordCount: 0, tempFilesRemoved: removed)
            }
        }
    }

    public func switchToChat(index: Int) {
        guard let script = QoLFeaturesManager.chatSwitchScript(index: index) else { return }
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    public func triggerQuickSearch(query: String) {
        let script = QoLFeaturesManager.quickSearchScript(query: query)
        webView.evaluateJavaScript(script, completionHandler: nil)
        focusWebView()
    }

    public func triggerPictureInPicture() {
        webView.evaluateJavaScript(QoLFeaturesManager.pictureInPictureScript(), completionHandler: nil)
    }

    public func syncStealthSettings() {
        let script = QoLFeaturesManager.updateStealthScript(
            blockReadReceipts: qolManager.stealthBlockReadReceipts,
            blockTypingIndicator: qolManager.stealthBlockTypingIndicator
        )
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    /// Loads WhatsApp Web once on initial startup (pre-warmed in `applicationWillFinishLaunching`).
    public func loadInitialURLIfNeeded() {
        guard !hasLoadedInitialURL else { return }
        hasLoadedInitialURL = true
        loadWhatsApp()
    }

    public func loadWhatsApp() {
        state = .loading
        performanceMonitor.markLoadStarted()
        let request = URLRequest(url: URLPolicy.whatsAppHomeURL)
        webView.load(request)
    }

    public func reload() {
        state = .loading
        performanceMonitor.markLoadStarted()
        if webView.url == nil {
            loadWhatsApp()
        } else {
            webView.reload()
        }
    }

    public func reloadFromOrigin() {
        state = .loading
        performanceMonitor.markLoadStarted()
        if webView.url == nil {
            loadWhatsApp()
        } else {
            webView.reloadFromOrigin()
        }
    }

    public func toggleWebInspector() {
        isInspectorEnabled.toggle()
        webView.isInspectable = isInspectorEnabled
    }

    public func setUserPerformanceProfile(_ profile: PerformanceProfile) {
        resourceLifecycleManager.setUserSelectedProfile(profile)
        Task(priority: .utility) { [storageStore] in
            await storageStore.setPreference(profile.rawValue, forKey: "performance_profile")
        }
    }

    private func applyPerformanceProfile(_ profile: PerformanceProfile) {
        let updated = PerformanceConfiguration.configuration(for: profile)
        performanceConfig = updated
        let script = PerformanceTweaks.dynamicUpdateScript(for: updated)
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    public func triggerManualMemoryTrim() {
        resourceLifecycleManager.triggerManualMemoryTrim()
    }

    /// Clears HTTP/disk/memory caches only, preserving cookies, localStorage, IndexedDB, and WhatsApp login.
    public func clearCachePreservingLogin() {
        let cacheTypes: Set<String> = [
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeFetchCache,
            WKWebsiteDataTypeOfflineWebApplicationCache
        ]
        WKWebsiteDataStore.default().removeData(ofTypes: cacheTypes, modifiedSince: .distantPast) { [weak self] in
            Task { @MainActor [weak self] in
                self?.reloadFromOrigin()
            }
        }
    }

    /// Clears all website data including login session. Must only be called after explicit user confirmation.
    public func clearAllWebsiteData() {
        let allTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        WKWebsiteDataStore.default().removeData(ofTypes: allTypes, modifiedSince: .distantPast) { [weak self] in
            Task { @MainActor [weak self] in
                self?.dockBadgeManager.clearBadge()
                self?.loadWhatsApp()
            }
        }
    }

    /// Explicitly focuses the WebView (e.g., when clicking a notification or reopening the window).
    /// Never called from reactive SwiftUI view updates.
    public func focusWebView() {
        guard let window = webView.window else { return }
        if window.firstResponder !== webView {
            window.makeFirstResponder(webView)
        }
    }
}

// MARK: - WKScriptMessageHandler

extension WebKitCoordinator: WKScriptMessageHandler {
    public func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        // Strictly validate main frame and WhatsApp origin before processing any JS bridge payload.
        guard PrivacySecurityManager.isTrustedBridgeOrigin(
            isMainFrame: message.frameInfo.isMainFrame,
            scheme: message.frameInfo.securityOrigin.protocol,
            host: message.frameInfo.securityOrigin.host
        ) else {
            return
        }

        switch message.name {
        case NotificationManager.messageHandlerName:
            guard let payload = NotificationPayload.parse(from: message.body) else { return }
            let isActiveAndFocused = (NSApp?.isActive == true) && (webView.window?.isKeyWindow == true)
            let isIsolated = switchManager.activeMode.isIsolated
            notificationManager.handleWebNotification(
                payload,
                isAppActiveAndFocused: isActiveAndFocused,
                maskPreview: isIsolated
            )
            // Never persist Ephemeral-mode notification history to disk.
            if switchManager.activeMode.isPersistent {
                let dedupKey = "\(payload.tag ?? "")|\(payload.title)|\(payload.body)"
                Task(priority: .utility) { [storageStore] in
                    await storageStore.recordNotificationKey(dedupKey)
                }
            }

        case DockBadgeManager.messageHandlerName:
            if let dict = message.body as? [String: Any], let title = dict["title"] as? String {
                if dockBadgeManager.updateBadge(fromTitle: title) {
                    onUnreadCountChanged?(dockBadgeManager.currentCount)
                }
            } else if let title = message.body as? String {
                if dockBadgeManager.updateBadge(fromTitle: title) {
                    onUnreadCountChanged?(dockBadgeManager.currentCount)
                }
            }

        case StorageGarbageCollector.messageHandlerName:
            if let dict = message.body as? [String: Any] {
                let dryRun = dict["dryRun"] as? Bool ?? false
                let purged = dict["purgedRecordCount"] as? Int ?? 0
                storageGC.recordReport(dryRun: dryRun, purgedRecordCount: purged, tempFilesRemoved: 0)
            }

        default:
            break
        }
    }
}

// MARK: - WKNavigationDelegate

extension WebKitCoordinator: WKNavigationDelegate {
    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        let url = navigationAction.request.url
        switch URLPolicy.decideNavigation(for: url) {
        case .allowInApp:
            decisionHandler(.allow)
        case .openExternally:
            if let url {
                let sanitized = PrivacySecurityManager.sanitizeExternalURL(
                    url,
                    enabled: privacyManager.isLinkSanitizationEnabled
                )
                NSWorkspace.shared.open(sanitized)
            }
            decisionHandler(.cancel)
        case .cancel:
            decisionHandler(.cancel)
        }
    }

    public func webView(
        _ webView: WKWebView,
        navigationAction: WKNavigationAction,
        didBecome download: WKDownload
    ) {
        download.delegate = self
    }

    public func webView(
        _ webView: WKWebView,
        navigationResponse: WKNavigationResponse,
        didBecome download: WKDownload
    ) {
        download.delegate = self
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if state != .loaded {
            state = .loading
        }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        recoveryController.recordSuccessfulLoad()
        state = .loaded
        performanceMonitor.markLoadFinished()
        if let title = webView.title {
            dockBadgeManager.updateBadge(fromTitle: title)
        }
    }

    public func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        handleNavigationError(error)
    }

    public func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        handleNavigationError(error)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        performanceMonitor.recordRecoveryEvent()
        if recoveryController.shouldAttemptRecovery() {
            state = .recovering
            reload()
        } else {
            state = .error("WebKit content process terminated repeatedly. Click Reload to try again.")
        }
    }

    private func handleNavigationError(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
            return
        }

        performanceMonitor.recordErrorEvent()

        let offlineCodes: Set<Int> = [
            NSURLErrorNotConnectedToInternet,
            NSURLErrorNetworkConnectionLost,
            NSURLErrorCannotFindHost,
            NSURLErrorCannotConnectToHost,
            NSURLErrorTimedOut,
            NSURLErrorDNSLookupFailed
        ]

        if nsError.domain == NSURLErrorDomain && offlineCodes.contains(nsError.code) {
            state = .offline(nsError.localizedDescription)
        } else {
            state = .error(nsError.localizedDescription)
        }
    }
}

// MARK: - WKUIDelegate

extension WebKitCoordinator: WKUIDelegate {
    /// Never spawns secondary WKWebView instances; routes external links via NSWorkspace.
    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            switch URLPolicy.decideNavigation(for: url) {
            case .allowInApp:
                webView.load(navigationAction.request)
            case .openExternally:
                let sanitized = PrivacySecurityManager.sanitizeExternalURL(
                    url,
                    enabled: privacyManager.isLinkSanitizationEnabled
                )
                NSWorkspace.shared.open(sanitized)
            case .cancel:
                break
            }
        }
        return nil
    }

    /// Native macOS file picker with optional background Metal MPS image pre-processing.
    public func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping ([URL]?) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.resolvesAliases = true
        panel.allowedContentTypes = [.image, .movie, .audio, .pdf, .data, .item]

        let handleSelection: ([URL]?) -> Void = { [weak self] selectedURLs in
            guard let urls = selectedURLs, !urls.isEmpty else {
                completionHandler(nil)
                return
            }
            guard let self, self.gpuImageOptimizationEnabled else {
                completionHandler(urls)
                return
            }
            Task(priority: .userInitiated) { [metalAccelerator = self.metalAccelerator] in
                let processed = await metalAccelerator.preprocessAttachments(urls: urls)
                await MainActor.run {
                    completionHandler(processed)
                }
            }
        }

        if let window = webView.window {
            panel.beginSheetModal(for: window) { response in
                handleSelection(response == .OK ? panel.urls : nil)
            }
        } else {
            let response = panel.runModal()
            handleSelection(response == .OK ? panel.urls : nil)
        }
    }

    /// Strictly validates origin before requesting/granting camera or microphone access.
    public func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        guard URLPolicy.isAllowedMediaOrigin(scheme: origin.protocol, host: origin.host) else {
            decisionHandler(.deny)
            return
        }

        Task { @MainActor in
            let authorized = await Self.requestSystemMediaAuthorization(for: type)
            decisionHandler(authorized ? .grant : .deny)
        }
    }

    private static func requestSystemMediaAuthorization(for type: WKMediaCaptureType) async -> Bool {
        switch type {
        case .microphone:
            return await requestAccess(for: .audio)
        case .camera:
            return await requestAccess(for: .video)
        case .cameraAndMicrophone:
            let audio = await requestAccess(for: .audio)
            let video = await requestAccess(for: .video)
            return audio && video
        @unknown default:
            return false
        }
    }

    private static func requestAccess(for mediaType: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: mediaType) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: mediaType)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }
}

// MARK: - WKDownloadDelegate

extension WebKitCoordinator: WKDownloadDelegate {
    public func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFilename
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first

        if let window = webView.window {
            panel.beginSheetModal(for: window) { response in
                completionHandler(response == .OK ? panel.url : nil)
            }
        } else {
            let result = panel.runModal()
            completionHandler(result == .OK ? panel.url : nil)
        }
    }
}
