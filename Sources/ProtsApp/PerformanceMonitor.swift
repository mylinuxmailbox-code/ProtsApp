import Darwin
import Foundation

/// Lightweight point-in-time diagnostic snapshot for ProtsApp.
public struct PerformanceSnapshot: Sendable, Equatable {
    public let timestamp: Date
    public let residentMemoryBytes: UInt64
    public let cpuTimeSeconds: Double
    public let mainThreadLatencyMs: Double?
    public let lastWebViewLoadSeconds: Double?
    public let recoveryEventCount: Int
    public let errorEventCount: Int
    public let memoryPressureEventCount: Int
    public let metalDeviceName: String?
    public let isMPSAvailable: Bool
    public let isBackgroundThrottled: Bool

    public var residentMemoryMB: Double {
        Double(residentMemoryBytes) / (1024.0 * 1024.0)
    }
}

/// Actor isolating diagnostic state and off-main-thread Mach metric queries (`task_vm_info`).
public actor PerformanceMetricsStore {
    private var snapshots = BoundedRingBuffer<PerformanceSnapshot>(capacity: 64)
    private var recoveryEventCount: Int = 0
    private var errorEventCount: Int = 0
    private var memoryPressureEventCount: Int = 0
    private var lastWebViewLoadSeconds: Double?
    private var isBackgroundThrottled: Bool = false
    private let metalCapabilities: MetalCapabilities

    public init(metalCapabilities: MetalCapabilities) {
        self.metalCapabilities = metalCapabilities
    }

    public func recordWebViewLoadDuration(_ seconds: Double) {
        lastWebViewLoadSeconds = seconds
    }

    public func recordRecoveryEvent() {
        recoveryEventCount += 1
    }

    public func recordErrorEvent() {
        errorEventCount += 1
    }

    public func recordMemoryPressureEvent() {
        memoryPressureEventCount += 1
        snapshots.trimTo(maxCount: 10)
    }

    public func setBackgroundThrottled(_ throttled: Bool) {
        isBackgroundThrottled = throttled
    }

    public func captureSnapshot(mainThreadLatencyMs: Double?) -> PerformanceSnapshot {
        let memoryBytes = Self.queryPhysicalFootprintBytes()
        let cpuSeconds = Self.queryProcessCPUTimeSeconds()

        let snapshot = PerformanceSnapshot(
            timestamp: Date(),
            residentMemoryBytes: memoryBytes,
            cpuTimeSeconds: cpuSeconds,
            mainThreadLatencyMs: mainThreadLatencyMs,
            lastWebViewLoadSeconds: lastWebViewLoadSeconds,
            recoveryEventCount: recoveryEventCount,
            errorEventCount: errorEventCount,
            memoryPressureEventCount: memoryPressureEventCount,
            metalDeviceName: metalCapabilities.deviceName,
            isMPSAvailable: metalCapabilities.isMPSAvailable,
            isBackgroundThrottled: isBackgroundThrottled
        )

        snapshots.append(snapshot)
        return snapshot
    }

    public func recentSnapshots() -> [PerformanceSnapshot] {
        snapshots.elements
    }

    /// Uses `task_vm_info` (`phys_footprint`) for accurate Apple Silicon memory footprint reporting.
    private static func queryPhysicalFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPointer, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    private static func queryProcessCPUTimeSeconds() -> Double {
        var info = task_thread_times_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_thread_times_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                task_info(mach_task_self_, task_flavor_t(TASK_THREAD_TIMES_INFO), intPointer, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let user = Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1_000_000.0
        let system = Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1_000_000.0
        return user + system
    }
}

/// On-demand, event-driven performance diagnostics coordinator.
/// Does not continuously poll system metrics.
@MainActor
public final class PerformanceMonitor: ObservableObject {
    @Published private(set) public var latestSnapshot: PerformanceSnapshot?

    private let store: PerformanceMetricsStore
    private let storageStore: StorageStore?
    private var loadStartTime: CFAbsoluteTime?

    public init(
        metalCapabilities: MetalCapabilities = MetalCapabilities(isMetalAvailable: false, isMPSAvailable: false, deviceName: nil),
        storageStore: StorageStore? = nil
    ) {
        self.store = PerformanceMetricsStore(metalCapabilities: metalCapabilities)
        self.storageStore = storageStore
    }

    public func markLoadStarted() {
        loadStartTime = CFAbsoluteTimeGetCurrent()
    }

    public func markLoadFinished() {
        guard let start = loadStartTime else { return }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        loadStartTime = nil

        Task(priority: .utility) { [store, storageStore] in
            await store.recordWebViewLoadDuration(elapsed)
            let snapshot = await store.captureSnapshot(mainThreadLatencyMs: nil)
            await storageStore?.recordDiagnosticSnapshot(snapshot)
            await MainActor.run { [weak self] in
                self?.latestSnapshot = snapshot
            }
        }
    }

    public func recordRecoveryEvent() {
        Task(priority: .utility) { [store] in
            await store.recordRecoveryEvent()
        }
    }

    public func recordErrorEvent() {
        Task(priority: .utility) { [store] in
            await store.recordErrorEvent()
        }
    }

    public func recordMemoryPressureEvent() {
        Task(priority: .utility) { [store] in
            await store.recordMemoryPressureEvent()
        }
    }

    public func setBackgroundThrottled(_ throttled: Bool) {
        Task(priority: .utility) { [store] in
            await store.setBackgroundThrottled(throttled)
        }
    }

    /// Performs a single lightweight main-thread responsiveness probe and captures an off-main-thread snapshot.
    public func sampleNow() {
        let enqueueTime = CFAbsoluteTimeGetCurrent()
        DispatchQueue.main.async { [weak self] in
            let latencyMs = (CFAbsoluteTimeGetCurrent() - enqueueTime) * 1000.0
            guard let self else { return }
            Task(priority: .utility) { [store = self.store, storageStore = self.storageStore] in
                let snapshot = await store.captureSnapshot(mainThreadLatencyMs: latencyMs)
                await storageStore?.recordDiagnosticSnapshot(snapshot)
                await MainActor.run { [weak self] in
                    self?.latestSnapshot = snapshot
                }
            }
        }
    }
}
