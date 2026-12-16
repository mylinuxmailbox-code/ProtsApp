import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Metal
import MetalKit
import MetalPerformanceShaders
import UniformTypeIdentifiers

/// Configuration for GPU-accelerated image pre-processing before WhatsApp uploads.
public struct MetalImageProcessingOptions: Equatable, Sendable {
    public var maxDimension: Int
    public var jpegQuality: CGFloat
    public var applyPrivacyBlur: Bool
    public var blurSigma: Float

    public init(
        maxDimension: Int = 2048,
        jpegQuality: CGFloat = 0.88,
        applyPrivacyBlur: Bool = false,
        blurSigma: Float = 8.0
    ) {
        self.maxDimension = maxDimension
        self.jpegQuality = jpegQuality
        self.applyPrivacyBlur = applyPrivacyBlur
        self.blurSigma = blurSigma
    }

    public static let `default` = MetalImageProcessingOptions()
}

/// Capabilities summary for the active Apple Silicon Metal GPU.
public struct MetalCapabilities: Equatable, Sendable {
    public let isMetalAvailable: Bool
    public let isMPSAvailable: Bool
    public let deviceName: String?

    public init(isMetalAvailable: Bool, isMPSAvailable: Bool, deviceName: String?) {
        self.isMetalAvailable = isMetalAvailable
        self.isMPSAvailable = isMPSAvailable
        self.deviceName = deviceName
    }
}

