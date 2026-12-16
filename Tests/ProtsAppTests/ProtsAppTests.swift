import AppKit
import CryptoKit
import Foundation
import Testing
import WebKit
@testable import ProtsApp

@MainActor
private final class MockWindowControlTarget: WindowControlTarget {
    var closed = false
    var miniaturized = false
    var toggledFullScreen = false
    var zoomed = false

    func performClose(_ sender: Any?) { closed = true }
    func performMiniaturize(_ sender: Any?) { miniaturized = true }
    func toggleFullScreen(_ sender: Any?) { toggledFullScreen = true }
    func performZoom(_ sender: Any?) { zoomed = true }
}

@Suite("ProtsApp Full Architecture Tests")
struct ProtsAppTests {

    // MARK: - Dock Unread Count Parsing

    @Test("Dock badge parses valid WhatsApp titles")
    func dockBadgeParsingValidTitles() {
        #expect(DockBadgeParser.parseUnreadCount(from: "(3) WhatsApp") == 3)
        #expect(DockBadgeParser.parseUnreadCount(from: "(42) WhatsApp") == 42)
        #expect(DockBadgeParser.parseUnreadCount(from: "(0) WhatsApp") == 0)
        #expect(DockBadgeParser.parseUnreadCount(from: "WhatsApp") == 0)
        #expect(DockBadgeParser.parseUnreadCount(from: "  (7) WhatsApp  ") == 7)
    }

    @Test("Dock badge rejects invalid titles")
    func dockBadgeParsingInvalidTitles() {
        #expect(DockBadgeParser.parseUnreadCount(from: "") == nil)
        #expect(DockBadgeParser.parseUnreadCount(from: "   ") == nil)
        #expect(DockBadgeParser.parseUnreadCount(from: "(-5) WhatsApp") == nil)
        #expect(DockBadgeParser.parseUnreadCount(from: "(abc) WhatsApp") == nil)
        #expect(DockBadgeParser.parseUnreadCount(from: "(3) Random Site") == nil)
        #expect(DockBadgeParser.parseUnreadCount(from: "(3 WhatsApp") == nil)
    }

    @Test("Dock badge suppresses duplicate updates and clears on zero")
    @MainActor
    func dockBadgeDuplicateSuppression() {
        let manager = DockBadgeManager()
        #expect(manager.updateBadge(fromTitle: "(5) WhatsApp") == true)
        #expect(manager.currentCount == 5)
        #expect(manager.updateBadge(fromTitle: "(5) WhatsApp") == false)
        #expect(manager.updateBadge(fromTitle: "WhatsApp") == true)
        #expect(manager.currentCount == 0)
        #expect(manager.updateBadge(fromTitle: "WhatsApp") == false)
    }

    // MARK: - Notification Payloads & Tag Handling

    @Test("Invalid notification payloads are rejected")
    func invalidNotificationPayloadsRejected() {
        #expect(NotificationPayload.parse(from: "not a dictionary") == nil)
        #expect(NotificationPayload.parse(from: 12345) == nil)
        #expect(NotificationPayload.parse(from: [String: Any]()) == nil)
        #expect(NotificationPayload.parse(from: ["title": "   ", "body": ""]) == nil)
    }

    @Test("Valid notification payload parses fields accurately")
    func validNotificationPayloadParsing() {
        let payload = NotificationPayload.parse(from: [
            "title": "Alice",
            "body": "Hello from ProtsApp",
            "tag": "chat-alice-1",
            "icon": "https://web.whatsapp.com/icon.png"
        ])
        #expect(payload?.title == "Alice")
        #expect(payload?.body == "Hello from ProtsApp")
        #expect(payload?.tag == "chat-alice-1")
        #expect(payload?.iconURL == "https://web.whatsapp.com/icon.png")
    }

    @Test("Notification tag identifier and deduplication window")
    func notificationTagIdentifierAndDeduplication() {
        let tagged = NotificationPayload(title: "Bob", body: "Ping", tag: "thread-42")
        let untagged = NotificationPayload(title: "Bob", body: "Ping", tag: nil)

        #expect(NotificationDeduplicator.requestIdentifier(for: tagged) == "protsapp.tag.thread-42")
        #expect(NotificationDeduplicator.requestIdentifier(for: untagged).hasPrefix("protsapp.msg."))

        var dedup = NotificationDeduplicator(deduplicationWindow: 5.0)
        let t0 = Date(timeIntervalSince1970: 1000)
        #expect(dedup.shouldDeliver(tagged, now: t0) == true)
        #expect(dedup.shouldDeliver(tagged, now: t0.addingTimeInterval(2.0)) == false)
        #expect(dedup.shouldDeliver(tagged, now: t0.addingTimeInterval(6.0)) == true)
    }

    // MARK: - URL Validation & Origin Security

    @Test("URL navigation policy routes internal, external, and unsafe schemes")
    func urlNavigationPolicy() {
        #expect(URLPolicy.decideNavigation(for: URL(string: "https://web.whatsapp.com/")) == .allowInApp)
        #expect(URLPolicy.decideNavigation(for: URL(string: "https://media.whatsapp.net/file")) == .allowInApp)
        #expect(URLPolicy.decideNavigation(for: URL(string: "about:blank")) == .allowInApp)
        #expect(URLPolicy.decideNavigation(for: URL(string: "https://example.com/article")) == .openExternally)
        #expect(URLPolicy.decideNavigation(for: URL(string: "http://example.com")) == .openExternally)
        #expect(URLPolicy.decideNavigation(for: URL(string: "mailto:test@example.com")) == .openExternally)
        #expect(URLPolicy.decideNavigation(for: URL(string: "javascript:alert(1)")) == .cancel)
        #expect(URLPolicy.decideNavigation(for: URL(string: "file:///etc/passwd")) == .cancel)
        #expect(URLPolicy.decideNavigation(for: nil) == .cancel)
    }

