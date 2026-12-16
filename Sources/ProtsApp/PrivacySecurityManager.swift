import AppKit
import Foundation
import LocalAuthentication
import WebKit

/// Defense-in-depth privacy and security manager for ProtsApp:
/// - Native WKContentRuleList tracker/telemetry blocker
/// - Origin-validated WKScriptMessageHandler checks
/// - External URL tracking-parameter sanitizer
/// - Biometric Touch ID / Password Privacy Lock (LocalAuthentication)
/// - Post-call MediaStreamTrack cleanup
@MainActor
public final class PrivacySecurityManager: ObservableObject {
    public static let contentRuleListIdentifier = "com.protsapp.tracker-blocker.v1"

    /// Known tracking query parameters stripped from external links before opening in the default browser.
    public nonisolated static let trackingQueryParameters: Set<String> = [
        "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content",
        "fbclid", "gclid", "igshid", "mc_eid", "ref_src", "si"
    ]

    @Published public var isTrackerBlockingEnabled: Bool = true
    @Published public var isLinkSanitizationEnabled: Bool = true
    @Published public var autoLockOnSleep: Bool = false
    @Published public var clipboardAutoClearEnabled: Bool = true
    @Published private(set) public var isLocked: Bool = false
    @Published private(set) public var isRuleListCompiled: Bool = false

    private var compiledRuleList: WKContentRuleList?
    private var sleepObserver: NSObjectProtocol?