/// Background Swift actor performing GPU-accelerated image pre-processing via
/// Metal Performance Shaders (MPSImageLanczosScale & MPSImageGaussianBlur)
/// with a clean CoreGraphics/ImageIO fallback.
public actor MetalAccelerator {
    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let lanczosKernel: MPSImageLanczosScale?
    public nonisolated let capabilities: MetalCapabilities

    public init() {
        let mtlDevice = MTLCreateSystemDefaultDevice()
        self.device = mtlDevice
        self.commandQueue = mtlDevice?.makeCommandQueue()
        let mpsSupported = mtlDevice.map { MPSSupportsMTLDevice($0) } ?? false
        self.lanczosKernel = (mpsSupported && mtlDevice != nil) ? MPSImageLanczosScale(device: mtlDevice!) : nil
        self.capabilities = MetalCapabilities(
            isMetalAvailable: mtlDevice != nil,
            isMPSAvailable: mpsSupported,
            deviceName: mtlDevice?.name
        )
    }

    public func hasReusableLanczosKernel() -> Bool {
        lanczosKernel != nil
    }

    /// Computes aspect-preserving target dimensions bounded by `maxDimension`.
    public static func scaledDimensions(width: Int, height: Int, maxDimension: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0, maxDimension > 0 else { return (max(width, 0), max(height, 0)) }
        let longest = max(width, height)
        guard longest > maxDimension else { return (width, height) }
        let scale = Double(maxDimension) / Double(longest)
        let newWidth = max(1, Int((Double(width) * scale).rounded()))
        let newHeight = max(1, Int((Double(height) * scale).rounded()))
        return (newWidth, newHeight)
    }

    /// Processes a batch of selected attachment URLs. Non-image files are passed through untouched.
    /// Large images are resized via MPS (or CoreGraphics fallback) and have EXIF/GPS metadata stripped.
    public func preprocessAttachments(
        urls: [URL],
        options: MetalImageProcessingOptions = .default
    ) -> [URL] {
        urls.map { url in
            preprocessImageIfNeeded(url: url, options: options) ?? url
        }
    }

    /// Pre-processes a single image file into a temporary stripped JPEG/PNG URL.
    /// Wrapped in `autoreleasepool` so transient CoreGraphics/ImageIO objects are freed immediately.
    public func preprocessImageIfNeeded(
        url: URL,
        options: MetalImageProcessingOptions = .default
    ) -> URL? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                return nil
            }

            let target = Self.scaledDimensions(
                width: cgImage.width,
                height: cgImage.height,
                maxDimension: options.maxDimension
            )

            let needsResize = target.width != cgImage.width || target.height != cgImage.height
            let needsBlur = options.applyPrivacyBlur && options.blurSigma > 0.1
            guard needsResize || needsBlur else {
                return nil
            }

            let processedImage: CGImage?
            if capabilities.isMPSAvailable, let device, let commandQueue {
                processedImage = processWithMPS(
                    cgImage: cgImage,
                    targetWidth: target.width,
                    targetHeight: target.height,
                    blurSigma: needsBlur ? options.blurSigma : nil,
                    device: device,
                    commandQueue: commandQueue
                ) ?? processWithCoreGraphicsFallback(cgImage: cgImage, targetWidth: target.width, targetHeight: target.height)
            } else {
                processedImage = processWithCoreGraphicsFallback(
                    cgImage: cgImage,
                    targetWidth: target.width,
                    targetHeight: target.height
                )
            }

            guard let finalImage = processedImage else { return nil }
            return writeMetadataStrippedImage(finalImage, originalName: url.deletingPathExtension().lastPathComponent, quality: options.jpegQuality)
        }
    }

    private func processWithMPS(
        cgImage: CGImage,
        targetWidth: Int,
        targetHeight: Int,
        blurSigma: Float?,
        device: MTLDevice,
        commandQueue: MTLCommandQueue
    ) -> CGImage? {
        let loader = MTKTextureLoader(device: device)
        let loaderOptions: [MTKTextureLoader.Option: Any] = [
            .SRGB: false,
            .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
            .textureStorageMode: NSNumber(value: MTLStorageMode.shared.rawValue)
        ]

        guard let sourceTexture = try? loader.newTexture(cgImage: cgImage, options: loaderOptions) else {
            return nil
        }

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: targetWidth,
            height: targetHeight,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .shared

        guard let scaledTexture = device.makeTexture(descriptor: desc),
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return nil
        }

        let lanczos = lanczosKernel ?? MPSImageLanczosScale(device: device)
        lanczos.encode(commandBuffer: commandBuffer, sourceTexture: sourceTexture, destinationTexture: scaledTexture)

        let outputTexture: MTLTexture
        if let sigma = blurSigma, sigma > 0.1, let blurredTexture = device.makeTexture(descriptor: desc) {
            let blur = MPSImageGaussianBlur(device: device, sigma: sigma)
            blur.edgeMode = .clamp
            blur.encode(commandBuffer: commandBuffer, sourceTexture: scaledTexture, destinationTexture: blurredTexture)
            outputTexture = blurredTexture
        } else {
            outputTexture = scaledTexture
        }

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        return cgImageFromTexture(outputTexture)
    }

    private func cgImageFromTexture(_ texture: MTLTexture) -> CGImage? {
        let width = texture.width
        let height = texture.height
        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var rawBytes = [UInt8](repeating: 0, count: bytesPerRow * height)

        texture.getBytes(
            &rawBytes,
            bytesPerRow: bytesPerRow,
            from: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0
        )

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let provider = CGDataProvider(data: Data(rawBytes) as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    private func processWithCoreGraphicsFallback(
        cgImage: CGImage,
        targetWidth: Int,
        targetHeight: Int
    ) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return context.makeImage()
    }

    private func writeMetadataStrippedImage(
        _ image: CGImage,
        originalName: String,
        quality: CGFloat
    ) -> URL? {
        let tempDir = MemoryCompactor.ensureCleanScratchDirectory()

        let outURL = tempDir.appendingPathComponent("\(originalName)-\(UUID().uuidString.prefix(8)).jpg")
        guard let destination = CGImageDestinationCreateWithURL(
            outURL as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        // Writing only compression quality strips EXIF, GPS, and camera metadata.
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination) ? outURL : nil
    }
}

/// Zero-idle-draw MTKView backing native HUD overlays (loading/offline/error).
/// Remains paused (`isPaused = true`, `enableSetNeedsDisplay = true`) so idle GPU draw calls are zero.
@MainActor
public final class MetalHUDBackdropView: MTKView, MTKViewDelegate {
    private let commandQueue: MTLCommandQueue?
    private var clearColorRGBA: MTLClearColor = MTLClearColor(red: 0.08, green: 0.08, blue: 0.10, alpha: 1.0)

    public init(frame: CGRect = .zero) {
        let mtlDevice = MTLCreateSystemDefaultDevice()
        self.commandQueue = mtlDevice?.makeCommandQueue()
        super.init(frame: frame, device: mtlDevice)
        self.delegate = self
        self.isPaused = true
        self.enableSetNeedsDisplay = true
        self.framebufferOnly = true
        self.clearColor = clearColorRGBA
        self.layer?.isOpaque = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func updateBackdropTone(isDark: Bool) {
        clearColorRGBA = isDark
            ? MTLClearColor(red: 0.08, green: 0.08, blue: 0.10, alpha: 1.0)
            : MTLClearColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1.0)
        clearColor = clearColorRGBA
        setNeedsDisplay(bounds)
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        guard let commandQueue,
              let renderPass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPass) else {
            return
        }
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