    @Test("Media capture origin validation strictly enforces https://web.whatsapp.com")
    func mediaCaptureOriginValidation() {
        #expect(URLPolicy.isAllowedMediaOrigin(scheme: "https", host: "web.whatsapp.com") == true)
        #expect(URLPolicy.isAllowedMediaOrigin(scheme: "http", host: "web.whatsapp.com") == false)
        #expect(URLPolicy.isAllowedMediaOrigin(scheme: "https", host: "evil.example.com") == false)
        #expect(URLPolicy.isAllowedMediaOrigin(scheme: "https", host: "web.whatsapp.com.evil.com") == false)
        #expect(URLPolicy.isAllowedMediaOrigin(scheme: nil, host: "web.whatsapp.com") == false)
    }

    // MARK: - Amethyst Crystal Window Controls

    @Test("Amethyst crystal palette and control metadata match specification")
    func amethystControlPalettes() {
        #expect(AmethystControlKind.close.primaryHex == "#8A2BE2")
        #expect(AmethystControlKind.close.highlightHex == "#C77DFF")
        #expect(AmethystControlKind.minimize.primaryHex == "#EAB308")
        #expect(AmethystControlKind.minimize.highlightHex == "#FEF08A")
        #expect(AmethystControlKind.zoom.primaryHex == "#059669")
        #expect(AmethystControlKind.zoom.highlightHex == "#34D399")

        #expect(CrystalColorPalette.palette(for: .close) != CrystalColorPalette.palette(for: .minimize))
        #expect(CrystalColorPalette.palette(for: .minimize) != CrystalColorPalette.palette(for: .zoom))
    }

    @Test("Amethyst window action dispatcher invokes correct window actions")
    @MainActor
    func amethystActionDispatch() {
        let target = MockWindowControlTarget()

        AmethystWindowActionDispatcher.dispatch(.close, on: target, optionPressed: false)
        #expect(target.closed == true)

        AmethystWindowActionDispatcher.dispatch(.minimize, on: target, optionPressed: false)
        #expect(target.miniaturized == true)

        AmethystWindowActionDispatcher.dispatch(.zoom, on: target, optionPressed: false)
        #expect(target.toggledFullScreen == true)
        #expect(target.zoomed == false)

        AmethystWindowActionDispatcher.dispatch(.zoom, on: target, optionPressed: true)
        #expect(target.zoomed == true)

        let button = AmethystCrystalButton(kind: .close)
        #expect(button.acceptsFirstResponder == false)
    }

    // MARK: - Metal Accelerator

    @Test("MetalAccelerator detects capabilities and computes Lanczos scaling bounds")
    func metalAcceleratorScalingAndCapabilities() async {
        let accelerator = MetalAccelerator()
        let caps = accelerator.capabilities
        if caps.isMetalAvailable {
            #expect(caps.deviceName != nil)
        }

        let wide = MetalAccelerator.scaledDimensions(width: 4000, height: 2000, maxDimension: 2048)
        #expect(wide.width == 2048)
        #expect(wide.height == 1024)

        let tall = MetalAccelerator.scaledDimensions(width: 1000, height: 4000, maxDimension: 2048)
        #expect(tall.width == 512)
        #expect(tall.height == 2048)

        let small = MetalAccelerator.scaledDimensions(width: 800, height: 600, maxDimension: 2048)
        #expect(small.width == 800)
        #expect(small.height == 600)

        // Non-image file passes through untouched
        let dummyURL = URL(fileURLWithPath: "/tmp/nonexistent-protsapp-doc.pdf")
        let result = await accelerator.preprocessAttachments(urls: [dummyURL])
        #expect(result == [dummyURL])
    }

    // MARK: - Performance Tweaks Profiles & Scripts

    @Test("PerformanceTweaks generates Off, Balanced, and Aggressive CSS and JS scripts")
    @MainActor
    func performanceTweaksProfiles() {
        let offCSS = PerformanceTweaks.css(for: .configuration(for: .off))
        #expect(offCSS.isEmpty)

        let balancedCSS = PerformanceTweaks.css(for: .configuration(for: .balanced))
        #expect(balancedCSS.contains("backdrop-filter: none"))
        #expect(balancedCSS.contains("content-visibility: auto"))
        #expect(balancedCSS.contains("prefers-reduced-motion"))

        let aggressiveCSS = PerformanceTweaks.css(for: .configuration(for: .aggressive))
        #expect(aggressiveCSS.contains("animation-duration: 0.01ms"))
        #expect(!aggressiveCSS.contains("prefers-reduced-motion"))

        #expect(PerformanceTweaks.backgroundThrottleScript(throttled: true).contains("true"))
        #expect(PerformanceTweaks.backgroundThrottleScript(throttled: false).contains("false"))
        #expect(PerformanceTweaks.memoryTrimScript().contains("__protsAppTrimMediaCaches"))
        let userScript = PerformanceTweaks.makeUserScript(config: .safeDefault)
        #expect(userScript.source.contains("fullscreenElement"))
        #expect(userScript.source.contains("hasPlayingVideo"))
    }

    // MARK: - Resource Lifecycle Manager

    @Test("ResourceLifecycleState handles thermal, memory pressure, and occlusion transitions")
    func resourceLifecycleTransitions() {
        var state = ResourceLifecycleState(userSelectedProfile: .balanced, thermalState: .nominal)
        #expect(state.effectiveProfile == .balanced)
        #expect(state.isBackgroundThrottled == false)

        // Thermal spike shifts to aggressive
        let shiftedUp = state.updateThermalState(.serious)
        #expect(shiftedUp == true)
        #expect(state.effectiveProfile == .aggressive)

        // Thermal recovery restores user profile
        let shiftedDown = state.updateThermalState(.nominal)
        #expect(shiftedDown == true)
        #expect(state.effectiveProfile == .balanced)

        // Window occlusion throttles background work
        #expect(state.updateWindowVisibility(isVisibleAndUnoccluded: false) == true)
        #expect(state.isBackgroundThrottled == true)
        #expect(state.updateWindowVisibility(isVisibleAndUnoccluded: false) == false)
        #expect(state.updateWindowVisibility(isVisibleAndUnoccluded: true) == true)
        #expect(state.isBackgroundThrottled == false)

        // Memory pressure counter increments
        state.recordMemoryPressure()
        #expect(state.memoryPressureEventCount == 1)
    }

