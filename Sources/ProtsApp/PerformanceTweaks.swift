import Foundation
import WebKit

/// User-selectable and thermally adaptive CSS performance profiles.
public enum PerformanceProfile: String, Codable, CaseIterable, Equatable, Sendable {
    case off
    case balanced
    case aggressive

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .balanced: return "Balanced"
        case .aggressive: return "Aggressive"
        }
    }
}

/// Independently configurable performance CSS options for WhatsApp Web.
public struct PerformanceConfiguration: Codable, Equatable, Sendable {
    public var profile: PerformanceProfile
    public var reduceBackdropFilters: Bool
    public var reduceHeavyBoxShadows: Bool
    public var reduceComposerTransitions: Bool
    public var conservativeViewportContainment: Bool
    public var reduceNonEssentialAnimations: Bool

    public var isEnabled: Bool {
        profile != .off
    }

    public init(
        profile: PerformanceProfile = .balanced,
        reduceBackdropFilters: Bool = true,
        reduceHeavyBoxShadows: Bool = true,
        reduceComposerTransitions: Bool = true,
        conservativeViewportContainment: Bool = true,
        reduceNonEssentialAnimations: Bool = true
    ) {
        self.profile = profile
        self.reduceBackdropFilters = reduceBackdropFilters
        self.reduceHeavyBoxShadows = reduceHeavyBoxShadows
        self.reduceComposerTransitions = reduceComposerTransitions
        self.conservativeViewportContainment = conservativeViewportContainment
        self.reduceNonEssentialAnimations = reduceNonEssentialAnimations
    }

    public static func configuration(for profile: PerformanceProfile) -> PerformanceConfiguration {
        switch profile {
        case .off:
            return PerformanceConfiguration(
                profile: .off,
                reduceBackdropFilters: false,
                reduceHeavyBoxShadows: false,
                reduceComposerTransitions: false,
                conservativeViewportContainment: false,
                reduceNonEssentialAnimations: false
            )
        case .balanced:
            return PerformanceConfiguration(
                profile: .balanced,
                reduceBackdropFilters: true,
                reduceHeavyBoxShadows: true,
                reduceComposerTransitions: true,
                conservativeViewportContainment: true,
                reduceNonEssentialAnimations: true
            )
        case .aggressive:
            return PerformanceConfiguration(
                profile: .aggressive,
                reduceBackdropFilters: true,
                reduceHeavyBoxShadows: true,
                reduceComposerTransitions: true,
                conservativeViewportContainment: true,
                reduceNonEssentialAnimations: true
            )
        }
    }

    public static let safeDefault = configuration(for: .balanced)
    public static let disabled = configuration(for: .off)
}

/// Optional, conservative CSS optimization and background-throttling layer injected at document start.
/// Preserves accessibility, text selection, drag-and-drop, and React-managed DOM behavior.
public enum PerformanceTweaks {
    public static let styleElementID = "protsapp-performance-style"

    /// Generates conservative CSS rules for the active configuration.
    public static func css(for config: PerformanceConfiguration) -> String {
        guard config.isEnabled else { return "" }

        var rules: [String] = []

        if config.reduceBackdropFilters {
            rules.append("""
            /* Replace expensive multi-pass backdrop-filter blur shaders on overlays/headers/menus */
            [role="dialog"], [role="menu"], [data-animate-modal-backdrop="true"], header {
                backdrop-filter: none !important;
                -webkit-backdrop-filter: none !important;
            }
            """)
        }

        if config.reduceHeavyBoxShadows {
            rules.append("""
            /* Simplify heavy layered box shadows during 120Hz+ trackpad scrolling */
            [role="menu"], [role="dialog"] {
                box-shadow: 0 2px 8px rgba(0, 0, 0, 0.22) !important;
            }
            """)
        }

        if config.reduceComposerTransitions {
            rules.append("""
            /* Keep message composer typing immediate without transition lag */
            footer [contenteditable="true"],
            [data-testid="conversation-compose-box-input"] {
                transition: none !important;
            }
            """)
        }

        if config.conservativeViewportContainment {
            rules.append("""
            /* Conservative viewport containment for offscreen chat rows and message containers */
            #pane-side [role="listitem"] {
                content-visibility: auto;
                contain-intrinsic-size: auto 72px;
            }
            #main [role="application"] {
                contain: style;
            }
            """)
        }

        if config.reduceNonEssentialAnimations {
            if config.profile == .aggressive {
                rules.append("""
                /* Aggressive thermal/low-power profile: minimize non-essential UI animations */
                *, *::before, *::after {
                    animation-duration: 0.01ms !important;
                    animation-iteration-count: 1 !important;
                    transition-duration: 0.01ms !important;
                    scroll-behavior: auto !important;
                }
                """)
            } else {
                rules.append("""
                /* Respect reduced-motion preference in Balanced mode */
                @media (prefers-reduced-motion: reduce) {
                    *, *::before, *::after {
                        animation-duration: 0.01ms !important;
                        animation-iteration-count: 1 !important;
                        transition-duration: 0.01ms !important;
                        scroll-behavior: auto !important;
                    }
                }
                """)
            }
        }

        return rules.joined(separator: "\n\n")
    }

