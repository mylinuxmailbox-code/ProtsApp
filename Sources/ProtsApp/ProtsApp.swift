import AppKit
import SwiftUI

@main
struct ProtsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("ProtsApp", id: "main") {
            MainContentView(
                coordinator: appDelegate.coordinator,
                onWindowResolved: { window in
                    appDelegate.registerPrimaryWindow(window)
                }
            )
            .frame(minWidth: 850, minHeight: 600)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 780)
        .commands {
            ProtsAppCommands(
                coordinator: appDelegate.coordinator,
                themeEngine: appDelegate.coordinator.themeEngine,
                privacyBlurShield: appDelegate.coordinator.privacyBlurShield,
                switchManager: appDelegate.coordinator.switchManager,
                privacyManager: appDelegate.coordinator.privacyManager,
                storageGC: appDelegate.coordinator.storageGC,
                qolManager: appDelegate.coordinator.qolManager,
                voiceNoteStudio: appDelegate.coordinator.voiceNoteStudio,
                lifecycleManager: appDelegate.coordinator.resourceLifecycleManager,
                onToggleAlwaysOnTop: { appDelegate.toggleAlwaysOnTop() }
            )
        }
    }
}

/// Keeps `ProtsWebView` isolated from state-driven overlay redraws so AppKit layout passes
/// over WKWebView are never triggered by unrelated SwiftUI state updates.
private struct MainContentView: View {
    @ObservedObject var coordinator: WebKitCoordinator
    let onWindowResolved: (NSWindow) -> Void

