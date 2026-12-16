import AppKit
import SwiftUI
import WebKit

/// Native AppKit NSViewRepresentable hosting the single active WKWebView.
///
/// Architectural guarantees:
/// - No UIKit / Mac Catalyst wrappers.
/// - No `.focusable()` or `.focused()` SwiftUI modifiers that trigger focus-oscillation loops (FB24092251).
/// - Never recreates WKWebView on ordinary SwiftUI view updates; swaps cleanly ONLY when ProtsApp Switch changes mode.
/// - Preserves WebKit's native GPU-accelerated compositing layer.
public struct ProtsWebView: NSViewRepresentable {
    public let coordinator: WebKitCoordinator
    public let generation: Int

    public init(coordinator: WebKitCoordinator, generation: Int = 0) {
        self.coordinator = coordinator
        self.generation = generation
    }

    public func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: .zero)
        container.wantsLayer = true
        embed(coordinator.webView, in: container)
        coordinator.loadInitialURLIfNeeded()
        return container
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        let activeWebView = coordinator.webView
        if nsView.subviews.first !== activeWebView {
            nsView.subviews.forEach { $0.removeFromSuperview() }
            embed(activeWebView, in: nsView)
        }
    }

    private func embed(_ webView: WKWebView, in container: NSView) {
        webView.wantsLayer = true
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }
}
