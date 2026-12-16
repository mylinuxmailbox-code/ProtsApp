import AppKit
import CoreGraphics
import Foundation

/// Identifies each custom faceted crystal window control button.
public enum AmethystControlKind: String, CaseIterable, Equatable, Sendable {
    case close
    case minimize
    case zoom

    /// Primary deep crystal hex color.
    public var primaryHex: String {
        switch self {
        case .close: return "#8A2BE2"    // Amethyst Purple
        case .minimize: return "#EAB308" // Citrine / Amber Yellow
        case .zoom: return "#059669"     // Emerald Green
        }
    }

    /// Luminous highlight facet hex color.
    public var highlightHex: String {
        switch self {
        case .close: return "#C77DFF"
        case .minimize: return "#FEF08A"
        case .zoom: return "#34D399"
        }
    }

    public var accessibilityLabel: String {
        switch self {
        case .close: return "Close Window"
        case .minimize: return "Minimize Window"
        case .zoom: return "Zoom or Full Screen Window"
        }
    }

    public var glyphSymbol: String {
        switch self {
        case .close: return "×"
        case .minimize: return "−"
        case .zoom: return "+"
        }
    }
}

/// Pure RGB color helper for deterministic crystal facet palette rendering and testing.
public struct CrystalColorPalette: Equatable, Sendable {
    public let deep: (r: CGFloat, g: CGFloat, b: CGFloat)
    public let highlight: (r: CGFloat, g: CGFloat, b: CGFloat)
    public let border: (r: CGFloat, g: CGFloat, b: CGFloat)

    public static func == (lhs: CrystalColorPalette, rhs: CrystalColorPalette) -> Bool {
        lhs.deep.r == rhs.deep.r && lhs.deep.g == rhs.deep.g && lhs.deep.b == rhs.deep.b &&
        lhs.highlight.r == rhs.highlight.r && lhs.highlight.g == rhs.highlight.g && lhs.highlight.b == rhs.highlight.b
    }

    public static func palette(for kind: AmethystControlKind) -> CrystalColorPalette {
        switch kind {
        case .close:
            // #8A2BE2 -> #C77DFF
            return CrystalColorPalette(
                deep: (0.541, 0.169, 0.886),
                highlight: (0.780, 0.490, 1.000),
                border: (0.910, 0.780, 1.000)
            )
        case .minimize:
            // #EAB308 -> #FEF08A
            return CrystalColorPalette(
                deep: (0.918, 0.702, 0.031),
                highlight: (0.996, 0.941, 0.541),
                border: (1.000, 0.976, 0.800)
            )
        case .zoom:
            // #059669 -> #34D399
            return CrystalColorPalette(
                deep: (0.020, 0.588, 0.412),
                highlight: (0.204, 0.827, 0.600),
                border: (0.655, 0.953, 0.816)
            )
        }
    }
}

/// Pure action dispatcher for Amethyst window controls, allowing deterministic unit testing.
@MainActor
public protocol WindowControlTarget: AnyObject {
    func performClose(_ sender: Any?)
    func performMiniaturize(_ sender: Any?)
    func toggleFullScreen(_ sender: Any?)
    func performZoom(_ sender: Any?)
}

extension NSWindow: WindowControlTarget {}

@MainActor
public enum AmethystWindowActionDispatcher {
    public static func dispatch(
        _ kind: AmethystControlKind,
        on target: WindowControlTarget?,
        optionPressed: Bool
    ) {
        guard let target else { return }
        switch kind {
        case .close:
            target.performClose(nil)
        case .minimize:
            target.performMiniaturize(nil)
        case .zoom:
            if optionPressed {
                target.performZoom(nil)
            } else {
                target.toggleFullScreen(nil)
            }
        }
    }
}

/// Faceted cavern-crystal AppKit button with zero idle animations and zero focus stealing.
@MainActor
public final class AmethystCrystalButton: NSButton {
    public let kind: AmethystControlKind
    public var isGroupHovered: Bool = false {
        didSet {
            if oldValue != isGroupHovered {
                needsDisplay = true
            }
        }
    }
    public var isWindowActive: Bool = true {
        didSet {
            if oldValue != isWindowActive {
                needsDisplay = true
            }
        }
    }