    /// Generates a WKUserScript injected at `.atDocumentStart`.
    /// Also installs lightweight background-throttling and media-cache-trimming hooks.
    public static func makeUserScript(config: PerformanceConfiguration) -> WKUserScript {
        let cssText = css(for: config)
        let encodedCSS = jsonEncodedString(cssText)
        let styleID = jsonEncodedString(styleElementID)

        let source = """
        (function() {
            'use strict';
            const STYLE_ID = \(styleID);
            const CSS_TEXT = \(encodedCSS);

            function applyStyle() {
                const parent = document.head || document.documentElement;
                if (!parent) { return false; }

                let styleEl = document.getElementById(STYLE_ID);
                if (!CSS_TEXT) {
                    if (styleEl && styleEl.parentNode) {
                        styleEl.parentNode.removeChild(styleEl);
                    }
                    return true;
                }

                if (!styleEl) {
                    styleEl = document.createElement('style');
                    styleEl.id = STYLE_ID;
                    styleEl.type = 'text/css';
                    parent.appendChild(styleEl);
                }
                if (styleEl.textContent !== CSS_TEXT) {
                    styleEl.textContent = CSS_TEXT;
                }
                return true;
            }

            if (!applyStyle()) {
                const observer = new MutationObserver(function() {
                    if (applyStyle()) {
                        observer.disconnect();
                    }
                });
                const target = document.documentElement || document;
                observer.observe(target, { childList: true, subtree: true });
            }

            // Background window throttling hook: suspends non-critical rAF loops while keeping WebSockets alive.
            if (!window.__protsAppThrottleInstalled) {
                window.__protsAppThrottleInstalled = true;
                const nativeRAF = window.requestAnimationFrame.bind(window);
                const pendingCallbacks = [];
                let throttled = false;

                window.requestAnimationFrame = function(cb) {
                    if (throttled) {
                        pendingCallbacks.push(cb);
                        return 0;
                    }
                    return nativeRAF(cb);
                };

                window.__protsAppSetBackgroundThrottled = function(isThrottled) {
                    // Never throttle rAF during fullscreen or active video calls.
                    const inFullScreen = Boolean(document.fullscreenElement || document.webkitFullscreenElement);
                    const hasPlayingVideo = Array.from(document.querySelectorAll('video')).some(function(v) { return !v.paused && v.readyState >= 2; });
                    throttled = Boolean(isThrottled) && !inFullScreen && !hasPlayingVideo;
                    if (!throttled && pendingCallbacks.length > 0) {
                        const queued = pendingCallbacks.splice(0, pendingCallbacks.length);
                        for (let i = 0; i < queued.length; i++) {
                            nativeRAF(queued[i]);
                        }
                    }
                };

                window.__protsAppTrimMediaCaches = function() {
                    try {
                        const videos = document.querySelectorAll('video');
                        for (let i = 0; i < videos.length; i++) {
                            const v = videos[i];
                            if (!v.paused && v.getBoundingClientRect().height === 0) {
                                v.pause();
                            }
                        }
                    } catch (_) {}
                };
            }
        })();
        """

        return WKUserScript(
            source: source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
    }

    /// JavaScript snippet to dynamically update or remove the performance stylesheet in an active WebView.
    public static func dynamicUpdateScript(for config: PerformanceConfiguration) -> String {
        let cssText = css(for: config)
        let encodedCSS = jsonEncodedString(cssText)
        let styleID = jsonEncodedString(styleElementID)

        return """
        (function() {
            const STYLE_ID = \(styleID);
            const CSS_TEXT = \(encodedCSS);
            let styleEl = document.getElementById(STYLE_ID);
            if (!CSS_TEXT) {
                if (styleEl && styleEl.parentNode) {
                    styleEl.parentNode.removeChild(styleEl);
                }
                return;
            }
            const parent = document.head || document.documentElement;
            if (!parent) { return; }
            if (!styleEl) {
                styleEl = document.createElement('style');
                styleEl.id = STYLE_ID;
                styleEl.type = 'text/css';
                parent.appendChild(styleEl);
            }
            styleEl.textContent = CSS_TEXT;
        })();
        """
    }

    public static func backgroundThrottleScript(throttled: Bool) -> String {
        "window.__protsAppSetBackgroundThrottled && window.__protsAppSetBackgroundThrottled(\(throttled ? "true" : "false"));"
    }

    public static func memoryTrimScript() -> String {
        "window.__protsAppTrimMediaCaches && window.__protsAppTrimMediaCaches();"
    }

    private static func jsonEncodedString(_ string: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [string], options: []),
              let arrayString = String(data: data, encoding: .utf8),
              arrayString.count >= 2 else {
            return "\"\""
        }
        return String(arrayString.dropFirst().dropLast())
    }
}
