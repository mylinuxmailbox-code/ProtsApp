import Foundation
import WebKit

/// Configurable privacy blur levels (`Cmd + B`).
public enum PrivacyBlurMode: String, Codable, CaseIterable, Equatable, Sendable {
    case off
    case blurPreviewsOnly
    case blurNamesAndAvatars
    case fullChatBlur

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .blurPreviewsOnly: return "Blur Previews Only"
        case .blurNamesAndAvatars: return "Blur Names & Avatars"
        case .fullChatBlur: return "Full Chat Blur"
        }
    }
}

/// Optional reversible UI declutter toggles.
public struct UIDeclutterSettings: Codable, Equatable, Sendable {
    public var hideMetaAI: Bool
    public var hideChannels: Bool
    public var hideStatusRings: Bool

    public init(hideMetaAI: Bool = false, hideChannels: Bool = false, hideStatusRings: Bool = false) {
        self.hideMetaAI = hideMetaAI
        self.hideChannels = hideChannels
        self.hideStatusRings = hideStatusRings
    }
}

/// Manages Privacy Blur Hover Shield (`Cmd + B`) and reversible UI declutter CSS.
/// Uses lightweight CSS `filter: blur(...)` with hover reveal — zero `backdrop-filter`, zero pointer polling.
@MainActor
public final class PrivacyBlurShield: ObservableObject {
    public nonisolated static let styleElementID = "protsapp-privacy-blur-style"

    @Published public var blurMode: PrivacyBlurMode = .off
    @Published public var declutter: UIDeclutterSettings = UIDeclutterSettings()

    public init() {}

    public func toggleBlur() -> PrivacyBlurMode {
        blurMode = (blurMode == .off) ? .blurPreviewsOnly : .off
        return blurMode
    }

    public nonisolated static func css(blurMode: PrivacyBlurMode, declutter: UIDeclutterSettings) -> String {
        var rules: [String] = []

        switch blurMode {
        case .off:
            break

        case .blurPreviewsOnly:
            rules.append("""
            #pane-side [role="listitem"] span[dir="ltr"],
            #pane-side [role="listitem"] span[dir="auto"],
            #pane-side [role="row"] span[dir="ltr"],
            #pane-side [role="row"] span[dir="auto"],
            #pane-side [role="gridcell"] span:not([title]) {
                filter: blur(5px) !important;
                transition: filter 120ms ease-out;
            }
            #pane-side [role="listitem"]:hover span,
            #pane-side [role="row"]:hover span,
            #pane-side [role="gridcell"]:hover span {
                filter: none !important;
            }
            """)

        case .blurNamesAndAvatars:
            rules.append("""
            #pane-side [role="listitem"] img,
            #pane-side [role="listitem"] span,
            #pane-side [role="row"] img,
            #pane-side [role="row"] span,
            #main header img,
            #main header span {
                filter: blur(6px) !important;
                transition: filter 120ms ease-out;
            }
            #pane-side [role="listitem"]:hover img,
            #pane-side [role="listitem"]:hover span,
            #pane-side [role="row"]:hover img,
            #pane-side [role="row"]:hover span,
            #main header:hover img,
            #main header:hover span {
                filter: none !important;
            }
            """)

        case .fullChatBlur:
            rules.append("""
            #pane-side [role="listitem"] img,
            #pane-side [role="listitem"] span,
            #pane-side [role="row"] img,
            #pane-side [role="row"] span,
            #main [role="row"] .copyable-text,
            #main .message-in,
            #main .message-out,
            #main [data-testid="msg-container"],
            #main img {
                filter: blur(7px) !important;
                transition: filter 120ms ease-out;
            }
            #pane-side [role="listitem"]:hover img,
            #pane-side [role="listitem"]:hover span,
            #pane-side [role="row"]:hover img,
            #pane-side [role="row"]:hover span,
            #main [role="row"]:hover .copyable-text,
            #main .message-in:hover,
            #main .message-out:hover,
            #main [data-testid="msg-container"]:hover,
            #main img:hover {
                filter: none !important;
            }
            """)
        }

        if declutter.hideMetaAI {
            rules.append("""
            button[aria-label*="Meta AI" i], [data-testid*="meta-ai" i] {
                display: none !important;
            }
            """)
        }

        if declutter.hideChannels {
            rules.append("""
            button[aria-label*="Channels" i], [data-testid="newsletter-tab"] {
                display: none !important;
            }
            """)
        }

        if declutter.hideStatusRings {
            rules.append("""
            button[aria-label*="Status" i], [data-testid="status-v3-unread"] {
                display: none !important;
            }
            """)
        }

        return rules.joined(separator: "\n\n")
    }

    public nonisolated static func dynamicUpdateScript(
        blurMode: PrivacyBlurMode,
        declutter: UIDeclutterSettings
    ) -> String {
        let cssText = css(blurMode: blurMode, declutter: declutter)
        let encodedCSS = jsonEncodedString(cssText)
        let styleID = jsonEncodedString(styleElementID)

        return """
        (function() {
            const STYLE_ID = \(styleID);
            const CSS_TEXT = \(encodedCSS);
            let el = document.getElementById(STYLE_ID);
            if (!CSS_TEXT) {
                if (el && el.parentNode) { el.parentNode.removeChild(el); }
                return;
            }
            const parent = document.head || document.documentElement;
            if (!parent) { return; }
            if (!el) {
                el = document.createElement('style');
                el.id = STYLE_ID;
                el.type = 'text/css';
                parent.appendChild(el);
            }
            el.textContent = CSS_TEXT;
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