    public init(kind: AmethystControlKind, frame: NSRect = NSRect(x: 0, y: 0, width: 15, height: 15)) {
        self.kind = kind
        super.init(frame: frame)
        self.isBordered = false
        self.title = ""
        self.bezelStyle = .regularSquare
        self.focusRingType = .none
        self.setAccessibilityLabel(kind.accessibilityLabel)
        self.wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var acceptsFirstResponder: Bool { false }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let bounds = self.bounds.insetBy(dx: 0.75, dy: 0.75)
        let cx = bounds.midX
        let cy = bounds.midY
        let rx = bounds.width * 0.5
        let ry = bounds.height * 0.5

        // Octagonal-cut faceted gem silhouette
        let gemPoints: [CGPoint] = [
            CGPoint(x: cx, y: cy + ry),
            CGPoint(x: cx + rx * 0.78, y: cy + ry * 0.58),
            CGPoint(x: cx + rx, y: cy),
            CGPoint(x: cx + rx * 0.78, y: cy - ry * 0.58),
            CGPoint(x: cx, y: cy - ry),
            CGPoint(x: cx - rx * 0.78, y: cy - ry * 0.58),
            CGPoint(x: cx - rx, y: cy),
            CGPoint(x: cx - rx * 0.78, y: cy + ry * 0.58)
        ]

        let gemPath = CGMutablePath()
        gemPath.addLines(between: gemPoints)
        gemPath.closeSubpath()

        let palette = CrystalColorPalette.palette(for: kind)
        let active = isWindowActive || isGroupHovered

        let deepColor: NSColor
        let highlightColor: NSColor
        let borderColor: NSColor

        if active {
            deepColor = NSColor(calibratedRed: palette.deep.r, green: palette.deep.g, blue: palette.deep.b, alpha: 1.0)
            highlightColor = NSColor(calibratedRed: palette.highlight.r, green: palette.highlight.g, blue: palette.highlight.b, alpha: 1.0)
            borderColor = NSColor(calibratedRed: palette.border.r, green: palette.border.g, blue: palette.border.b, alpha: 0.85)
        } else {
            deepColor = NSColor(calibratedWhite: 0.42, alpha: 0.65)
            highlightColor = NSColor(calibratedWhite: 0.58, alpha: 0.65)
            borderColor = NSColor(calibratedWhite: 0.72, alpha: 0.40)
        }

        // Base crystal gradient fill
        ctx.saveGState()
        ctx.addPath(gemPath)
        ctx.clip()
        if let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [highlightColor.cgColor, deepColor.cgColor] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: bounds.minX, y: bounds.maxY),
                end: CGPoint(x: bounds.maxX, y: bounds.minY),
                options: []
            )
        }

        // Top-left luminous specular facet plane
        let topFacet = CGMutablePath()
        topFacet.move(to: gemPoints[0])
        topFacet.addLine(to: gemPoints[1])
        topFacet.addLine(to: CGPoint(x: cx, y: cy + ry * 0.12))
        topFacet.addLine(to: gemPoints[7])
        topFacet.closeSubpath()
        ctx.addPath(topFacet)
        ctx.setFillColor(NSColor.white.withAlphaComponent(active ? 0.34 : 0.14).cgColor)
        ctx.fillPath()

        // Bottom-right shadow facet plane
        let shadowFacet = CGMutablePath()
        shadowFacet.move(to: gemPoints[3])
        shadowFacet.addLine(to: gemPoints[4])
        shadowFacet.addLine(to: gemPoints[5])
        shadowFacet.addLine(to: CGPoint(x: cx, y: cy - ry * 0.15))
        shadowFacet.closeSubpath()
        ctx.addPath(shadowFacet)
        ctx.setFillColor(NSColor.black.withAlphaComponent(active ? 0.22 : 0.10).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        // Crisp crystalline bevel edge
        ctx.addPath(gemPath)
        ctx.setStrokeColor(borderColor.cgColor)
        ctx.setLineWidth(0.85)
        ctx.strokePath()

        // Hover-group glyph reveal
        if isGroupHovered {
            drawHoverGlyph(in: ctx, center: CGPoint(x: cx, y: cy), radius: min(rx, ry) * 0.42)
        }

        ctx.restoreGState()
    }

    private func drawHoverGlyph(in ctx: CGContext, center: CGPoint, radius r: CGFloat) {
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.78).cgColor)
        ctx.setLineWidth(1.35)
        ctx.setLineCap(.round)

        switch kind {
        case .close:
            ctx.move(to: CGPoint(x: center.x - r, y: center.y - r))
            ctx.addLine(to: CGPoint(x: center.x + r, y: center.y + r))
            ctx.move(to: CGPoint(x: center.x - r, y: center.y + r))
            ctx.addLine(to: CGPoint(x: center.x + r, y: center.y - r))
        case .minimize:
            ctx.move(to: CGPoint(x: center.x - r, y: center.y))
            ctx.addLine(to: CGPoint(x: center.x + r, y: center.y))
        case .zoom:
            ctx.move(to: CGPoint(x: center.x - r, y: center.y))
            ctx.addLine(to: CGPoint(x: center.x + r, y: center.y))
            ctx.move(to: CGPoint(x: center.x, y: center.y - r))
            ctx.addLine(to: CGPoint(x: center.x, y: center.y + r))
        }

        ctx.strokePath()
        ctx.restoreGState()
    }
}

/// Container view hosting the 3 Amethyst crystal window controls with hover-group reveal
/// and active/inactive window state synchronization.
@MainActor
public final class AmethystWindowControlsView: NSView {
    public let closeButton: AmethystCrystalButton
    public let minimizeButton: AmethystCrystalButton
    public let zoomButton: AmethystCrystalButton
    public let modePillLabel: NSTextField

