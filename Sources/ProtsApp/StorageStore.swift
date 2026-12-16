import Foundation
import SQLite3

/// Background actor managing native SQLite3 storage in Write-Ahead Logging (WAL) mode
/// for lightweight preferences, notification deduplication history, and diagnostic snapshots.
public actor StorageStore {
    private var db: OpaquePointer?
    private let path: String
    private var preferenceCache: [String: String] = [:]
    private let transientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(path: String? = nil) {
        if let path {
            self.path = path
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let dir = appSupport.appendingPathComponent("ProtsApp", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.path = dir.appendingPathComponent("protsapp.sqlite").path
        }
        self.db = Self.openDatabase(at: self.path)
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private static func openDatabase(at path: String) -> OpaquePointer? {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return nil
        }

        // Configure SSD-friendly WAL mode, bounded page cache, mmap reads, and in-memory temp store.
        _ = sqlite3_exec(handle, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        _ = sqlite3_exec(handle, "PRAGMA synchronous=NORMAL;", nil, nil, nil)
        _ = sqlite3_exec(handle, "PRAGMA wal_autocheckpoint=1000;", nil, nil, nil)
        _ = sqlite3_exec(handle, "PRAGMA mmap_size=16777216;", nil, nil, nil)
        _ = sqlite3_exec(handle, "PRAGMA cache_size=-4000;", nil, nil, nil)
        _ = sqlite3_exec(handle, "PRAGMA temp_store=MEMORY;", nil, nil, nil)
        _ = sqlite3_exec(handle, "PRAGMA busy_timeout=2000;", nil, nil, nil)

        let schema = """
        CREATE TABLE IF NOT EXISTS preferences (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS notification_history (
            dedup_key TEXT PRIMARY KEY,
            delivered_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS diagnostic_snapshots (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp REAL NOT NULL,
            resident_memory_bytes INTEGER NOT NULL,
            cpu_time_seconds REAL NOT NULL,
            main_thread_latency_ms REAL,
            recovery_count INTEGER NOT NULL,
            error_count INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS scheduled_messages (
            id TEXT PRIMARY KEY,
            chat_query TEXT NOT NULL,
            message_body TEXT NOT NULL,
            scheduled_timestamp REAL NOT NULL,
            profile_mode TEXT NOT NULL,
            status TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS chat_customizations (
            chat_key TEXT PRIMARY KEY,
            custom_wallpaper_path TEXT,
            wallpaper_opacity REAL NOT NULL,
            wallpaper_blur_radius REAL NOT NULL,
            custom_sound_name TEXT
        );
        CREATE TABLE IF NOT EXISTS snippets (
            id TEXT PRIMARY KEY,
            command TEXT NOT NULL UNIQUE,
            expansion TEXT NOT NULL,
            is_enabled INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS offline_outbox (
            id TEXT PRIMARY KEY,
            chat_title TEXT NOT NULL,
            message_body TEXT NOT NULL,
            profile_mode TEXT NOT NULL,
            queued_at REAL NOT NULL,
            retry_count INTEGER NOT NULL,
            status TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS contact_crm (
            contact_key TEXT PRIMARY KEY,
            notes TEXT NOT NULL,
            tags TEXT NOT NULL,
            is_vip INTEGER NOT NULL,
            vip_sound_name TEXT,
            updated_at REAL NOT NULL
        );
        """
        _ = sqlite3_exec(handle, schema, nil, nil, nil)
        return handle
    }

    public func journalMode() -> String {
        guard let db else { return "unavailable" }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "PRAGMA journal_mode;", -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW,
              let cStr = sqlite3_column_text(stmt, 0) else {
            return "unknown"
        }
        return String(cString: cStr).lowercased()
    }

    public func pragmaInt(_ name: String) -> Int {
        guard let db else { return -1 }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "PRAGMA \(name);", -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW else {
            return -1
        }
        return Int(sqlite3_column_int(stmt, 0))
    }

    /// Runs a non-blocking passive WAL checkpoint (safe for idle/termination).
    public func passiveCheckpoint() {
        guard let db else { return }
        _ = sqlite3_exec(db, "PRAGMA wal_checkpoint(PASSIVE);", nil, nil, nil)
    }

    /// Returns current on-disk byte sizes for main DB, WAL, and SHM files.
    public func databaseFileSizes() -> (dbBytes: UInt64, walBytes: UInt64, shmBytes: UInt64) {
        let fm = FileManager.default
        func size(_ p: String) -> UInt64 {
            (try? fm.attributesOfItem(atPath: p)[.size] as? NSNumber)?.uint64Value ?? 0
        }
        return (size(path), size(path + "-wal"), size(path + "-shm"))
    }

    // MARK: - Preferences (Write-Coalesced for Unchanged Values)

    @discardableResult
    public func setPreference(_ value: String, forKey key: String) -> Bool {
        // Avoid redundant SSD writes when preference value is unchanged.
        if preferenceCache[key] == value {
            return false
        }
        preferenceCache[key] = value
        guard let db else { return false }
        let sql = "INSERT OR REPLACE INTO preferences (key, value, updated_at) VALUES (?, ?, ?);"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        sqlite3_bind_text(stmt, 1, key, -1, transientDestructor)
        sqlite3_bind_text(stmt, 2, value, -1, transientDestructor)
        sqlite3_bind_double(stmt, 3, Date().timeIntervalSince1970)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    public func preference(forKey key: String) -> String? {
        guard let db else { return nil }
        let sql = "SELECT value FROM preferences WHERE key = ?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_text(stmt, 1, key, -1, transientDestructor)
        guard sqlite3_step(stmt) == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) else {
            return nil
        }
        return String(cString: cStr)
    }

    // MARK: - Notification History

    public func recordNotificationKey(_ key: String, timestamp: Date = Date()) {
        guard let db else { return }
        let sql = "INSERT OR REPLACE INTO notification_history (dedup_key, delivered_at) VALUES (?, ?);"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, key, -1, transientDestructor)
        sqlite3_bind_double(stmt, 2, timestamp.timeIntervalSince1970)
        _ = sqlite3_step(stmt)
    }

    public func pruneOldNotificationHistory(olderThan seconds: TimeInterval = 3600) {
        guard let db else { return }
        let cutoff = Date().timeIntervalSince1970 - seconds
        let sql = "DELETE FROM notification_history WHERE delivered_at < ?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_double(stmt, 1, cutoff)
        _ = sqlite3_step(stmt)
    }

    // MARK: - Diagnostic Snapshots

    public func recordDiagnosticSnapshot(_ snapshot: PerformanceSnapshot) {
        guard let db else { return }
        let sql = """
        INSERT INTO diagnostic_snapshots
        (timestamp, resident_memory_bytes, cpu_time_seconds, main_thread_latency_ms, recovery_count, error_count)
        VALUES (?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_double(stmt, 1, snapshot.timestamp.timeIntervalSince1970)
        sqlite3_bind_int64(stmt, 2, Int64(bitPattern: snapshot.residentMemoryBytes))
        sqlite3_bind_double(stmt, 3, snapshot.cpuTimeSeconds)
        if let latency = snapshot.mainThreadLatencyMs {
            sqlite3_bind_double(stmt, 4, latency)
        } else {
            sqlite3_bind_null(stmt, 4)
        }
        sqlite3_bind_int(stmt, 5, Int32(snapshot.recoveryEventCount))
        sqlite3_bind_int(stmt, 6, Int32(snapshot.errorEventCount))
        _ = sqlite3_step(stmt)

        // Keep table bounded to last 200 snapshots.
        _ = sqlite3_exec(
            db,
            "DELETE FROM diagnostic_snapshots WHERE id NOT IN (SELECT id FROM diagnostic_snapshots ORDER BY id DESC LIMIT 200);",
            nil,
            nil,
            nil
        )
    }

    public func diagnosticSnapshotCount() -> Int {
        guard let db else { return 0 }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM diagnostic_snapshots;", -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW else {
            return 0
        }
        return Int(sqlite3_column_int(stmt, 0))
    }

    public func trimTransientData() {
        pruneOldNotificationHistory(olderThan: 300)
    }

    // MARK: - Scheduled Messages (SQLite WAL)

    public func saveScheduledMessage(_ msg: ScheduledMessage) {
        guard let db else { return }
        let sql = """
        INSERT OR REPLACE INTO scheduled_messages
        (id, chat_query, message_body, scheduled_timestamp, profile_mode, status, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, msg.id, -1, transientDestructor)
        sqlite3_bind_text(stmt, 2, msg.chatQuery, -1, transientDestructor)
        sqlite3_bind_text(stmt, 3, msg.messageBody, -1, transientDestructor)
        sqlite3_bind_double(stmt, 4, msg.scheduledAt.timeIntervalSince1970)
        sqlite3_bind_text(stmt, 5, msg.profileMode.rawValue, -1, transientDestructor)
        sqlite3_bind_text(stmt, 6, msg.status.rawValue, -1, transientDestructor)
        sqlite3_bind_double(stmt, 7, msg.createdAt.timeIntervalSince1970)
        _ = sqlite3_step(stmt)
    }

    public func loadScheduledMessages() -> [ScheduledMessage] {
        guard let db else { return [] }
        let sql = "SELECT id, chat_query, message_body, scheduled_timestamp, profile_mode, status, created_at FROM scheduled_messages ORDER BY scheduled_timestamp ASC;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        var results: [ScheduledMessage] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idC = sqlite3_column_text(stmt, 0),
                  let chatC = sqlite3_column_text(stmt, 1),
                  let bodyC = sqlite3_column_text(stmt, 2),
                  let modeC = sqlite3_column_text(stmt, 4),
                  let statusC = sqlite3_column_text(stmt, 5) else { continue }
            let mode = ProtsAppSessionMode(rawValue: String(cString: modeC)) ?? .standard
            let status = ScheduledMessageStatus(rawValue: String(cString: statusC)) ?? .pending
            results.append(ScheduledMessage(
                id: String(cString: idC),
                chatQuery: String(cString: chatC),
                messageBody: String(cString: bodyC),
                scheduledAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3)),
                profileMode: mode,
                status: status,
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 6))
            ))
        }
        return results
    }

    // MARK: - Per-Chat Customizations (SQLite WAL)

    public func saveChatCustomization(_ rule: ChatCustomizationRule) {
        guard let db else { return }
        let sql = """
        INSERT OR REPLACE INTO chat_customizations
        (chat_key, custom_wallpaper_path, wallpaper_opacity, wallpaper_blur_radius, custom_sound_name)
        VALUES (?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, rule.chatKey, -1, transientDestructor)
        if let wp = rule.customWallpaperPath {
            sqlite3_bind_text(stmt, 2, wp, -1, transientDestructor)
        } else {
            sqlite3_bind_null(stmt, 2)
        }
        sqlite3_bind_double(stmt, 3, rule.wallpaperOpacity)
        sqlite3_bind_double(stmt, 4, Double(rule.wallpaperBlurRadius))
        if let sound = rule.customSoundName {
            sqlite3_bind_text(stmt, 5, sound, -1, transientDestructor)
        } else {
            sqlite3_bind_null(stmt, 5)
        }
        _ = sqlite3_step(stmt)
    }

    public func loadChatCustomization(forKey key: String) -> ChatCustomizationRule? {
        guard let db else { return nil }
        let sql = "SELECT chat_key, custom_wallpaper_path, wallpaper_opacity, wallpaper_blur_radius, custom_sound_name FROM chat_customizations WHERE chat_key = ?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_text(stmt, 1, key, -1, transientDestructor)
        guard sqlite3_step(stmt) == SQLITE_ROW, let keyC = sqlite3_column_text(stmt, 0) else { return nil }
        let wp = sqlite3_column_text(stmt, 1).map { String(cString: $0) }
        let sound = sqlite3_column_text(stmt, 4).map { String(cString: $0) }
        return ChatCustomizationRule(
            chatKey: String(cString: keyC),
            customWallpaperPath: wp,
            wallpaperOpacity: sqlite3_column_double(stmt, 2),
            wallpaperBlurRadius: Float(sqlite3_column_double(stmt, 3)),
            customSoundName: sound
        )
    }

    // MARK: - Slash Snippets (SQLite WAL)

    public func saveSnippet(_ snippet: SlashSnippet) {
        guard let db else { return }
        let sql = "INSERT OR REPLACE INTO snippets (id, command, expansion, is_enabled) VALUES (?, ?, ?, ?);"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, snippet.id, -1, transientDestructor)
        sqlite3_bind_text(stmt, 2, snippet.command, -1, transientDestructor)
        sqlite3_bind_text(stmt, 3, snippet.expansion, -1, transientDestructor)
        sqlite3_bind_int(stmt, 4, snippet.isEnabled ? 1 : 0)
        _ = sqlite3_step(stmt)
    }

    public func loadSnippets() -> [SlashSnippet] {
        guard let db else { return [] }
        let sql = "SELECT id, command, expansion, is_enabled FROM snippets ORDER BY command ASC;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        var items: [SlashSnippet] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idC = sqlite3_column_text(stmt, 0),
                  let cmdC = sqlite3_column_text(stmt, 1),
                  let expC = sqlite3_column_text(stmt, 2) else { continue }
            items.append(SlashSnippet(
                id: String(cString: idC),
                command: String(cString: cmdC),
                expansion: String(cString: expC),
                isEnabled: sqlite3_column_int(stmt, 3) != 0
            ))
        }
        return items
    }

    public func deleteSnippet(id: String) {
        guard let db else { return }
        let sql = "DELETE FROM snippets WHERE id = ?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, id, -1, transientDestructor)
        _ = sqlite3_step(stmt)
    }

    // MARK: - Offline Outbox (SQLite WAL)

    public func saveOutboxMessage(_ msg: OutboxMessage) {
        guard let db else { return }
        let sql = """
        INSERT OR REPLACE INTO offline_outbox
        (id, chat_title, message_body, profile_mode, queued_at, retry_count, status)
        VALUES (?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, msg.id, -1, transientDestructor)
        sqlite3_bind_text(stmt, 2, msg.chatTitle, -1, transientDestructor)
        sqlite3_bind_text(stmt, 3, msg.messageBody, -1, transientDestructor)
        sqlite3_bind_text(stmt, 4, msg.profileMode.rawValue, -1, transientDestructor)
        sqlite3_bind_double(stmt, 5, msg.queuedAt.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 6, Int32(msg.retryCount))
        sqlite3_bind_text(stmt, 7, msg.status.rawValue, -1, transientDestructor)
        _ = sqlite3_step(stmt)
    }

    public func loadOutboxMessages() -> [OutboxMessage] {
        guard let db else { return [] }
        let sql = "SELECT id, chat_title, message_body, profile_mode, queued_at, retry_count, status FROM offline_outbox ORDER BY queued_at ASC;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        var items: [OutboxMessage] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idC = sqlite3_column_text(stmt, 0),
                  let chatC = sqlite3_column_text(stmt, 1),
                  let bodyC = sqlite3_column_text(stmt, 2),
                  let modeC = sqlite3_column_text(stmt, 3),
                  let statusC = sqlite3_column_text(stmt, 6) else { continue }
            items.append(OutboxMessage(
                id: String(cString: idC),
                chatTitle: String(cString: chatC),
                messageBody: String(cString: bodyC),
                profileMode: ProtsAppSessionMode(rawValue: String(cString: modeC)) ?? .standard,
                queuedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
                retryCount: Int(sqlite3_column_int(stmt, 5)),
                status: OutboxMessageStatus(rawValue: String(cString: statusC)) ?? .queued
            ))
        }
        return items
    }

    // MARK: - Contact CRM (SQLite WAL)

    public func saveContactCRM(_ record: ContactCRMRecord) {
        guard let db else { return }
        let sql = """
        INSERT OR REPLACE INTO contact_crm
        (contact_key, notes, tags, is_vip, vip_sound_name, updated_at)
        VALUES (?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, record.contactKey, -1, transientDestructor)
        sqlite3_bind_text(stmt, 2, record.notes, -1, transientDestructor)
        sqlite3_bind_text(stmt, 3, record.tags, -1, transientDestructor)
        sqlite3_bind_int(stmt, 4, record.isVIP ? 1 : 0)
        if let sound = record.vipSoundName {
            sqlite3_bind_text(stmt, 5, sound, -1, transientDestructor)
        } else {
            sqlite3_bind_null(stmt, 5)
        }
        sqlite3_bind_double(stmt, 6, record.updatedAt.timeIntervalSince1970)
        _ = sqlite3_step(stmt)
    }

    public func loadContactCRM(forKey key: String) -> ContactCRMRecord? {
        guard let db else { return nil }
        let sql = "SELECT contact_key, notes, tags, is_vip, vip_sound_name, updated_at FROM contact_crm WHERE contact_key = ?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_text(stmt, 1, key, -1, transientDestructor)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let keyC = sqlite3_column_text(stmt, 0),
              let notesC = sqlite3_column_text(stmt, 1),
              let tagsC = sqlite3_column_text(stmt, 2) else { return nil }
        let sound = sqlite3_column_text(stmt, 4).map { String(cString: $0) }
        return ContactCRMRecord(
            contactKey: String(cString: keyC),
            notes: String(cString: notesC),
            tags: String(cString: tagsC),
            isVIP: sqlite3_column_int(stmt, 3) != 0,
            vipSoundName: sound,
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
        )
    }
}