    public init() {
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.autoLockOnSleep else { return }
                self.lock()
            }
        }
    }

    deinit {
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
        }
    }

    // MARK: - Native WKContentRuleList Tracker & Telemetry Blocker

    /// Safari-compatible JSON content-blocking rules that block common third-party
    /// analytics/telemetry endpoints while strictly allowlisting core WhatsApp domains.
    public static let trackerBlockingRulesJSON: String = """
    [
        {
            "trigger": {
                "url-filter": ".*",
                "resource-type": ["script", "image", "raw", "fetch"],
                "load-type": ["third-party"],
                "if-domain": ["*google-analytics.com", "*googletagmanager.com", "*doubleclick.net", "*facebook.net", "*connect.facebook.net", "*sentry.io", "*segment.io", "*mixpanel.com", "*amplitude.com", "*hotjar.com"]
            },
            "action": {
                "type": "block"
            }
        },
        {
            "trigger": {
                "url-filter": ".*",
                "if-domain": ["web.whatsapp.com", "*whatsapp.com", "*whatsapp.net"]
            },
            "action": {
                "type": "ignore-previous-rules"
            }
        }
    ]
    """

    /// Compiles and attaches the native WKContentRuleList to the WebView's WKUserContentController.
    public func compileAndAttachRuleList(to contentController: WKUserContentController) {
        guard let store = WKContentRuleListStore.default() else { return }
        store.compileContentRuleList(
            forIdentifier: Self.contentRuleListIdentifier,
            encodedContentRuleList: Self.trackerBlockingRulesJSON
        ) { [weak self, weak contentController] ruleList, _ in
            Task { @MainActor [weak self, weak contentController] in
                guard let self, let ruleList else { return }
                self.compiledRuleList = ruleList
                self.isRuleListCompiled = true
                if self.isTrackerBlockingEnabled {
                    contentController?.add(ruleList)
                }
            }
        }
    }

    public func setTrackerBlockingEnabled(_ enabled: Bool, contentController: WKUserContentController) {
        isTrackerBlockingEnabled = enabled
        guard let ruleList = compiledRuleList else {
            if enabled {
                compileAndAttachRuleList(to: contentController)
            }
            return
        }
        if enabled {
            contentController.add(ruleList)
        } else {
            contentController.remove(ruleList)
        }
    }

    // MARK: - Origin Validation & External Link Sanitization

    /// Strictly validates that a JS bridge message originates from the main frame of `https://web.whatsapp.com`.
    public nonisolated static func isTrustedBridgeOrigin(
        isMainFrame: Bool,
        scheme: String?,
        host: String?
    ) -> Bool {
        guard isMainFrame,
              let scheme = scheme?.lowercased(), scheme == "https",
              let host = host?.lowercased(), host == "web.whatsapp.com" else {
            return false
        }
        return true
    }

    /// Strips known tracking query parameters from external HTTP/HTTPS URLs when sanitization is enabled.
    public nonisolated static func sanitizeExternalURL(_ url: URL, enabled: Bool) -> URL {
        guard enabled,
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let queryItems = components.queryItems, !queryItems.isEmpty else {
            return url
        }

        let filtered = queryItems.filter { !trackingQueryParameters.contains($0.name.lowercased()) }
        components.queryItems = filtered.isEmpty ? nil : filtered
        return components.url ?? url
    }

    /// Pure check ensuring clipboard auto-clear never overwrites unrelated user copies.
    public nonisolated static func shouldClearClipboard(
        currentChangeCount: Int,
        expectedChangeCount: Int
    ) -> Bool {
        currentChangeCount == expectedChangeCount
    }

    /// Schedules clearing `NSPasteboard.general` after `delaySeconds` if `changeCount` is still unchanged.
    public func scheduleClipboardAutoClearIfOwned(
        expectedChangeCount: Int,
        delaySeconds: TimeInterval = 60.0
    ) {
        guard clipboardAutoClearEnabled else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            let pasteboard = NSPasteboard.general
            if Self.shouldClearClipboard(currentChangeCount: pasteboard.changeCount, expectedChangeCount: expectedChangeCount) {
                pasteboard.clearContents()
            }
        }
    }

    // MARK: - Biometric Touch ID / Password Privacy Lock

    public func lock() {
        isLocked = true
    }

    public func unlockWithBiometrics() {
        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        let reason = "Unlock ProtsApp to view your WhatsApp messages."

        var authError: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) {
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { [weak self] success, _ in
                Task { @MainActor [weak self] in
                    if success {
                        self?.isLocked = false
                    }
                }
            }
        } else {
            // If device has no passcode/biometrics configured, allow unlock gracefully.
            isLocked = false
        }
    }

    // MARK: - Post-Call Media Stream Cleanup

    /// Tracks active MediaStream objects returned by `getUserMedia` so ProtsApp can cleanly
    /// stop lingering microphone/camera tracks on window close or call end.
    public static func makeMediaStreamCleanupUserScript() -> WKUserScript {
        let source = """
        (function() {
            'use strict';
            if (window.__protsAppMediaTrackerInstalled) { return; }
            window.__protsAppMediaTrackerInstalled = true;

            const activeStreams = new Set();
            if (navigator.mediaDevices && typeof navigator.mediaDevices.getUserMedia === 'function') {
                const origGetUserMedia = navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices);
                navigator.mediaDevices.getUserMedia = function(constraints) {
                    return origGetUserMedia(constraints).then(function(stream) {
                        activeStreams.add(stream);
                        stream.getTracks().forEach(function(track) {
                            track.addEventListener('ended', function() {
                                if (stream.getTracks().every(function(t) { return t.readyState === 'ended'; })) {
                                    activeStreams.delete(stream);
                                }
                            }, { once: true });
                        });
                        return stream;
                    });
                };
            }

            window.__protsAppStopAllMediaStreams = function() {
                activeStreams.forEach(function(stream) {
                    try {
                        stream.getTracks().forEach(function(track) {
                            if (track.readyState !== 'ended') {
                                track.stop();
                            }
                        });
                    } catch (_) {}
                });
                activeStreams.clear();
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

    public nonisolated static func stopAllMediaStreamsScript() -> String {
        "window.__protsAppStopAllMediaStreams && window.__protsAppStopAllMediaStreams();"
    }

    // MARK: - Browser Fingerprinting Normalization

    /// Lightweight `.atDocumentStart` hardening script that normalizes high-entropy hardware
    /// concurrency buckets without breaking WebAssembly crypto workers or audio/video codecs.
    public static func makeFingerprintNormalizationUserScript() -> WKUserScript {
        let source = """
        (function() {
            'use strict';
            try {
                if (navigator.hardwareConcurrency && navigator.hardwareConcurrency > 8) {
                    Object.defineProperty(navigator, 'hardwareConcurrency', {
                        get: function() { return 8; },
                        configurable: true
                    });
                }
            } catch (_) {}
        })();
        """
        return WKUserScript(
            source: source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .page
        )
    }
}
