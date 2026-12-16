import Darwin
import Foundation
import Metal
import MetalPerformanceShaders
#if canImport(FoundationModels)
import FoundationModels
#endif
#if canImport(Translation)
import Translation
#endif
#if canImport(AppIntents)
import AppIntents
#endif

/// Logical compatibility tiers for progressive feature enablement.
public enum CompatibilityTier: Int, Codable, CaseIterable, Comparable, Sendable {
    case tier1Core = 1              // macOS 14.0+
    case tier2ModernMacOS = 2       // macOS 15.0+
    case tier3AppleIntelligence = 3 // macOS 26.0+ with available Apple Intelligence
    case tier4NextGen = 4           // macOS 27.0+ with M3+ preferred performance tier

    public static func < (lhs: CompatibilityTier, rhs: CompatibilityTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var displayName: String {
        switch self {
        case .tier1Core: return "Tier 1 — Core Compatibility (macOS 14+)"
        case .tier2ModernMacOS: return "Tier 2 — Modern macOS (macOS 15+)"
        case .tier3AppleIntelligence: return "Tier 3 — Apple Intelligence (macOS 26+)"
        case .tier4NextGen: return "Tier 4 — Next-Gen Apple Silicon (macOS 27+)"
        }
    }
}

public enum AppleSiliconGeneration: String, Codable, Equatable, Sendable {
    case m1 = "Apple M1"
    case m2 = "Apple M2"
    case m3OrNewer = "Apple M3+"
    case unknown = "Unknown"
}

public struct HardwareProfile: Equatable, Sendable {
    public let architecture: String
    public let isAppleSilicon: Bool
    public let chipGeneration: AppleSiliconGeneration
    public let physicalMemoryBytes: UInt64
    public let cpuCoreCount: Int
    public let isMetalAvailable: Bool
    public let isMPSAvailable: Bool
    public let metalDeviceName: String?
    public let recommendedMaxWorkingSetBytes: UInt64
    public let thermalState: ProcessInfo.ThermalState
    public let isLowPowerMode: Bool

    public var physicalMemoryGB: Double {
        Double(physicalMemoryBytes) / (1024.0 * 1024.0 * 1024.0)
    }
}

public struct FrameworkAvailabilityRegistry: Equatable, Sendable {
    public let foundationModelsImported: Bool
    public let foundationModelsRuntimeAvailable: Bool
    public let translationImported: Bool
    public let translationOSAvailable: Bool
    public let appIntentsImported: Bool
    public let metalAvailable: Bool
    public let mpsAvailable: Bool
    public let userNotificationsAvailable: Bool
    public let localAuthenticationAvailable: Bool
    public let avFoundationAvailable: Bool
}

public enum ProtsAppFeatureID: String, CaseIterable, Codable, Equatable, Sendable {
    case coreWhatsAppWeb
    case onDeviceTranslation
    case localAppleIntelligence
    case appIntentsAutomation
    case gpuImageEnhancement
    case notificationQuickReply
    case privacyBlurShield
    case voiceNoteVisualizer
    case slashSnippetsAndDropTray
    case visionOCR
    case offlineOutbox
    case encryptedChatExport
    case vipContactCRM
}

public enum FeatureAvailabilityState: String, Codable, Equatable, Sendable {
    case available
    case availableWithLimitations
    case requiresNewerOS
    case requiresSupportedHardware
    case requiresFramework
    case requiresPermission
    case requiresLanguageResource
    case temporarilyUnavailable
    case disabledByPrivacyMode
    case unsupported
}

public struct ProtsAppFeatureCapability: Equatable, Identifiable, Sendable {
    public let id: ProtsAppFeatureID
    public let displayName: String
    public let requiredOSVersion: String
    public let requiredFrameworks: [String]
    public let state: FeatureAvailabilityState
    public let reason: String?
    public let isExperimental: Bool
    public let supportsFallback: Bool

    public var isUsable: Bool {
        state == .available || state == .availableWithLimitations
    }
}

public enum AdaptivePerformanceMode: String, Codable, CaseIterable, Equatable, Sendable {
    case automatic
    case balanced
    case performance
    case batterySaver

