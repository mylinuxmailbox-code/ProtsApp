import Foundation
import WebKit

/// Built-in curated themes for ProtsApp (`Cmd + T` to cycle).
public enum ProtsAppTheme: String, Codable, CaseIterable, Equatable, Sendable {
    case defaultNative
    case oledPitchBlack
    case amethystCavern
    case nordFrost
    case catppuccinMocha

    public var displayName: String {
        switch self {
        case .defaultNative: return "Default Native"
        case .oledPitchBlack: return "OLED Pitch Black"
        case .amethystCavern: return "Amethyst Cavern"
        case .nordFrost: return "Nord Frost"
        case .catppuccinMocha: return "Catppuccin Mocha"
        }
    }

    public var nextTheme: ProtsAppTheme {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .defaultNative }
        return all[(idx + 1) % all.count]
    }
}

/// Hot-swappable CSS theme engine running in `.defaultClient` content world
/// with zero `backdrop-filter` regressions.
@MainActor
public final class ThemeEngine: ObservableObject {
    public nonisolated static let styleElementID = "protsapp-theme-style"

    @Published public var activeTheme: ProtsAppTheme = .defaultNative

    public init(initialTheme: ProtsAppTheme = .defaultNative) {
        self.activeTheme = initialTheme
    }

    public func cycleTheme() -> ProtsAppTheme {
        activeTheme = activeTheme.nextTheme
        return activeTheme
    }

    /// Generates safe, GPU-friendly CSS overrides (never re-introducing `backdrop-filter`).
    public nonisolated static func css(for theme: ProtsAppTheme) -> String {
        switch theme {
        case .defaultNative:
            return ""

        case .oledPitchBlack:
            return """
            :root, .dark {
                --app-background: #000000 !important;
                --app-background-deeper: #000000 !important;
                --panel-background: #000000 !important;
                --panel-background-deeper: #0A0A0A !important;
                --conversation-panel-background: #000000 !important;
                --incoming-background: #111111 !important;
                --outgoing-background: #0B2E22 !important;
            }
            body, #app, #side, #main {
                background-color: #000000 !important;
            }
            """

        case .amethystCavern:
            return """
            :root, .dark {
                --app-background: #0D0914 !important;
                --panel-background: #130D1E !important;
                --conversation-panel-background: #0D0914 !important;
                --incoming-background: #1B122B !important;
                --outgoing-background: #3B1866 !important;
                --teal: #A855F7 !important;
                --primary-strong: #C77DFF !important;
            }
            body, #app, #side, #main {
                background-color: #0D0914 !important;
            }
            """

        case .nordFrost:
            return """
            :root, .dark {
                --app-background: #2E3440 !important;
                --panel-background: #3B4252 !important;
                --conversation-panel-background: #2E3440 !important;
                --incoming-background: #434C5E !important;
                --outgoing-background: #2D4A5A !important;
                --teal: #88C0D0 !important;
            }
            body, #app, #side, #main {
                background-color: #2E3440 !important;
            }
            """

        case .catppuccinMocha:
            return """
            :root, .dark {
                --app-background: #1E1E2E !important;
                --panel-background: #181825 !important;
                --conversation-panel-background: #1E1E2E !important;
                --incoming-background: #313244 !important;
                --outgoing-background: #3B2F5C !important;
                --teal: #CBA6F7 !important;
                --primary-strong: #89B4FA !important;
            }
            body, #app, #side, #main {
                background-color: #1E1E2E !important;
            }
            """
        }
    }

    public static func makeUserScript(theme: ProtsAppTheme) -> WKUserScript {
        WKUserScript(
            source: dynamicUpdateScript(for: theme),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .defaultClient
        )
    }

    public nonisolated static func dynamicUpdateScript(for theme: ProtsAppTheme) -> String {
        let cssText = css(for: theme)
        let encodedCSS = jsonEncodedString(cssText)
        let styleID = jsonEncodedString(styleElementID)

        return """
        (function() {
            const STYLE_ID = \(styleID);
            const CSS_TEXT = \(encodedCSS);
            function apply() {
                const parent = document.head || document.documentElement;
                if (!parent) { return false; }
                let el = document.getElementById(STYLE_ID);
                if (!CSS_TEXT) {
                    if (el && el.parentNode) { el.parentNode.removeChild(el); }
                    return true;
                }
                if (!el) {
                    el = document.createElement('style');
                    el.id = STYLE_ID;
                    el.type = 'text/css';
                    parent.appendChild(el);
                }
                el.textContent = CSS_TEXT;
                return true;
            }
            if (!apply()) {
                const obs = new MutationObserver(function() { if (apply()) { obs.disconnect(); } });
                obs.observe(document.documentElement || document, { childList: true, subtree: true });
            }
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
