import AppKit
import Foundation
import Metal
import MetalKit
import WebKit

/// Voice-note playback speed controller (`1.0x` to `2.5x`) and zero-idle Metal waveform HUD.
@MainActor
public final class VoiceNoteStudio: ObservableObject {
    public nonisolated static let supportedSpeeds: [Double] = [1.0, 1.25, 1.5, 2.0, 2.5]

    @Published private(set) public var playbackSpeed: Double = 1.0
    @Published private(set) public var isPlayingVoiceNote: Bool = false

    public init() {}

    /// Clamps any playback rate strictly within `1.0x` ... `2.5x`.
    public nonisolated static func clampSpeed(_ speed: Double) -> Double {
        min(max(speed, 1.0), 2.5)
    }

    /// Guards `[` / `]` / `\` speed shortcuts so they never fire while typing in a text field.
    public nonisolated static func shouldHandleSpeedShortcut(isTextInputFocused: Bool) -> Bool {
        !isTextInputFocused
    }

    public func stepSpeedUp() -> Double {
        if let next = Self.supportedSpeeds.first(where: { $0 > playbackSpeed + 0.01 }) {
            playbackSpeed = next
        }
        return playbackSpeed
    }

    public func stepSpeedDown() -> Double {
        if let prev = Self.supportedSpeeds.last(where: { $0 < playbackSpeed - 0.01 }) {
            playbackSpeed = prev
        }
        return playbackSpeed
    }

    public func resetSpeed() -> Double {
        playbackSpeed = 1.0
        return playbackSpeed
    }

    public func setPlayingState(_ playing: Bool) {
        isPlayingVoiceNote = playing
    }

    /// Generates JS to enforce playback speed (`preservesPitch = true`) on all active `<audio>` elements.
    public nonisolated static func applyPlaybackSpeedScript(_ speed: Double) -> String {
        let clamped = clampSpeed(speed)
        return """
        (function() {
            window.__protsAppVoiceSpeed = \(clamped);
            const audios = document.querySelectorAll('audio');
            for (let i = 0; i < audios.length; i++) {
                audios[i].preservesPitch = true;
                audios[i].playbackRate = \(clamped);
            }
        })();
        """
    }

    /// `.defaultClient` user script that automatically applies the user's speed to consecutive voice notes.
    public static func makeVoiceNoteUserScript() -> WKUserScript {
        let source = """
        (function() {
            'use strict';
            window.__protsAppVoiceSpeed = window.__protsAppVoiceSpeed || 1.0;
            document.addEventListener('play', function(e) {
                const el = e.target;
                if (el && el.tagName === 'AUDIO') {
                    el.preservesPitch = true;
                    el.playbackRate = window.__protsAppVoiceSpeed || 1.0;
                }
            }, true);
        })();
        """
        return WKUserScript(
            source: source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .defaultClient
        )
    }
}

/// Ultra-lightweight `MTKView` waveform pill that strictly pauses (`isPaused = true`)
/// whenever audio stops so idle GPU draw calls drop to zero.
@MainActor
public final class VoiceWaveformMetalView: MTKView, MTKViewDelegate {
    private let commandQueue: MTLCommandQueue?

    public init(frame: CGRect = CGRect(x: 0, y: 0, width: 84, height: 18)) {
        let device = MTLCreateSystemDefaultDevice()
        self.commandQueue = device?.makeCommandQueue()
        super.init(frame: frame, device: device)
        self.delegate = self
        self.isPaused = true
        self.enableSetNeedsDisplay = true
        self.framebufferOnly = true
        self.clearColor = MTLClearColor(red: 0.14, green: 0.08, blue: 0.22, alpha: 1.0)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func setAudioPlaying(_ playing: Bool) {
        self.isPaused = !playing
        if !playing {
            self.enableSetNeedsDisplay = true
        }
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        guard let commandQueue,
              let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let buffer = commandQueue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else {
            return
        }
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}