    // MARK: - SQLite WAL StorageStore

    @Test("StorageStore supports concurrent WAL reads and writes")
    func storageStoreWALConcurrency() async {
        let tempDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("protsapp-test-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: tempDB)
            try? FileManager.default.removeItem(atPath: tempDB + "-wal")
            try? FileManager.default.removeItem(atPath: tempDB + "-shm")
        }

        let store = StorageStore(path: tempDB)
        let mode = await store.journalMode()
        #expect(mode == "wal")

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<20 {
                group.addTask {
                    await store.setPreference("val-\(i)", forKey: "key-\(i)")
                }
            }
        }

        let fetched = await store.preference(forKey: "key-19")
        #expect(fetched == "val-19")
    }

    // MARK: - Privacy & Security Manager

    @Test("PrivacySecurityManager strips external tracking parameters cleanly")
    func privacyExternalURLSanitization() {
        let dirty = URL(string: "https://example.com/post?id=42&utm_source=wa&fbclid=abc123&gclid=xyz&ref_src=share")!
        let cleaned = PrivacySecurityManager.sanitizeExternalURL(dirty, enabled: true)
        #expect(cleaned.absoluteString == "https://example.com/post?id=42")

        let onlyTrackers = URL(string: "https://example.com/page?utm_medium=chat&igshid=999&si=shareid123")!
        let stripped = PrivacySecurityManager.sanitizeExternalURL(onlyTrackers, enabled: true)
        #expect(stripped.absoluteString == "https://example.com/page")

        // When disabled, URL is preserved untouched
        let untouched = PrivacySecurityManager.sanitizeExternalURL(dirty, enabled: false)
        #expect(untouched == dirty)
    }

    @Test("PrivacySecurityManager validates WKContentRuleList JSON and bridge origins")
    func privacyRuleListAndBridgeOriginValidation() throws {
        let data = try #require(PrivacySecurityManager.trackerBlockingRulesJSON.data(using: .utf8))
        let parsed = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        #expect((parsed?.count ?? 0) >= 2)

        #expect(PrivacySecurityManager.isTrustedBridgeOrigin(isMainFrame: true, scheme: "https", host: "web.whatsapp.com") == true)
        #expect(PrivacySecurityManager.isTrustedBridgeOrigin(isMainFrame: false, scheme: "https", host: "web.whatsapp.com") == false)
        #expect(PrivacySecurityManager.isTrustedBridgeOrigin(isMainFrame: true, scheme: "http", host: "web.whatsapp.com") == false)
        #expect(PrivacySecurityManager.isTrustedBridgeOrigin(isMainFrame: true, scheme: "https", host: "evil.com") == false)
    }

    @Test("ResourceLifecycleManager cache pruning excludes cookies, localStorage, and IndexedDB")
    @MainActor
    func cachePruningExcludesLoginData() {
        let types = ResourceLifecycleManager.prunableCacheDataTypes
        #expect(types.contains(WKWebsiteDataTypeDiskCache))
        #expect(types.contains(WKWebsiteDataTypeMemoryCache))
        #expect(!types.contains(WKWebsiteDataTypeCookies))
        #expect(!types.contains(WKWebsiteDataTypeLocalStorage))
        #expect(!types.contains(WKWebsiteDataTypeIndexedDBDatabases))

        var state = ResourceLifecycleState(userSelectedProfile: .balanced, thermalState: .nominal, isLowPowerModeEnabled: false)
        #expect(state.updateLowPowerMode(true) == true)
        #expect(state.effectiveProfile == .aggressive)
        #expect(state.updateLowPowerMode(false) == true)
        #expect(state.effectiveProfile == .balanced)
    }

    // MARK: - Storage Garbage Collector

    @Test("StorageGarbageCollector protects auth/signal stores and prunes only disposable media stores")
    func storageGCAuthProtectionAndRetention() throws {
        // Protected auth/encryption stores must NEVER be pruned
        #expect(StorageGarbageCollector.isSafeToPruneStore("wawc") == false)
        #expect(StorageGarbageCollector.isSafeToPruneStore("signal-storage") == false)
        #expect(StorageGarbageCollector.isSafeToPruneStore("wawc_db_enc") == false)
        #expect(StorageGarbageCollector.isSafeToPruneStore("session-keys") == false)
        #expect(StorageGarbageCollector.isSafeToPruneStore("model-storage") == false)

        // Disposable sticker/GIF/media cache stores are eligible
        #expect(StorageGarbageCollector.isSafeToPruneStore("lru-media-storage") == true)
        #expect(StorageGarbageCollector.isSafeToPruneStore("sticker-cache") == true)
        #expect(StorageGarbageCollector.isSafeToPruneStore("gif-thumbs") == true)

        // Retention script respects Off vs active days
        #expect(StorageGarbageCollector.makeIndexedDBPruneScript(retentionDays: 0, dryRun: true).isEmpty)
        let dryRunScript = StorageGarbageCollector.makeIndexedDBPruneScript(retentionDays: 14, dryRun: true)
        #expect(dryRunScript.contains("const DRY_RUN = true;"))
        #expect(dryRunScript.contains("PROTECTED"))

        // Temp directory sweep removes stale files and preserves fresh ones
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("protsapp-gc-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let oldFile = tempDir.appendingPathComponent("old.jpg")
        let newFile = tempDir.appendingPathComponent("new.jpg")
        try Data([1, 2, 3]).write(to: oldFile)
        try Data([4, 5, 6]).write(to: newFile)
        let twoHoursAgo = Date().addingTimeInterval(-7200)
        try FileManager.default.setAttributes([.modificationDate: twoHoursAgo], ofItemAtPath: oldFile.path)

        let removed = StorageGarbageCollector.sweepTempMediaDirectory(directory: tempDir, olderThan: 3600)
        #expect(removed == 1)
        #expect(!FileManager.default.fileExists(atPath: oldFile.path))
        #expect(FileManager.default.fileExists(atPath: newFile.path))
    }

    // MARK: - QoL Features Manager

    @Test("QoLFeaturesManager handles Cmd+K, Cmd+1..9, Always-on-Top, and Stealth Mode")
    @MainActor
    func qolFeaturesBehavior() {
        #expect(QoLFeaturesManager.chatSwitchScript(index: 0) == nil)
        #expect(QoLFeaturesManager.chatSwitchScript(index: 10) == nil)
        #expect(QoLFeaturesManager.chatSwitchScript(index: 1)?.contains("rows[0]") == true)
        #expect(QoLFeaturesManager.chatSwitchScript(index: 9)?.contains("rows[8]") == true)

        let searchScript = QoLFeaturesManager.quickSearchScript(query: "Alice")
        #expect(searchScript.contains("\"Alice\""))

        let qol = QoLFeaturesManager()
        #expect(qol.isAlwaysOnTop == false)
        qol.toggleAlwaysOnTop(on: nil)
        #expect(qol.isAlwaysOnTop == true)

        #expect(qol.stealthBlockReadReceipts == false)
        #expect(qol.stealthBlockTypingIndicator == false)
        let stealthScript = QoLFeaturesManager.updateStealthScript(blockReadReceipts: true, blockTypingIndicator: true)
        #expect(stealthScript.contains("blockReadReceipts: true"))
        #expect(stealthScript.contains("blockTypingIndicator: true"))
    }

    // MARK: - ProtsApp Switch & CryptoKit Vault

    @Test("ProtsAppSwitchManager mode transitions, dataStore caching, CryptoKit AES-GCM, and Panic Wipe")
    @MainActor
    func protsAppSwitchAndCryptoVault() throws {
        // CryptoKit AES-GCM VaultMetadata round-trip
        let key = SymmetricKey(size: .bits256)
        let original = VaultMetadata(vaultUUID: UUID(), createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        let encrypted = try VaultMetadata.encrypt(original, using: key)
        let decrypted = try VaultMetadata.decrypt(encrypted, using: key)
        #expect(decrypted == original)

        // Mode cycling & cached WKWebsiteDataStore reuse invariant
        let manager = ProtsAppSwitchManager(vaultUUID: original.vaultUUID)
        #expect(manager.activeMode == .standard)
        #expect(manager.activeMode.nextMode == .ephemeral)
        #expect(ProtsAppSessionMode.ephemeral.nextMode == .encryptedVault)
        #expect(ProtsAppSessionMode.encryptedVault.nextMode == .standard)

        let std1 = manager.dataStore(for: .standard)
        let std2 = manager.dataStore(for: .standard)
        #expect(std1 === std2)

        let eph1 = manager.dataStore(for: .ephemeral)
        let eph2 = manager.dataStore(for: .ephemeral)
        #expect(eph1 === eph2)
        #expect(eph1.isPersistent == false)

        manager.switchToMode(.ephemeral)
        #expect(manager.activeMode == .ephemeral)
        manager.panicWipe()
        #expect(manager.activeMode == .standard)

        // Vault notification preview masking
        let payload = NotificationPayload(title: "Secret Contact", body: "Top secret text")
        let masked = NotificationManager.maskedContent(for: payload, maskPreview: true)
        #expect(masked.title == "ProtsApp")
        #expect(masked.body == "New encrypted message")
        let unmasked = NotificationManager.maskedContent(for: payload, maskPreview: false)
        #expect(unmasked.title == "Secret Contact")

        // Clipboard safe-wipe changeCount check & Cmd+U unread filter
        #expect(PrivacySecurityManager.shouldClearClipboard(currentChangeCount: 10, expectedChangeCount: 10) == true)
        #expect(PrivacySecurityManager.shouldClearClipboard(currentChangeCount: 11, expectedChangeCount: 10) == false)
        #expect(QoLFeaturesManager.unreadFilterToggleScript().contains("unread"))

        // Amethyst mode pill state
        let controls = AmethystWindowControlsView(window: nil)
        controls.updateSessionMode(.standard)
        #expect(controls.modePillLabel.isHidden == true)
        controls.updateSessionMode(.ephemeral)
        #expect(controls.modePillLabel.isHidden == false)
        #expect(controls.modePillLabel.stringValue == "RAM")
        controls.updateSessionMode(.encryptedVault)
        #expect(controls.modePillLabel.stringValue == "VAULT")
    }

    // MARK: - v2 Modules (AI, Scheduler, Themes, Chat Customization, Voice-Note Studio)

    @Test("LocalAIAssistant caps messages at 30, runs local fallback, and respects lock state")
    @MainActor
    func localAIAssistantBehavior() async throws {
        let many = (1...50).map { "Message \($0)" }
        let capped = LocalAIAssistant.capMessages(many)
        #expect(capped.count == 30)
        #expect(capped.first == "Message 21")
        #expect(capped.last == "Message 50")

        let fallback = LocalAIAssistant.generateLocalFallbackSummary(from: [
            "Hey, can you send the report tomorrow?",
            "Thanks, awesome work!"
        ])
        #expect(!fallback.bulletPoints.isEmpty)
        #expect(!fallback.actionItems.isEmpty)
        #expect(fallback.sentimentTag == "Positive")

        let assistant = LocalAIAssistant()
        // Locked state refuses execution
        await assistant.summarize(messages: ["Secret"], isLocked: true, isEphemeralMode: false)
        #expect(assistant.latestSummary == nil)

        // Ephemeral purge clears in-memory state
        await assistant.summarize(messages: ["Hello there?"], isLocked: false, isEphemeralMode: true)
        #expect(assistant.latestSummary != nil)
        assistant.purgeInMemoryState()
        #expect(assistant.latestSummary == nil)

        // Empty conversation handling
        await assistant.summarize(messages: ["   ", ""], isLocked: false, isEphemeralMode: false)
        #expect(assistant.latestSummary == nil)
        #expect(assistant.latestReplies == nil)
        #expect(LocalAIAssistant.generateFallbackReplies(from: []) == nil)

        // Contextual relevance & non-repetition across Casual / Friendly / Professional tones
        let meetingReplies = try #require(LocalAIAssistant.generateFallbackReplies(from: ["Can we meet tomorrow at 3pm?"]))
        #expect(meetingReplies.areAllDistinct == true)
        #expect(!meetingReplies.casual.lowercased().contains("got it"))

        let fileReplies = try #require(LocalAIAssistant.generateFallbackReplies(from: ["Please send the Q3 report link"]))
        #expect(fileReplies.areAllDistinct == true)
        #expect(fileReplies != meetingReplies)

        // Model reply parser validates 3 distinct labeled drafts
        let parsed = LocalAIAssistant.parseModelReplies(from: """
        CASUAL: Sure, 3pm tomorrow works!
        FRIENDLY: Tomorrow at 3pm sounds great, see you then!
        PROFESSIONAL: I confirm my availability for tomorrow at 3:00 PM.
        """)
        #expect(parsed?.areAllDistinct == true)
    }

    @Test("MessageScheduler SQLite WAL persistence, due ordering, cancellation, and Ephemeral RAM isolation")
    @MainActor
    func messageSchedulerPersistenceAndIsolation() async {
        let tempDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("protsapp-sched-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: tempDB)
            try? FileManager.default.removeItem(atPath: tempDB + "-wal")
            try? FileManager.default.removeItem(atPath: tempDB + "-shm")
        }

        let store = StorageStore(path: tempDB)
        let scheduler = MessageScheduler(storageStore: store)
        let now = Date()

        let m1 = scheduler.scheduleMessage(chatQuery: "Alice", body: "Due now", at: now.addingTimeInterval(-10), mode: .standard)
        let m2 = scheduler.scheduleMessage(chatQuery: "Bob", body: "Future", at: now.addingTimeInterval(3600), mode: .standard)
        let m3 = scheduler.scheduleMessage(chatQuery: "Ghost", body: "RAM only", at: now.addingTimeInterval(600), mode: .ephemeral)
        #expect(m1 != nil && m2 != nil && m3 != nil)

        // Cancel Bob's message
        if let id = m2?.id { scheduler.cancelMessage(id: id) }

        // Process due messages
        let due = scheduler.processDueMessages(now: now, isLocked: false)
        #expect(due.count == 1)
        #expect(due.first?.chatQuery == "Alice")

        // Purge ephemeral messages
        scheduler.purgeEphemeralMessages()
        #expect(scheduler.queue.contains(where: { $0.profileMode == .ephemeral }) == false)
    }

    @Test("ThemeEngine generates CSS for all 5 themes with zero backdrop-filter regressions")
    @MainActor
    func themeEngineAllThemesAndNoBackdropFilter() {
        #expect(ProtsAppTheme.allCases.count == 5)
        for theme in ProtsAppTheme.allCases {
            let css = ThemeEngine.css(for: theme)
            #expect(!css.lowercased().contains("backdrop-filter"))
            if theme == .defaultNative {
                #expect(css.isEmpty)
            } else {
                #expect(!css.isEmpty)
            }
        }

        let engine = ThemeEngine()
        #expect(engine.activeTheme == .defaultNative)
        #expect(engine.cycleTheme() == .oledPitchBlack)
        #expect(engine.cycleTheme() == .amethystCavern)
    }

    @Test("ChatCustomizationManager hashes Vault keys and persists Standard rules")
    @MainActor
    func chatCustomizationVaultHashingAndRules() {
        let stdKey = ChatCustomizationManager.key(forChatTitle: "  Alice  ", isVaultMode: false)
        #expect(stdKey == "alice")

        let vaultKey = ChatCustomizationManager.key(forChatTitle: "Alice", isVaultMode: true)
        #expect(vaultKey.hasPrefix("vault_"))
        #expect(!vaultKey.contains("alice"))

        let manager = ChatCustomizationManager()
        manager.setRule(forChatTitle: "Alice", wallpaperPath: "/tmp/wp.jpg", soundName: "Glass", mode: .standard)
        let fetched = manager.rule(forChatTitle: "Alice", isVaultMode: false)
        #expect(fetched?.customSoundName == "Glass")
        #expect(fetched?.customWallpaperPath == "/tmp/wp.jpg")
    }

    @Test("VoiceNoteStudio clamps playback speed, guards text input shortcuts, and pauses MTKView")
    @MainActor
    func voiceNoteStudioControlsAndMetalPause() {
        #expect(VoiceNoteStudio.clampSpeed(0.5) == 1.0)
        #expect(VoiceNoteStudio.clampSpeed(3.5) == 2.5)
        #expect(VoiceNoteStudio.clampSpeed(1.5) == 1.5)

        #expect(VoiceNoteStudio.shouldHandleSpeedShortcut(isTextInputFocused: true) == false)
        #expect(VoiceNoteStudio.shouldHandleSpeedShortcut(isTextInputFocused: false) == true)

        let studio = VoiceNoteStudio()
        #expect(studio.playbackSpeed == 1.0)
        #expect(studio.stepSpeedUp() == 1.25)
        #expect(studio.stepSpeedUp() == 1.5)
        #expect(studio.resetSpeed() == 1.0)

        let mtk = VoiceWaveformMetalView()
        #expect(mtk.isPaused == true)
        mtk.setAudioPlaying(true)
        #expect(mtk.isPaused == false)
        mtk.setAudioPlaying(false)
        #expect(mtk.isPaused == true)
    }

    // MARK: - V3 Adaptive CapabilityManager, AppIntents, Translation, Quick Reply, Blur & Snippets

    @Test("CapabilityManager resolves tiers across simulated macOS 14/15/26/27 and M1/M3/unknown hardware")
    @MainActor
    func capabilityManagerSimulatedMatrix() {
        func makeEnv(major: Int, chip: AppleSiliconGeneration, fmAvailable: Bool, transAvailable: Bool, locked: Bool = false) -> CapabilityEnvironmentSnapshot {
            let hw = HardwareProfile(
                architecture: "arm64",
                isAppleSilicon: true,
                chipGeneration: chip,
                physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
                cpuCoreCount: 10,
                isMetalAvailable: true,
                isMPSAvailable: true,
                metalDeviceName: "Apple Silicon GPU",
                recommendedMaxWorkingSetBytes: 8 * 1024 * 1024 * 1024,
                thermalState: .nominal,
                isLowPowerMode: false
            )
            let fw = FrameworkAvailabilityRegistry(
                foundationModelsImported: fmAvailable,
                foundationModelsRuntimeAvailable: fmAvailable,
                translationImported: transAvailable,
                translationOSAvailable: transAvailable,
                appIntentsImported: true,
                metalAvailable: true,
                mpsAvailable: true,
                userNotificationsAvailable: true,
                localAuthenticationAvailable: true,
                avFoundationAvailable: true
            )
            return CapabilityEnvironmentSnapshot(
                osVersion: OperatingSystemVersion(majorVersion: major, minorVersion: 0, patchVersion: 0),
                hardware: hw,
                frameworks: fw,
                sessionMode: .standard,
                isVaultLocked: locked
            )
        }

        let macOS14 = CapabilityManager(snapshot: makeEnv(major: 14, chip: .m1, fmAvailable: false, transAvailable: false))
        #expect(macOS14.currentCompatibilityTier == .tier1Core)
        #expect(macOS14.capability(for: .onDeviceTranslation)?.state == .requiresNewerOS)
        #expect(macOS14.unavailableReason(for: .onDeviceTranslation)?.contains("macOS 15") == true)

        let macOS15 = CapabilityManager(snapshot: makeEnv(major: 15, chip: .m2, fmAvailable: false, transAvailable: true))
        #expect(macOS15.currentCompatibilityTier == .tier2ModernMacOS)
        #expect(macOS15.isAvailable(.onDeviceTranslation) == true)

        let macOS26 = CapabilityManager(snapshot: makeEnv(major: 26, chip: .m1, fmAvailable: true, transAvailable: true))
        #expect(macOS26.currentCompatibilityTier == .tier3AppleIntelligence)
        #expect(macOS26.capability(for: .localAppleIntelligence)?.state == .available)

        let macOS27M3 = CapabilityManager(snapshot: makeEnv(major: 27, chip: .m3OrNewer, fmAvailable: true, transAvailable: true))
        #expect(macOS27M3.currentCompatibilityTier == .tier4NextGen)

        let lockedVault = CapabilityManager(snapshot: makeEnv(major: 27, chip: .unknown, fmAvailable: true, transAvailable: true, locked: true))
        #expect(lockedVault.capability(for: .notificationQuickReply)?.state == .disabledByPrivacyMode)
        #expect(CapabilityManager.parseChipGeneration(brandString: "Unknown CPU") == .unknown)
    }

    @Test("ProtsAppIntentBridge validates parameters, rejects locked Vault & Ephemeral, and guards Panic Wipe")
    @MainActor
    func appIntentsValidationAndPrivacyGuards() {
        let bridge = ProtsAppIntentBridge()

        #expect(throws: ProtsAppIntentError.confirmationRequired) {
            try bridge.executePanicWipe(confirmed: false)
        }
        #expect(throws: ProtsAppIntentError.vaultLocked) {
            try bridge.executeSummarizeActiveChat(isVaultLocked: true)
        }
        #expect(throws: ProtsAppIntentError.ephemeralRestricted) {
            _ = try bridge.executeScheduleMessage(
                chatQuery: "Alice",
                body: "Hi",
                delayMinutes: 10,
                isVaultLocked: false,
                activeMode: .ephemeral
            )
        }
        #expect(throws: ProtsAppIntentError.invalidParameter("Chat name cannot be empty.")) {
            _ = try bridge.executeScheduleMessage(
                chatQuery: "   ",
                body: "Hi",
                delayMinutes: 10,
                isVaultLocked: false,
                activeMode: .standard
            )
        }
    }

    @Test("TranslationManager normalizes language codes and enforces OS/Vault guards")
    @MainActor
    func translationManagerGuards() {
        #expect(TranslationManager.normalizeLanguageCode("en_US") == "en")
        #expect(TranslationManager.normalizeLanguageCode("es-MX") == "es")
        #expect(TranslationManager.normalizeLanguageCode("   ") == "en")

        let manager = TranslationManager()
        let locked = manager.prepareTranslation(text: "Hola", isVaultLocked: true, isEphemeralMode: false, osMajorVersion: 27)
        #expect(locked.isAvailable == false)
        #expect(locked.statusMessage.contains("locked"))

        let oldOS = manager.prepareTranslation(text: "Hola", isVaultLocked: false, isEphemeralMode: false, osMajorVersion: 14)
        #expect(oldOS.isAvailable == false)
        #expect(oldOS.statusMessage.contains("macOS 15"))
    }

    @Test("NotificationManager registers Quick Reply category and enforces privacy restrictions")
    func notificationQuickReplyCategoryAndGuards() {
        let category = NotificationManager.makeMessageNotificationCategory()
        #expect(category.identifier == NotificationManager.messageCategoryIdentifier)
        #expect(category.actions.count == 2)
        #expect(category.actions.first?.identifier == NotificationManager.quickReplyActionIdentifier)

        #expect(NotificationManager.canUseQuickReply(isVaultLocked: false, sessionMode: .standard) == true)
        #expect(NotificationManager.canUseQuickReply(isVaultLocked: true, sessionMode: .encryptedVault) == false)
        #expect(NotificationManager.canUseQuickReply(isVaultLocked: false, sessionMode: .ephemeral) == false)
    }

    @Test("PrivacyBlurShield generates all 3 blur modes, declutter CSS, and restores cleanly on Off")
    func privacyBlurShieldModesAndDeclutter() {
        let off = PrivacyBlurShield.css(blurMode: .off, declutter: UIDeclutterSettings())
        #expect(off.isEmpty)

        for mode in [PrivacyBlurMode.blurPreviewsOnly, .blurNamesAndAvatars, .fullChatBlur] {
            let css = PrivacyBlurShield.css(blurMode: mode, declutter: UIDeclutterSettings())
            #expect(css.contains("filter: blur("))
            #expect(css.contains(":hover"))
            #expect(!css.lowercased().contains("backdrop-filter"))
        }

        let decluttered = PrivacyBlurShield.css(
            blurMode: .off,
            declutter: UIDeclutterSettings(hideMetaAI: true, hideChannels: true, hideStatusRings: true)
        )
        #expect(decluttered.contains("Meta AI"))
        #expect(decluttered.contains("Channels"))
        #expect(decluttered.contains("Status"))
    }

    @Test("SnippetAndDropManager matches slash commands without interfering with @mentions and validates files")
    @MainActor
    func snippetMatchingAndFileValidation() throws {
        let manager = SnippetAndDropManager()
        #expect(SnippetAndDropManager.matchSlashCommand(in: "/shrug", snippets: manager.snippets)?.expansion == "¯\\_(ツ)_/¯")
        #expect(SnippetAndDropManager.matchSlashCommand(in: "/check", snippets: manager.snippets)?.expansion == "✅")
        #expect(SnippetAndDropManager.matchSlashCommand(in: "@alice", snippets: manager.snippets) == nil)
        #expect(SnippetAndDropManager.matchSlashCommand(in: "hello /shrug", snippets: manager.snippets) == nil)

        let nonexistent = URL(fileURLWithPath: "/tmp/protsapp-does-not-exist-\(UUID().uuidString).png")
        #expect(SnippetAndDropManager.validateProcessedFile(at: nonexistent) == false)

        let validFile = FileManager.default.temporaryDirectory.appendingPathComponent("protsapp-valid-\(UUID().uuidString).txt")
        try Data("ok".utf8).write(to: validFile)
        defer { try? FileManager.default.removeItem(at: validFile) }
        #expect(SnippetAndDropManager.validateProcessedFile(at: validFile) == true)
    }

    // MARK: - V3.5 Modules (Vision OCR, Offline Outbox, Quick-Peek, Encrypted Export, VIP CRM)

    @Test("OfflineOutboxManager enforces FIFO order, SQLite WAL persistence, and Ephemeral RAM isolation")
    @MainActor
    func offlineOutboxFIFOAndIsolation() async {
        let tempDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("protsapp-outbox-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: tempDB)
            try? FileManager.default.removeItem(atPath: tempDB + "-wal")
            try? FileManager.default.removeItem(atPath: tempDB + "-shm")
        }

        let store = StorageStore(path: tempDB)
        let outbox = OfflineOutboxManager(storageStore: store, startMonitoring: false)
        outbox.handleNetworkStatusChange(isOnline: false)

        _ = outbox.enqueue(chatTitle: "Alice", body: "First", mode: .standard)
        _ = outbox.enqueue(chatTitle: "Alice", body: "Second", mode: .standard)
        _ = outbox.enqueue(chatTitle: "Ghost", body: "Ephemeral", mode: .ephemeral)
        #expect(outbox.pendingCount == 3)

        outbox.purgeEphemeralItems()
        #expect(outbox.pendingCount == 2)

        // While locked, network recovery does not dispatch
        outbox.isUnlockedProvider = { false }
        outbox.handleNetworkStatusChange(isOnline: true)
        #expect(outbox.drainQueuedFIFO(isUnlocked: false).isEmpty)
        #expect(outbox.pendingCount == 2)

        // When online and unlocked, drains strictly in FIFO order
        let flushed = outbox.drainQueuedFIFO(isUnlocked: true)
        #expect(flushed.map(\.messageBody) == ["First", "Second"])
        #expect(outbox.pendingCount == 0)
    }

    @Test("ChatExportVault encrypts/decrypts .protsvault with AES-GCM + HKDF and formats Markdown/HTML")
    func chatExportVaultCryptoAndFormatting() throws {
        let messages = [
            ExportedChatMessage(sender: "Alice", text: "Meet at 5 <urgent>", timestamp: "14:00")
        ]
        let md = ChatExportVault.formatMarkdown(chatTitle: "Project", messages: messages)
        #expect(md.contains("# Project"))
        #expect(md.contains("**Alice**"))

        let html = ChatExportVault.formatHTML(chatTitle: "Project", messages: messages)
        #expect(html.contains("&lt;urgent&gt;"))

        let payload = Data(md.utf8)
        let encrypted = try ChatExportVault.encryptArchive(plaintext: payload, passphrase: "strong-passphrase-123")
        let decrypted = try ChatExportVault.decryptArchive(archiveData: encrypted, passphrase: "strong-passphrase-123")
        #expect(decrypted == payload)

        #expect(throws: ChatExportError.decryptionFailed) {
            _ = try ChatExportVault.decryptArchive(archiveData: encrypted, passphrase: "wrong-passphrase")
        }
    }

    @Test("ContactCRMManager handles VIP flags, Vault SHA-256 hashing, and Ephemeral purge")
    @MainActor
    func contactCRMVaultAndVIP() {
        let vaultKey = ContactCRMManager.key(forContact: "Alice", isVaultMode: true)
        #expect(vaultKey.hasPrefix("vault_"))
        #expect(!vaultKey.contains("alice"))

        let crm = ContactCRMManager()
        _ = crm.upsertRecord(forContact: "Alice", notes: "CEO", tags: "work", isVIP: true, mode: .standard)
        #expect(crm.isVIP(contact: "Alice", isVaultMode: false) == true)
        #expect(crm.vipCount == 1)

        crm.purgeInMemoryRecords()
        #expect(crm.vipCount == 0)
    }

    @Test("VisionOCRService normalizes text and QuickPeekDrawer matches hotkeys & Vault guard")
    func visionOCRAndQuickPeekGuards() {
        let normalized = VisionOCRService.normalizeOCRText(["  Line 1  ", "", "   ", "Line 2"])
        #expect(normalized == "Line 1\nLine 2")

        #expect(QuickPeekDrawer.matchesHotkey(keyCode: 49, modifiers: .option, hotkey: .optionSpace) == true)
        #expect(QuickPeekDrawer.matchesHotkey(keyCode: 49, modifiers: [.command, .shift], hotkey: .cmdShiftSpace) == true)
        #expect(QuickPeekDrawer.matchesHotkey(keyCode: 40, modifiers: .option, hotkey: .optionSpace) == false)
        #expect(QuickPeekDrawer.shouldPresentLockScreenOnSummon(isVaultLocked: true) == true)
    }

    @Test("CapabilityManager registers all V3.5 feature entries")
    @MainActor
    func capabilityManagerIncludesV35Features() {
        let cap = CapabilityManager()
        #expect(cap.capability(for: .visionOCR) != nil)
        #expect(cap.capability(for: .offlineOutbox) != nil)
        #expect(cap.capability(for: .encryptedChatExport) != nil)
        #expect(cap.capability(for: .vipContactCRM) != nil)
    }

    // MARK: - V4 / 1.0 Hardware Efficiency & Safety Regression Tests

    @Test("BoundedRingBuffer enforces <= 64 capacity cap and O(1) memory bounds")
    func boundedRingBufferCapEnforcement() {
        var buffer = BoundedRingBuffer<Int>(capacity: 128) // clamped to 64
        #expect(buffer.capacity == 64)
        for i in 1...100 {
            buffer.append(i)
        }
        #expect(buffer.count == 64)
        #expect(buffer.elements.first == 37)
        #expect(buffer.elements.last == 100)

        buffer.trimTo(maxCount: 10)
        #expect(buffer.count == 10)
        #expect(buffer.elements.first == 91)
    }

    @Test("MemoryCompactor creates Spotlight-excluded scratch directory with .metadata_never_index")
    func memoryCompactorScratchDirectoryHygiene() {
        let customDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("protsapp-scratch-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: customDir) }

        let resolved = MemoryCompactor.ensureCleanScratchDirectory(at: customDir)
        let marker = resolved.appendingPathComponent(".metadata_never_index")
        #expect(FileManager.default.fileExists(atPath: marker.path) == true)
    }

    @Test("StorageStore enforces SSD-friendly WAL pragmas, write coalescing, and passive checkpoint")
    func storageStoreV4PragmasAndCoalescing() async {
        let tempDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("protsapp-v4-sql-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: tempDB)
            try? FileManager.default.removeItem(atPath: tempDB + "-wal")
            try? FileManager.default.removeItem(atPath: tempDB + "-shm")
        }

        let store = StorageStore(path: tempDB)
        #expect(await store.journalMode() == "wal")
        #expect(await store.pragmaInt("synchronous") == 1)  // NORMAL
        #expect(await store.pragmaInt("temp_store") == 2)   // MEMORY

        // Unchanged preference write is coalesced (returns false on second identical write)
        #expect(await store.setPreference("balanced", forKey: "perf") == true)
        #expect(await store.setPreference("balanced", forKey: "perf") == false)
        #expect(await store.setPreference("aggressive", forKey: "perf") == true)

        await store.passiveCheckpoint()
        let sizes = await store.databaseFileSizes()
        #expect(sizes.dbBytes > 0)
    }

    @Test("MetalAccelerator reuses shared MPS Lanczos kernel when Metal/MPS is available")
    func metalAcceleratorReusableKernel() async {
        let accelerator = MetalAccelerator()
        if accelerator.capabilities.isMPSAvailable {
            #expect(await accelerator.hasReusableLanczosKernel() == true)
        }
    }

    // MARK: - Recovery & Application State Transitions

    @Test("Recovery controller prevents infinite recovery loops")
    func recoveryControllerPreventsInfiniteLoops() {
        var recovery = RecoveryController(maxRecoveriesInWindow: 2, windowSeconds: 60)
        let t0 = Date(timeIntervalSince1970: 5000)

        #expect(recovery.shouldAttemptRecovery(now: t0) == true)
        #expect(recovery.shouldAttemptRecovery(now: t0.addingTimeInterval(10)) == true)
        #expect(recovery.shouldAttemptRecovery(now: t0.addingTimeInterval(20)) == false)
        #expect(recovery.shouldAttemptRecovery(now: t0.addingTimeInterval(75)) == true)

        recovery.recordSuccessfulLoad()
        #expect(recovery.recentRecoveryCount == 0)
    }

    @Test("AppDelegate lifecycle and WebKitCoordinator state transitions")
    @MainActor
    func appDelegateLifecycleAndState() {
        let delegate = AppDelegate()
        #expect(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared) == false)
        #expect(delegate.coordinator.state == .loading)
        #expect(delegate.coordinator.isInspectorEnabled == false)

        delegate.coordinator.toggleWebInspector()
        #expect(delegate.coordinator.isInspectorEnabled == true)
        #expect(delegate.coordinator.webView.isInspectable == true)
    }
}