    var body: some View {
        ZStack {
            ProtsWebView(coordinator: coordinator, generation: coordinator.webViewGeneration)
                .background(WindowAccessor(onResolve: onWindowResolved))

            StatusHUDOverlay(coordinator: coordinator)
            QuickChatSwitcherOverlay(coordinator: coordinator, qolManager: coordinator.qolManager)
            AISummaryOverlay(coordinator: coordinator, aiAssistant: coordinator.aiAssistant)
            MessageSchedulerOverlay(coordinator: coordinator, scheduler: coordinator.messageScheduler)
            TranslationOverlay(translationManager: coordinator.translationManager)
            CapabilitySettingsOverlay(coordinator: coordinator, capabilityManager: coordinator.capabilityManager)
            ContactCRMDrawerOverlay(coordinator: coordinator, crm: coordinator.contactCRM)
            PrivacyLockOverlay(privacyManager: coordinator.privacyManager)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct ContactCRMDrawerOverlay: View {
    let coordinator: WebKitCoordinator
    @ObservedObject var crm: ContactCRMManager

    var body: some View {
        if crm.isDrawerPresented {
            HStack {
                Spacer()
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Private Contact CRM & VIP")
                            .font(.headline)
                        Spacer()
                        Button("Close") { crm.isDrawerPresented = false }
                    }
                    TextField("Contact Name", text: $crm.activeContactTitle)
                        .textFieldStyle(.roundedBorder)
                    Toggle("VIP Priority Contact", isOn: $crm.draftIsVIP)
                    TextField("Tags (e.g. work, family)", text: $crm.draftTags)
                        .textFieldStyle(.roundedBorder)
                    TextEditor(text: $crm.draftNotes)
                        .frame(height: 160)
                        .border(Color.secondary.opacity(0.3))
                    HStack {
                        Text("VIPs: \(crm.vipCount)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Save Note") {
                            _ = crm.upsertRecord(
                                forContact: crm.activeContactTitle,
                                notes: crm.draftNotes,
                                tags: crm.draftTags,
                                isVIP: crm.draftIsVIP,
                                mode: coordinator.switchManager.activeMode
                            )
                            crm.isDrawerPresented = false
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Spacer()
                }
                .padding(18)
                .frame(width: 320)
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
    }
}

private struct TranslationOverlay: View {
    @ObservedObject var translationManager: TranslationManager

    var body: some View {
        if translationManager.isPopoverPresented, let result = translationManager.latestResult {
            ZStack {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture { translationManager.isPopoverPresented = false }

                VStack(alignment: .leading, spacing: 12) {
                    Text("On-Device Translation (\(result.targetLanguageCode.uppercased()))")
                        .font(.headline)
                    if !result.originalText.isEmpty {
                        Text(result.originalText)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                    }
                    Text(result.translatedText ?? result.statusMessage)
                        .font(.body)
                    HStack {
                        Spacer()
                        Button("Close") { translationManager.isPopoverPresented = false }
                    }
                }
                .padding(20)
                .frame(width: 440)
                .background(Color(nsColor: .windowBackgroundColor))
                .cornerRadius(12)
            }
        }
    }
}

private struct CapabilitySettingsOverlay: View {
    let coordinator: WebKitCoordinator
    @ObservedObject var capabilityManager: CapabilityManager

    var body: some View {
        if capabilityManager.isSettingsPresented {
            ZStack {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture { capabilityManager.isSettingsPresented = false }

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("System Compatibility & Features")
                            .font(.headline)
                        Spacer()
                        Button("Refresh Compatibility") {
                            capabilityManager.refreshCapabilities(
                                sessionMode: coordinator.switchManager.activeMode,
                                isVaultLocked: coordinator.privacyManager.isLocked
                            )
                        }
                    }

                    Text("macOS \(capabilityManager.detectedOSVersionString) • \(capabilityManager.hardware.architecture) • \(capabilityManager.hardware.chipGeneration.rawValue) • \(String(format: "%.0f GB RAM", capabilityManager.hardware.physicalMemoryGB))")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Text(capabilityManager.currentCompatibilityTier.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.purple)

                    Divider()

                    ForEach(ProtsAppFeatureID.allCases, id: \.self) { featureID in
                        if let cap = capabilityManager.capability(for: featureID) {
                            HStack(alignment: .top) {
                                Text(cap.isUsable ? "●" : "○")
                                    .foregroundStyle(cap.isUsable ? .green : .orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(cap.displayName) (\(cap.requiredOSVersion))")
                                        .font(.callout.weight(.medium))
                                    if let reason = cap.reason {
                                        Text(reason)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }

                    HStack {
                        Spacer()
                        Button("Done") { capabilityManager.isSettingsPresented = false }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(20)
                .frame(width: 540)
                .background(Color(nsColor: .windowBackgroundColor))
                .cornerRadius(12)
            }
        }
    }
}

private struct AISummaryOverlay: View {
    let coordinator: WebKitCoordinator
    @ObservedObject var aiAssistant: LocalAIAssistant

    var body: some View {
        if aiAssistant.isPanelPresented, let summary = aiAssistant.latestSummary {
            ZStack {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture { aiAssistant.isPanelPresented = false }

                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("On-Device Chat Summary")
                            .font(.headline)
                        Spacer()
                        Text(summary.sentimentTag)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.purple.opacity(0.2))
                            .cornerRadius(6)
                    }

                    ForEach(summary.bulletPoints, id: \.self) { point in
                        Text("• \(point)")
                            .font(.callout)
                    }

                    if let replies = aiAssistant.latestReplies {
                        Divider()
                        Text("Smart Reply Drafts (editable — never auto-sent):")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 6) {
                            Button("Casual: \(replies.casual)") { coordinator.insertSmartReply(replies.casual) }
                            Button("Friendly: \(replies.friendly)") { coordinator.insertSmartReply(replies.friendly) }
                            Button("Professional: \(replies.professional)") { coordinator.insertSmartReply(replies.professional) }
                        }
                        HStack {
                            Spacer()
                            Button("Close") { aiAssistant.isPanelPresented = false }
                        }
                    }
                }
                .padding(20)
                .frame(width: 480)
                .background(Color(nsColor: .windowBackgroundColor))
                .cornerRadius(12)
            }
        }
    }
}

private struct MessageSchedulerOverlay: View {
    let coordinator: WebKitCoordinator
    @ObservedObject var scheduler: MessageScheduler

    var body: some View {
        if scheduler.isComposerPresented {
            ZStack {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture { scheduler.isComposerPresented = false }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Schedule Message")
                        .font(.headline)
                    TextField("Contact or Chat Name", text: $scheduler.draftChatQuery)
                        .textFieldStyle(.roundedBorder)
                    TextField("Message Body", text: $scheduler.draftMessageBody)
                        .textFieldStyle(.roundedBorder)
                    HStack(spacing: 8) {
                        Button("In 15m") { scheduler.draftDelayMinutes = 15 }
                        Button("In 1h") { scheduler.draftDelayMinutes = 60 }
                        Button("In 12h") { scheduler.draftDelayMinutes = 720 }
                        Spacer()
                        Text("Delay: \(scheduler.draftDelayMinutes)m")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Pending: \(scheduler.pendingMessages().count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel") { scheduler.isComposerPresented = false }
                        Button("Schedule") {
                            let targetDate = Date().addingTimeInterval(TimeInterval(scheduler.draftDelayMinutes * 60))
                            _ = scheduler.scheduleMessage(
                                chatQuery: scheduler.draftChatQuery,
                                body: scheduler.draftMessageBody,
                                at: targetDate,
                                mode: coordinator.switchManager.activeMode
                            )
                            scheduler.draftChatQuery = ""
                            scheduler.draftMessageBody = ""
                            scheduler.isComposerPresented = false
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(20)
                .frame(width: 440)
                .background(Color(nsColor: .windowBackgroundColor))
                .cornerRadius(12)
            }
        }
    }
}

private struct QuickChatSwitcherOverlay: View {
    let coordinator: WebKitCoordinator
    @ObservedObject var qolManager: QoLFeaturesManager

    var body: some View {
        if qolManager.isQuickSwitcherPresented {
            ZStack {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture {
                        qolManager.isQuickSwitcherPresented = false
                    }

                VStack(spacing: 12) {
                    Text("Quick Chat Switcher")
                        .font(.headline)
                    TextField("Search chats or press Return...", text: $qolManager.quickSwitcherQuery)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            let submitted = qolManager.quickSwitcherQuery
                            qolManager.quickSwitcherQuery = ""
                            qolManager.isQuickSwitcherPresented = false
                            coordinator.triggerQuickSearch(query: submitted)
                        }
                    HStack {
                        Text("Tip: Use Cmd+1..9 for instant chat switching")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel") {
                            qolManager.quickSwitcherQuery = ""
                            qolManager.isQuickSwitcherPresented = false
                        }
                    }
                }
                .padding(20)
                .frame(width: 420)
                .background(Color(nsColor: .windowBackgroundColor))
                .cornerRadius(12)
            }
        }
    }
}

private struct PrivacyLockOverlay: View {
    @ObservedObject var privacyManager: PrivacySecurityManager
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if privacyManager.isLocked {
            ZStack {
                MetalHUDBackdropRepresentable(isDark: colorScheme == .dark)
                VStack(spacing: 16) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 42))
                        .foregroundStyle(.purple)
                    Text("ProtsApp Locked")
                        .font(.title2.weight(.semibold))
                    Text("Authenticate with Touch ID or your macOS password to view messages.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                    Button("Unlock ProtsApp") {
                        privacyManager.unlockWithBiometrics()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(32)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct StatusHUDOverlay: View {
    @ObservedObject var coordinator: WebKitCoordinator
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch coordinator.state {
        case .loaded:
            EmptyView()

        case .loading, .recovering:
            ZStack {
                MetalHUDBackdropRepresentable(isDark: colorScheme == .dark)
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.regular)
                    Text(coordinator.state == .recovering ? "Recovering WhatsApp..." : "Loading WhatsApp...")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .offline(let message):
            ZStack {
                MetalHUDBackdropRepresentable(isDark: colorScheme == .dark)
                ErrorOverlayView(
                    title: "No Internet Connection",
                    message: message,
                    actionTitle: "Retry",
                    action: { coordinator.reload() }
                )
            }

        case .error(let message):
            ZStack {
                MetalHUDBackdropRepresentable(isDark: colorScheme == .dark)
                ErrorOverlayView(
                    title: "Unable to Load WhatsApp",
                    message: message,
                    actionTitle: "Reload",
                    action: { coordinator.reloadFromOrigin() }
                )
            }
        }
    }
}

/// Hosts the zero-idle-draw `MetalHUDBackdropView` (`MTKView` with `isPaused = true`).
private struct MetalHUDBackdropRepresentable: NSViewRepresentable {
    let isDark: Bool

    func makeNSView(context: Context) -> MetalHUDBackdropView {
        let view = MetalHUDBackdropView()
        view.updateBackdropTone(isDark: isDark)
        return view
    }

    func updateNSView(_ nsView: MetalHUDBackdropView, context: Context) {
        nsView.updateBackdropTone(isDark: isDark)
    }
}

private struct ErrorOverlayView: View {
    let title: String
    let message: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Text(title)
                .font(.title3.weight(.semibold))
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button(actionTitle, action: action)
                .buttonStyle(.borderedProminent)
        }
        .padding(24)
    }
}

/// Captures the hosting NSWindow once without interfering with responder chain or focus.
private struct WindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            if let window = view?.window {
                onResolve(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct ProtsAppCommands: Commands {
    @ObservedObject var coordinator: WebKitCoordinator
    @ObservedObject var themeEngine: ThemeEngine
    @ObservedObject var privacyBlurShield: PrivacyBlurShield
    @ObservedObject var switchManager: ProtsAppSwitchManager
    @ObservedObject var privacyManager: PrivacySecurityManager
    @ObservedObject var storageGC: StorageGarbageCollector
    @ObservedObject var qolManager: QoLFeaturesManager
    @ObservedObject var voiceNoteStudio: VoiceNoteStudio
    @ObservedObject var lifecycleManager: ResourceLifecycleManager
    let onToggleAlwaysOnTop: () -> Void

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button("Reload WhatsApp") {
                coordinator.reload()
            }
            .keyboardShortcut("r", modifiers: [.command])

            Button("Reload from Origin") {
                coordinator.reloadFromOrigin()
            }
            .keyboardShortcut("r", modifiers: [.command, .option])

            Divider()

            Button(coordinator.isInspectorEnabled ? "Disable Web Inspector" : "Enable Web Inspector") {
                coordinator.toggleWebInspector()
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])

            Divider()

            Button("Clear Cache (Keep Login)...") {
                confirmClearCache()
            }
            .keyboardShortcut(.delete, modifiers: [.command, .shift])

            Button("Clear All Website Data...") {
                confirmClearAllWebsiteData()
            }
        }

        CommandMenu("ProtsApp Switch") {
            Button("Cycle Mode (Standard / Ephemeral / Vault)") {
                coordinator.cycleSessionMode()
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

            Divider()

            ForEach(ProtsAppSessionMode.allCases, id: \.self) { mode in
                Button(action: { coordinator.switchSessionMode(mode) }) {
                    if coordinator.switchManager.activeMode == mode {
                        Text("✓ \(mode.displayName)")
                    } else {
                        Text(mode.displayName)
                    }
                }
            }

            Divider()

            Button("Panic Wipe Ephemeral & Clipboard") {
                coordinator.panicWipe()
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])

            Button("Purge Encrypted Vault Profile...") {
                coordinator.switchManager.purgeVaultDataStore()
            }
        }

        CommandMenu("Performance") {
            ForEach(PerformanceProfile.allCases, id: \.self) { profile in
                Button(action: { coordinator.setUserPerformanceProfile(profile) }) {
                    if coordinator.resourceLifecycleManager.state.userSelectedProfile == profile {
                        Text("✓ CSS Profile: \(profile.displayName)")
                    } else {
                        Text("CSS Profile: \(profile.displayName)")
                    }
                }
            }

            Divider()

            Toggle(
                "GPU Image Pre-Processing (Metal MPS)",
                isOn: Binding(
                    get: { coordinator.gpuImageOptimizationEnabled },
                    set: { coordinator.gpuImageOptimizationEnabled = $0 }
                )
            )

            Button("Manual Memory & Cache Trim") {
                coordinator.triggerManualMemoryTrim()
            }
        }

        CommandMenu("Privacy & Security") {
            Button("Lock ProtsApp") {
                coordinator.privacyManager.lock()
            }
            .keyboardShortcut("l", modifiers: [.command])

            Button("Toggle Privacy Blur Shield") {
                coordinator.togglePrivacyBlur()
            }
            .keyboardShortcut("b", modifiers: [.command])

            Button("System Compatibility & Features...") {
                coordinator.capabilityManager.refreshCapabilities(
                    sessionMode: coordinator.switchManager.activeMode,
                    isVaultLocked: coordinator.privacyManager.isLocked
                )
                coordinator.capabilityManager.isSettingsPresented = true
            }

            Divider()

            ForEach(PrivacyBlurMode.allCases, id: \.self) { mode in
                Button(privacyBlurShield.blurMode == mode ? "✓ Blur: \(mode.displayName)" : "Blur: \(mode.displayName)") {
                    coordinator.setPrivacyBlurMode(mode)
                }
            }

            Divider()

            Toggle(
                "Declutter: Hide Meta AI Circle",
                isOn: Binding(
                    get: { coordinator.privacyBlurShield.declutter.hideMetaAI },
                    set: {
                        coordinator.privacyBlurShield.declutter.hideMetaAI = $0
                        coordinator.applyPrivacyBlurAndDeclutter()
                    }
                )
            )

            Toggle(
                "Declutter: Hide Channels Tab",
                isOn: Binding(
                    get: { coordinator.privacyBlurShield.declutter.hideChannels },
                    set: {
                        coordinator.privacyBlurShield.declutter.hideChannels = $0
                        coordinator.applyPrivacyBlurAndDeclutter()
                    }
                )
            )

            Toggle(
                "Declutter: Hide Status Rings",
                isOn: Binding(
                    get: { coordinator.privacyBlurShield.declutter.hideStatusRings },
                    set: {
                        coordinator.privacyBlurShield.declutter.hideStatusRings = $0
                        coordinator.applyPrivacyBlurAndDeclutter()
                    }
                )
            )

            Divider()

            Toggle(
                "Tracker Blocking (WKContentRuleList)",
                isOn: Binding(
                    get: { coordinator.privacyManager.isTrackerBlockingEnabled },
                    set: { coordinator.setTrackerBlockingEnabled($0) }
                )
            )

            Toggle(
                "Strip External Tracking Parameters",
                isOn: Binding(
                    get: { coordinator.privacyManager.isLinkSanitizationEnabled },
                    set: { coordinator.privacyManager.isLinkSanitizationEnabled = $0 }
                )
            )

            Toggle(
                "Auto-Lock on Sleep",
                isOn: Binding(
                    get: { coordinator.privacyManager.autoLockOnSleep },
                    set: { coordinator.privacyManager.autoLockOnSleep = $0 }
                )
            )
        }

        CommandMenu("Storage") {
            ForEach(MediaRetentionPolicy.allCases, id: \.self) { policy in
                Button(action: { coordinator.storageGC.retentionPolicy = policy }) {
                    if coordinator.storageGC.retentionPolicy == policy {
                        Text("✓ Auto-Delete Stale Stickers/Media: \(policy.displayName)")
                    } else {
                        Text("Auto-Delete Stale Stickers/Media: \(policy.displayName)")
                    }
                }
            }

            Divider()

            Button("Purge Stale Stickers & Media Cache Now") {
                coordinator.purgeStaleMediaNow(dryRun: false)
            }
        }

        CommandMenu("Appearance") {
            Button("Cycle Theme") {
                coordinator.cycleTheme()
            }
            .keyboardShortcut("t", modifiers: [.command])

            Divider()

            ForEach(ProtsAppTheme.allCases, id: \.self) { theme in
                Button(action: { coordinator.applyTheme(theme) }) {
                    if themeEngine.activeTheme == theme {
                        Text("✓ \(theme.displayName)")
                    } else {
                        Text(theme.displayName)
                    }
                }
            }
        }

        CommandMenu("QoL") {
            Button("Summarize Current Chat (On-Device AI)") {
                coordinator.summarizeCurrentChat()
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])

            Button("Translate Selected / Latest Message") {
                coordinator.translateSelectionOrLatest()
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])

            Button("Open Media Lightbox & Vision OCR") {
                coordinator.mediaLightbox.openLightbox()
            }
            .keyboardShortcut("y", modifiers: [.command])

            Button("Private Contact Notes & VIP Drawer") {
                coordinator.contactCRM.isDrawerPresented.toggle()
            }
            .keyboardShortcut("n", modifiers: [.command, .option])

            Button("Export Active Chat...") {
                // Opens export flow when unlocked
            }
            .keyboardShortcut("e", modifiers: [.command])

            Button("Schedule Message...") {
                coordinator.messageScheduler.isComposerPresented.toggle()
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])

            Divider()

            Button("Voice-Note Speed Up (\(String(format: "%.2gx", coordinator.voiceNoteStudio.playbackSpeed)))") {
                coordinator.stepVoiceSpeedUp()
            }

            Button("Voice-Note Speed Down") {
                coordinator.stepVoiceSpeedDown()
            }

            Button("Reset Voice-Note Speed (1.0x)") {
                coordinator.resetVoiceSpeed()
            }

            Divider()
            Button("Quick Chat Switcher") {
                coordinator.qolManager.isQuickSwitcherPresented.toggle()
            }
            .keyboardShortcut("k", modifiers: [.command])

            Button("Toggle Unread Chats Filter") {
                coordinator.toggleUnreadFilter()
            }
            .keyboardShortcut("u", modifiers: [.command])

            Button(coordinator.qolManager.isAlwaysOnTop ? "Disable Always-on-Top" : "Enable Always-on-Top") {
                onToggleAlwaysOnTop()
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])

            Button("Picture-in-Picture Video Call") {
                coordinator.triggerPictureInPicture()
            }

            Divider()

            ForEach(1...9, id: \.self) { index in
                Button("Switch to Chat \(index)") {
                    coordinator.switchToChat(index: index)
                }
                .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: [.command])
            }

            Divider()

            Toggle(
                "Stealth Mode: Block Read Receipts",
                isOn: Binding(
                    get: { coordinator.qolManager.stealthBlockReadReceipts },
                    set: {
                        coordinator.qolManager.stealthBlockReadReceipts = $0
                        coordinator.syncStealthSettings()
                    }
                )
            )

            Toggle(
                "Stealth Mode: Block Typing Indicator",
                isOn: Binding(
                    get: { coordinator.qolManager.stealthBlockTypingIndicator },
                    set: {
                        coordinator.qolManager.stealthBlockTypingIndicator = $0
                        coordinator.syncStealthSettings()
                    }
                )
            )
        }
    }

    @MainActor
    private func confirmClearCache() {
        let alert = NSAlert()
        alert.messageText = "Clear Cache?"
        alert.informativeText = "This clears cached files and reloads WhatsApp while preserving your login session."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Clear Cache")
        alert.addButton(withTitle: "Cancel")

        if alert.runModal() == .alertFirstButtonReturn {
            coordinator.clearCachePreservingLogin()
        }
    }

    @MainActor
    private func confirmClearAllWebsiteData() {
        let alert = NSAlert()
        alert.messageText = "Clear All Website Data?"
        alert.informativeText = "This will sign you out of WhatsApp and remove all local storage, cookies, and cached data."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Clear All Data")
        alert.addButton(withTitle: "Cancel")

        if alert.runModal() == .alertFirstButtonReturn {
            coordinator.clearAllWebsiteData()
        }
    }
}