    public var displayName: String {
        switch self {
        case .automatic: return "Automatic"
        case .balanced: return "Balanced"
        case .performance: return "Performance"
        case .batterySaver: return "Battery Saver"
        }
    }
}

/// Injectable environment snapshot enabling deterministic unit tests across simulated macOS & hardware configs.
public struct CapabilityEnvironmentSnapshot: Equatable, Sendable {
    public let osVersion: OperatingSystemVersion
    public let hardware: HardwareProfile
    public let frameworks: FrameworkAvailabilityRegistry
    public let sessionMode: ProtsAppSessionMode
    public let isVaultLocked: Bool

    public static func == (lhs: CapabilityEnvironmentSnapshot, rhs: CapabilityEnvironmentSnapshot) -> Bool {
        lhs.osVersion.majorVersion == rhs.osVersion.majorVersion &&
        lhs.osVersion.minorVersion == rhs.osVersion.minorVersion &&
        lhs.osVersion.patchVersion == rhs.osVersion.patchVersion &&
        lhs.hardware == rhs.hardware &&
        lhs.frameworks == rhs.frameworks &&
        lhs.sessionMode == rhs.sessionMode &&
        lhs.isVaultLocked == rhs.isVaultLocked
    }
}

/// Central authority for determining feature support, compatibility tier, and adaptive performance profile.
@MainActor
public final class CapabilityManager: ObservableObject {
    @Published private(set) public var hardware: HardwareProfile
    @Published private(set) public var frameworks: FrameworkAvailabilityRegistry
    @Published private(set) public var currentCompatibilityTier: CompatibilityTier
    @Published private(set) public var features: [ProtsAppFeatureID: ProtsAppFeatureCapability] = [:]
    @Published public var adaptivePerformanceMode: AdaptivePerformanceMode = .automatic
    @Published public var isSettingsPresented: Bool = false

    public private(set) var detectedOSVersionString: String

    public init(snapshot: CapabilityEnvironmentSnapshot? = nil) {
        let env = snapshot ?? Self.captureLiveEnvironment(sessionMode: .standard, isVaultLocked: false)
        self.hardware = env.hardware
        self.frameworks = env.frameworks
        self.detectedOSVersionString = "\(env.osVersion.majorVersion).\(env.osVersion.minorVersion).\(env.osVersion.patchVersion)"
        self.currentCompatibilityTier = Self.resolveCompatibilityTier(env: env)
        self.features = Self.evaluateFeatures(env: env)
    }

    public func refreshCapabilities(
        sessionMode: ProtsAppSessionMode = .standard,
        isVaultLocked: Bool = false,
        overrideSnapshot: CapabilityEnvironmentSnapshot? = nil
    ) {
        let env = overrideSnapshot ?? Self.captureLiveEnvironment(sessionMode: sessionMode, isVaultLocked: isVaultLocked)
        self.hardware = env.hardware
        self.frameworks = env.frameworks
        self.detectedOSVersionString = "\(env.osVersion.majorVersion).\(env.osVersion.minorVersion).\(env.osVersion.patchVersion)"
        self.currentCompatibilityTier = Self.resolveCompatibilityTier(env: env)
        self.features = Self.evaluateFeatures(env: env)
    }

    public func capability(for id: ProtsAppFeatureID) -> ProtsAppFeatureCapability? {
        features[id]
    }

    public func isAvailable(_ id: ProtsAppFeatureID) -> Bool {
        features[id]?.isUsable ?? false
    }

    public func unavailableReason(for id: ProtsAppFeatureID) -> String? {
        features[id]?.reason
    }

    /// Maps the adaptive performance mode + live thermal/power/memory state to a CSS PerformanceProfile.
    public var recommendedPerformanceProfile: PerformanceProfile {
        switch adaptivePerformanceMode {
        case .performance:
            return .off
        case .balanced:
            return .balanced
        case .batterySaver:
            return .aggressive
        case .automatic:
            if hardware.isLowPowerMode || hardware.thermalState == .serious || hardware.thermalState == .critical {
                return .aggressive
            }
            if hardware.physicalMemoryGB < 12.0 {
                return .balanced
            }
            return .balanced
        }
    }