    private weak var hostWindow: NSWindow?
    private var trackingArea: NSTrackingArea?
    private var keyObservers: [NSObjectProtocol] = []

    public init(window: NSWindow?) {
        self.hostWindow = window
        self.closeButton = AmethystCrystalButton(kind: .close)
        self.minimizeButton = AmethystCrystalButton(kind: .minimize)
        self.zoomButton = AmethystCrystalButton(kind: .zoom)
        self.modePillLabel = NSTextField(labelWithString: "")
        super.init(frame: NSRect(x: 0, y: 0, width: 120, height: 20))

        self.wantsLayer = true
        setupButtons()
        setupModePill()
        observeWindowKeyState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        for observer in keyObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public override var acceptsFirstResponder: Bool { false }

    private func setupButtons() {
        let buttons = [closeButton, minimizeButton, zoomButton]
        let spacing: CGFloat = 20
        for (index, button) in buttons.enumerated() {
            button.frame = NSRect(x: CGFloat(index) * spacing, y: 2, width: 15, height: 15)
            button.target = self
            button.action = #selector(handleButtonClick(_:))
            addSubview(button)
        }
    }

    private func setupModePill() {
        modePillLabel.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        modePillLabel.alignment = .center
        modePillLabel.wantsLayer = true
        modePillLabel.layer?.cornerRadius = 6
        modePillLabel.isHidden = true
        modePillLabel.frame = NSRect(x: 64, y: 3, width: 46, height: 14)
        addSubview(modePillLabel)
    }

    public func updateSessionMode(_ mode: ProtsAppSessionMode) {
        if let badge = mode.shortBadgeText {
            modePillLabel.stringValue = badge
            modePillLabel.isHidden = false
            modePillLabel.textColor = .white
            if mode == .ephemeral {
                modePillLabel.layer?.backgroundColor = NSColor(calibratedRed: 0.12, green: 0.56, blue: 0.78, alpha: 0.90).cgColor
            } else {
                modePillLabel.layer?.backgroundColor = NSColor(calibratedRed: 0.54, green: 0.17, blue: 0.89, alpha: 0.92).cgColor
            }
        } else {
            modePillLabel.stringValue = ""
            modePillLabel.isHidden = true
        }
    }

    @objc private func handleButtonClick(_ sender: AmethystCrystalButton) {
        let optionPressed = NSEvent.modifierFlags.contains(.option)
        AmethystWindowActionDispatcher.dispatch(
            sender.kind,
            on: hostWindow ?? self.window,
            optionPressed: optionPressed
        )
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    public override func mouseEntered(with event: NSEvent) {
        setGroupHovered(true)
    }

    public override func mouseExited(with event: NSEvent) {
        setGroupHovered(false)
    }

    private func setGroupHovered(_ hovered: Bool) {
        closeButton.isGroupHovered = hovered
        minimizeButton.isGroupHovered = hovered
        zoomButton.isGroupHovered = hovered
    }

    private func setWindowActive(_ active: Bool) {
        closeButton.isWindowActive = active
        minimizeButton.isWindowActive = active
        zoomButton.isWindowActive = active
    }

    private func observeWindowKeyState() {
        guard let hostWindow else { return }
        setWindowActive(hostWindow.isKeyWindow)

        let center = NotificationCenter.default
        let became = center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: hostWindow, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.setWindowActive(true) }
        }
        let resigned = center.addObserver(forName: NSWindow.didResignKeyNotification, object: hostWindow, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.setWindowActive(false) }
        }
        keyObservers = [became, resigned]
    }
}

/// Installs the Amethyst crystal traffic-light controls onto an NSWindow and hides system traffic lights.
@MainActor
public enum AmethystWindowControls {
    private static let containerIdentifier = NSUserInterfaceItemIdentifier("protsapp.amethyst.controls")

    @discardableResult
    public static func install(on window: NSWindow) -> AmethystWindowControlsView {
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)

        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true

        if let themeFrame = window.contentView?.superview {
            if let existing = themeFrame.subviews.first(where: { $0.identifier == containerIdentifier }) as? AmethystWindowControlsView {
                return existing
            }
            let controls = AmethystWindowControlsView(window: window)
            controls.identifier = containerIdentifier
            controls.translatesAutoresizingMaskIntoConstraints = false
            themeFrame.addSubview(controls, positioned: .above, relativeTo: nil)

            NSLayoutConstraint.activate([
                controls.leadingAnchor.constraint(equalTo: themeFrame.leadingAnchor, constant: 12),
                controls.topAnchor.constraint(equalTo: themeFrame.topAnchor, constant: 8),
                controls.widthAnchor.constraint(equalToConstant: 120),
                controls.heightAnchor.constraint(equalToConstant: 20)
            ])
            return controls
        }

        return AmethystWindowControlsView(window: window)
    }
}
