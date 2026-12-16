import Foundation

/// Bounded O(1)-memory ring buffer for application-owned diagnostic and recent-event histories.
/// Never used for user-created content, scheduled messages, or offline outbox items.
public struct BoundedRingBuffer<Element: Sendable>: Sendable {
    public let capacity: Int
    private var storage: [Element] = []

    public init(capacity: Int = 64) {
        self.capacity = max(1, min(capacity, 64))
        self.storage.reserveCapacity(self.capacity)
    }

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }
    public var elements: [Element] { storage }

    public mutating func append(_ element: Element) {
        if storage.count >= capacity {
            storage.removeFirst(storage.count - capacity + 1)
        }
        storage.append(element)
    }

    public mutating func trimTo(maxCount: Int) {
        let keep = max(0, min(maxCount, capacity))
        if storage.count > keep {
            storage.removeFirst(storage.count - keep)
        }
    }

    public mutating func removeAll() {
        storage.removeAll(keepingCapacity: false)
    }
}

/// Manages ProtsApp-owned scratch directory hygiene (backup exclusion + Spotlight exclusion marker).
/// Never modifies WhatsApp-owned WebKit databases, cookies, or user original files.
public enum MemoryCompactor {
    public static func ensureCleanScratchDirectory(at directory: URL? = nil) -> URL {
        let dir = directory ?? FileManager.default.temporaryDirectory.appendingPathComponent("ProtsAppMedia", isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // Exclude transient upload scratch directory from Time Machine backups.
        var mutableDir = dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableDir.setResourceValues(values)

        // Drop Spotlight exclusion marker so mdworker does not index transient media copies.
        let marker = dir.appendingPathComponent(".metadata_never_index")
        if !fm.fileExists(atPath: marker.path) {
            fm.createFile(atPath: marker.path, contents: Data())
        }
        return dir
    }
}