    // MARK: - Pure Evaluation Logic

    public nonisolated static func resolveCompatibilityTier(env: CapabilityEnvironmentSnapshot) -> CompatibilityTier {
        let major = env.osVersion.majorVersion
        if major >= 27 && env.hardware.chipGeneration == .m3OrNewer && env.frameworks.foundationModelsRuntimeAvailable {
            return .tier4NextGen
        }
        if major >= 26 && env.frameworks.foundationModelsRuntimeAvailable {
            return .tier3AppleIntelligence
        }
        if major >= 15 {
            return .tier2ModernMacOS
        }
        return .tier1Core
    }

    public nonisolated static func evaluateFeatures(
        env: CapabilityEnvironmentSnapshot
    ) -> [ProtsAppFeatureID: ProtsAppFeatureCapability] {
        var map: [ProtsAppFeatureID: ProtsAppFeatureCapability] = [:]

        // 1. Core WhatsApp Web
        map[.coreWhatsAppWeb] = ProtsAppFeatureCapability(
            id: .coreWhatsAppWeb,
            displayName: "Core WhatsApp Web",
            requiredOSVersion: "macOS 14.0+",
            requiredFrameworks: ["WebKit", "AppKit"],
            state: .available,
            reason: nil,
            isExperimental: false,
            supportsFallback: false
        )

        // 2. On-Device Translation (macOS 15+ & Translation framework)
        let transState: FeatureAvailabilityState
        let transReason: String?
        if env.isVaultLocked {
            transState = .disabledByPrivacyMode
            transReason = "Translation is disabled while Encrypted Vault is locked."
        } else if env.osVersion.majorVersion < 15 {
            transState = .requiresNewerOS
            transReason = "Offline translation requires macOS 15 or later."
        } else if !env.frameworks.translationImported || !env.frameworks.translationOSAvailable {
            transState = .requiresFramework
            transReason = "Apple Translation framework is unavailable on this Mac."
        } else {
            transState = .available
            transReason = nil
        }
        map[.onDeviceTranslation] = ProtsAppFeatureCapability(
            id: .onDeviceTranslation,
            displayName: "On-Device Translation",
            requiredOSVersion: "macOS 15.0+",
            requiredFrameworks: ["Translation"],
            state: transState,
            reason: transReason,
            isExperimental: false,
            supportsFallback: false
        )

        // 3. Local Apple Intelligence (FoundationModels runtime availability)
        let aiState: FeatureAvailabilityState
        let aiReason: String?
        if env.isVaultLocked {
            aiState = .disabledByPrivacyMode
            aiReason = "Local AI summarization is disabled while Encrypted Vault is locked."
        } else if env.osVersion.majorVersion < 26 {
            aiState = .availableWithLimitations
            aiReason = "Apple Intelligence requires macOS 26+. Using deterministic local extractive fallback."
        } else if !env.frameworks.foundationModelsRuntimeAvailable {
            aiState = .availableWithLimitations
            aiReason = "Apple Intelligence is unavailable on this Mac. Using deterministic local extractive fallback."
        } else {
            aiState = .available
            aiReason = nil
        }
        map[.localAppleIntelligence] = ProtsAppFeatureCapability(
            id: .localAppleIntelligence,
            displayName: "On-Device Apple Intelligence",
            requiredOSVersion: "macOS 26.0+",
            requiredFrameworks: ["FoundationModels"],
            state: aiState,
            reason: aiReason,
            isExperimental: false,
            supportsFallback: true
        )

        // 4. AppIntents Automation
        let intentsState: FeatureAvailabilityState = env.frameworks.appIntentsImported ? .available : .requiresFramework
        map[.appIntentsAutomation] = ProtsAppFeatureCapability(
            id: .appIntentsAutomation,
            displayName: "Apple Shortcuts & Focus Filters",
            requiredOSVersion: "macOS 14.0+",
            requiredFrameworks: ["AppIntents"],
            state: intentsState,
            reason: intentsState == .available ? nil : "AppIntents framework is unavailable.",
            isExperimental: false,
            supportsFallback: false
        )

        // 5. GPU Image Enhancement (Metal + MPS)
        let gpuState: FeatureAvailabilityState
        let gpuReason: String?
        if env.frameworks.metalAvailable && env.frameworks.mpsAvailable {
            gpuState = .available
            gpuReason = nil
        } else {
            gpuState = .availableWithLimitations
            gpuReason = "Metal Performance Shaders unavailable; using CoreGraphics/ImageIO CPU fallback."
        }
        map[.gpuImageEnhancement] = ProtsAppFeatureCapability(
            id: .gpuImageEnhancement,
            displayName: "Metal MPS Image Pre-Processing",
            requiredOSVersion: "macOS 14.0+",
            requiredFrameworks: ["Metal", "MetalPerformanceShaders"],
            state: gpuState,
            reason: gpuReason,
            isExperimental: false,
            supportsFallback: true
        )

        // 6. Notification Inline Quick Reply
        let qrState: FeatureAvailabilityState
        let qrReason: String?
        if env.isVaultLocked {
            qrState = .disabledByPrivacyMode
            qrReason = "Quick Reply is disabled while Encrypted Vault is locked."
        } else if env.sessionMode == .ephemeral {
            qrState = .disabledByPrivacyMode
            qrReason = "Quick Reply is restricted in Ephemeral RAM-Only mode."
        } else {
            qrState = .available
            qrReason = nil
        }
        map[.notificationQuickReply] = ProtsAppFeatureCapability(
            id: .notificationQuickReply,
            displayName: "Notification Inline Quick Reply",
            requiredOSVersion: "macOS 14.0+",
            requiredFrameworks: ["UserNotifications"],
            state: qrState,
            reason: qrReason,
            isExperimental: false,
            supportsFallback: true
        )

        // 7. Privacy Blur Shield
        map[.privacyBlurShield] = ProtsAppFeatureCapability(
            id: .privacyBlurShield,
            displayName: "Privacy Blur Hover Shield & Declutter",
            requiredOSVersion: "macOS 14.0+",
            requiredFrameworks: ["WebKit"],
            state: .available,
            reason: nil,
            isExperimental: false,
            supportsFallback: false
        )

        // 8. Voice-Note Visualizer
        map[.voiceNoteVisualizer] = ProtsAppFeatureCapability(
            id: .voiceNoteVisualizer,
            displayName: "Voice-Note Metal Visualizer & Speed",
            requiredOSVersion: "macOS 14.0+",
            requiredFrameworks: ["MetalKit", "WebKit"],
            state: env.frameworks.metalAvailable ? .available : .availableWithLimitations,
            reason: env.frameworks.metalAvailable ? nil : "Metal unavailable; playback speed controls remain active.",
            isExperimental: false,
            supportsFallback: true
        )

        // 9. Slash Snippets & Compression Tray
        map[.slashSnippetsAndDropTray] = ProtsAppFeatureCapability(
            id: .slashSnippetsAndDropTray,
            displayName: "Slash Snippets & Compression Tray",
            requiredOSVersion: "macOS 14.0+",
            requiredFrameworks: ["SQLite3", "AVFoundation"],
            state: .available,
            reason: nil,
            isExperimental: false,
            supportsFallback: true
        )

        // 10. Apple Vision OCR Lightbox (macOS 14.0+)
        map[.visionOCR] = ProtsAppFeatureCapability(
            id: .visionOCR,
            displayName: "Apple Vision OCR & Media Lightbox",
            requiredOSVersion: "macOS 14.0+",
            requiredFrameworks: ["Vision", "Metal"],
            state: .available,
            reason: nil,
            isExperimental: false,
            supportsFallback: true
        )

        // 11. NWPathMonitor Offline Outbox Queue (macOS 14.0+)
        map[.offlineOutbox] = ProtsAppFeatureCapability(
            id: .offlineOutbox,
            displayName: "Offline Outbox Auto-Retry Queue",
            requiredOSVersion: "macOS 14.0+",
            requiredFrameworks: ["Network", "SQLite3"],
            state: .available,
            reason: nil,
            isExperimental: false,
            supportsFallback: false
        )

        // 12. CryptoKit Encrypted Chat Exporter (macOS 14.0+)
        let exportState: FeatureAvailabilityState = env.isVaultLocked ? .disabledByPrivacyMode : .available
        map[.encryptedChatExport] = ProtsAppFeatureCapability(
            id: .encryptedChatExport,
            displayName: "Encrypted Chat Exporter (.protsvault)",
            requiredOSVersion: "macOS 14.0+",
            requiredFrameworks: ["CryptoKit"],
            state: exportState,
            reason: env.isVaultLocked ? "Chat export is disabled while Encrypted Vault is locked." : nil,
            isExperimental: false,
            supportsFallback: false
        )

        // 13. VIP Priority Alerts & Contact CRM (macOS 14.0+)
        map[.vipContactCRM] = ProtsAppFeatureCapability(
            id: .vipContactCRM,
            displayName: "VIP Priority Alerts & Contact CRM",
            requiredOSVersion: "macOS 14.0+",
            requiredFrameworks: ["SQLite3", "AppKit"],
            state: .available,
            reason: nil,
            isExperimental: false,
            supportsFallback: false
        )

        return map
    }

