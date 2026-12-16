import Foundation
import WebKit

/// Configurable retention window for automated stale sticker/GIF/media cache pruning.
public enum MediaRetentionPolicy: Int, Codable, CaseIterable, Equatable, Sendable {
    case off = 0
    case days7 = 7
    case days14 = 14
    case days30 = 30

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .days7: return "7 Days"
        case .days14: return "14 Days"
        case .days30: return "30 Days"
        }
    }
}

/// Summary of a storage garbage collection or dry-run pass.
public struct StorageGCReport: Equatable, Sendable {
    public let timestamp: Date
    public let dryRun: Bool
    public let purgedRecordCount: Int
    public let tempFilesRemoved: Int

    public init(
        timestamp: Date = Date(),
        dryRun: Bool,
        purgedRecordCount: Int,
        tempFilesRemoved: Int
    ) {
        self.timestamp = timestamp
        self.dryRun = dryRun
        self.purgedRecordCount = purgedRecordCount
        self.tempFilesRemoved = tempFilesRemoved
    }
}

/// Safely prunes stale WhatsApp Web sticker/GIF/media IndexedDB caches and temporary upload files
/// while strictly protecting authentication, Signal/Noise keypairs, and session stores.
@MainActor
public final class StorageGarbageCollector: ObservableObject {
    public nonisolated static let messageHandlerName = "storageCleanerHandler"

    /// CRITICAL SAFETY INVARIANT: These database/store names must NEVER be pruned or mutated.
    public nonisolated static let protectedAuthStoreKeywords: [String] = [
        "wawc", "signal", "auth", "session", "key", "identity", "prekey", "credential", "login", "model-storage"
    ]

    /// Disposable media/sticker/GIF object store patterns eligible for age-based pruning.
    public nonisolated static let disposableMediaStoreKeywords: [String] = [
        "lru-media", "sticker", "gif", "media-cache", "thumb", "blob-cache"
    ]

    @Published public var retentionPolicy: MediaRetentionPolicy = .days14
    @Published private(set) public var lastReport: StorageGCReport?

    public init() {}

    /// Pure, testable invariant check: returns `true` ONLY for disposable media/sticker/GIF stores
    /// and ALWAYS `false` for any authentication, Signal, or session store.
    public nonisolated static func isSafeToPruneStore(_ storeName: String) -> Bool {
        let lower = storeName.lowercased()
        if protectedAuthStoreKeywords.contains(where: { lower.contains($0) }) {
            return false
        }
        return disposableMediaStoreKeywords.contains(where: { lower.contains($0) })
    }

    /// Generates a safe JavaScript snippet that inspects IndexedDB disposable media/sticker stores
    /// older than `retentionDays` and either estimates (`dryRun: true`) or deletes them.
    public nonisolated static func makeIndexedDBPruneScript(retentionDays: Int, dryRun: Bool) -> String {
        guard retentionDays > 0 else { return "" }
        let cutoffMs = Int64(Date().timeIntervalSince1970 * 1000) - Int64(retentionDays) * 86_400_000

        return """
        (async function() {
            'use strict';
            const PROTECTED = ['wawc', 'signal', 'auth', 'session', 'key', 'identity', 'prekey', 'credential', 'login', 'model-storage'];
            const DISPOSABLE = ['lru-media', 'sticker', 'gif', 'media-cache', 'thumb', 'blob-cache'];
            const CUTOFF_MS = \(cutoffMs);
            const DRY_RUN = \(dryRun ? "true" : "false");
            let count = 0;

            function isSafeStore(name) {
                const lower = String(name || '').toLowerCase();
                if (PROTECTED.some(function(p) { return lower.includes(p); })) { return false; }
                return DISPOSABLE.some(function(d) { return lower.includes(d); });
            }

            try {
                if (typeof indexedDB !== 'undefined' && typeof indexedDB.databases === 'function') {
                    const dbs = await indexedDB.databases();
                    for (const dbInfo of dbs) {
                        if (!dbInfo.name || !isSafeStore(dbInfo.name)) { continue; }
                        await new Promise(function(resolve) {
                            const req = indexedDB.open(dbInfo.name);
                            req.onerror = function() { resolve(); };
                            req.onsuccess = function() {
                                const db = req.result;
                                const stores = Array.from(db.objectStoreNames).filter(isSafeStore);
                                if (stores.length === 0) { db.close(); resolve(); return; }
                                const mode = DRY_RUN ? 'readonly' : 'readwrite';
                                const tx = db.transaction(stores, mode);
                                for (const sName of stores) {
                                    const store = tx.objectStore(sName);
                                    const cursorReq = store.openCursor();
                                    cursorReq.onsuccess = function(e) {
                                        const cursor = e.target.result;
                                        if (!cursor) { return; }
                                        const val = cursor.value;
                                        const ts = val && (val.timestamp || val.lastUsed || val.t || 0);
                                        if (ts > 0 && ts < CUTOFF_MS) {
                                            count++;
                                            if (!DRY_RUN) { cursor.delete(); }
                                        }
                                        cursor.continue();
                                    };
                                }
                                tx.oncomplete = function() { db.close(); resolve(); };
                                tx.onerror = function() { db.close(); resolve(); };
                            };
                        });
                    }
                }
            } catch (_) {}

            try {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(messageHandlerName)) {
                    window.webkit.messageHandlers.\(messageHandlerName).postMessage({
                        dryRun: DRY_RUN,
                        purgedRecordCount: count
                    });
                }
            } catch (_) {}
        })();
        """
    }

    /// Sweeps temporary GPU-processed upload images older than `maxAgeSeconds` (default 1 hour).
    public nonisolated static func sweepTempMediaDirectory(
        directory: URL? = nil,
        olderThan maxAgeSeconds: TimeInterval = 3600,
        now: Date = Date()
    ) -> Int {
        let dir = directory ?? FileManager.default.temporaryDirectory.appendingPathComponent("ProtsAppMedia", isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var removed = 0
        for url in items {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            let modified = values?.contentModificationDate ?? .distantPast
            if now.timeIntervalSince(modified) >= maxAgeSeconds {
                if (try? FileManager.default.removeItem(at: url)) != nil {
                    removed += 1
                }
            }
        }
        return removed
    }

    public func recordReport(dryRun: Bool, purgedRecordCount: Int, tempFilesRemoved: Int) {
        lastReport = StorageGCReport(
            dryRun: dryRun,
            purgedRecordCount: purgedRecordCount,
            tempFilesRemoved: tempFilesRemoved
        )
    }
}