    // MARK: - Live System Detection

    public nonisolated static func captureLiveEnvironment(
        sessionMode: ProtsAppSessionMode,
        isVaultLocked: Bool
    ) -> CapabilityEnvironmentSnapshot {
        let proc = ProcessInfo.processInfo
        let osVer = proc.operatingSystemVersion

        #if arch(arm64)
        let arch = "arm64"
        let isAppleSilicon = true
        #else
        let arch = "x86_64"
        let isAppleSilicon = false
        #endif

        let brandString = sysctlString("machdep.cpu.brand_string") ?? ""
        let chipGen = parseChipGeneration(brandString: brandString)

        let mtlDevice = MTLCreateSystemDefaultDevice()
        let isMetal = mtlDevice != nil
        let isMPS = mtlDevice.map { MPSSupportsMTLDevice($0) } ?? false

        let hardware = HardwareProfile(
            architecture: arch,
            isAppleSilicon: isAppleSilicon,
            chipGeneration: chipGen,
            physicalMemoryBytes: proc.physicalMemory,
            cpuCoreCount: proc.processorCount,
            isMetalAvailable: isMetal,
            isMPSAvailable: isMPS,
            metalDeviceName: mtlDevice?.name,
            recommendedMaxWorkingSetBytes: mtlDevice?.recommendedMaxWorkingSetSize ?? 0,
            thermalState: proc.thermalState,
            isLowPowerMode: proc.isLowPowerModeEnabled
        )

        #if canImport(FoundationModels)
        let fmImported = true
        #else
        let fmImported = false
        #endif

        #if canImport(Translation)
        let transImported = true
        #else
        let transImported = false
        #endif

        #if canImport(AppIntents)
        let intentsImported = true
        #else
        let intentsImported = false
        #endif

        let frameworks = FrameworkAvailabilityRegistry(
            foundationModelsImported: fmImported,
            foundationModelsRuntimeAvailable: LocalAIAssistant.isFoundationModelsAvailable(),
            translationImported: transImported,
            translationOSAvailable: osVer.majorVersion >= 15,
            appIntentsImported: intentsImported,
            metalAvailable: isMetal,
            mpsAvailable: isMPS,
            userNotificationsAvailable: true,
            localAuthenticationAvailable: true,
            avFoundationAvailable: true
        )

        return CapabilityEnvironmentSnapshot(
            osVersion: osVer,
            hardware: hardware,
            frameworks: frameworks,
            sessionMode: sessionMode,
            isVaultLocked: isVaultLocked
        )
    }

    public nonisolated static func parseChipGeneration(brandString: String) -> AppleSiliconGeneration {
        let lower = brandString.lowercased()
        if lower.contains("m3") || lower.contains("m4") || lower.contains("m5") || lower.contains("m6") {
            return .m3OrNewer
        }
        if lower.contains("m2") {
            return .m2
        }
        if lower.contains("m1") {
            return .m1
        }
        return .unknown
    }

    private nonisolated static func sysctlString(_ name: String) -> String? {
        var size: size_t = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }
}
