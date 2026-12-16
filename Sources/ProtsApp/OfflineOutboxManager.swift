import Dispatch
import Foundation
import Network

public enum OutboxMessageStatus: String, Codable, Equatable, Sendable {
    case queued
    case dispatched
    case failed
}

public struct OutboxMessage: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let chatTitle: String
    public let messageBody: String
    public let profileMode: ProtsAppSessionMode
    public let queuedAt: Date
    public var retryCount: Int
    public var status: OutboxMessageStatus

    public init(
        id: String = UUID().uuidString,
        chatTitle: String,
        messageBody: String,
        profileMode: ProtsAppSessionMode,
        queuedAt: Date = Date(),
        retryCount: Int = 0,
        status: OutboxMessageStatus = .queued
    ) {
        self.id = id
        self.chatTitle = chatTitle
        self.messageBody = messageBody
        self.profileMode = profileMode
        self.queuedAt = queuedAt
        self.retryCount = retryCount
        self.status = status
    }
}

/// Monitors network reachability via `NWPathMonitor` and maintains a FIFO offline outbox queue
/// backed by SQLite WAL (or strictly volatile RAM in Ephemeral mode).
@MainActor
public final class OfflineOutboxManager: ObservableObject {
    @Published private(set) public var isOnline: Bool = true
    @Published private(set) public var queue: [OutboxMessage] = []
    @Published private(set) public var flushedCount: Int = 0
    @Published public var isQueueSheetPresented: Bool = false

    public var onDispatchOutboxMessage: ((OutboxMessage) -> Void)?
    public var isUnlockedProvider: (() -> Bool)?

    private let storageStore: StorageStore?
    private let pathMonitor: NWPathMonitor
    private var isDraining: Bool = false

    public init(storageStore: StorageStore? = nil, startMonitoring: Bool = true) {
        self.storageStore = storageStore
        self.pathMonitor = NWPathMonitor()

        if startMonitoring {
            pathMonitor.pathUpdateHandler = { [weak self] path in
                let satisfied = (path.status == .satisfied)
                Task { @MainActor [weak self] in
                    self?.handleNetworkStatusChange(isOnline: satisfied)
                }
            }
            pathMonitor.start(queue: DispatchQueue.global(qos: .utility))
        }
    }

    deinit {
        pathMonitor.cancel()
    }

    public var pendingCount: Int {
        queue.filter { $0.status == .queued }.count
    }

    public func enqueue(
        chatTitle: String,
        body: String,
        mode: ProtsAppSessionMode
    ) -> OutboxMessage? {
        let cleanChat = chatTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanChat.isEmpty, !cleanBody.isEmpty else { return nil }

        let msg = OutboxMessage(chatTitle: cleanChat, messageBody: cleanBody, profileMode: mode)
        queue.append(msg)

        if mode.isPersistent, let storageStore {
            Task(priority: .utility) {
                await storageStore.saveOutboxMessage(msg)
            }
        }
        return msg
    }

    public func handleNetworkStatusChange(isOnline online: Bool) {
        let wasOffline = !isOnline
        isOnline = online
        if online && (wasOffline || pendingCount > 0) {
            _ = drainQueuedFIFO(isUnlocked: isUnlockedProvider?() ?? true)
        }
    }

    /// Drains queued messages in strict FIFO order with duplicate-send protection.
    @discardableResult
    public func drainQueuedFIFO(isUnlocked: Bool) -> [OutboxMessage] {
        guard isOnline, isUnlocked, !isDraining else { return [] }
        isDraining = true
        defer { isDraining = false }

        var dispatched: [OutboxMessage] = []
        for idx in queue.indices {
            if queue[idx].status == .queued {
                queue[idx].status = .dispatched
                queue[idx].retryCount += 1
                let item = queue[idx]
                dispatched.append(item)
                flushedCount += 1
                if item.profileMode.isPersistent, let storageStore {
                    Task(priority: .utility) {
                        await storageStore.saveOutboxMessage(item)
                    }
                }
                onDispatchOutboxMessage?(item)
            }
        }
        return dispatched
    }

    public func purgeEphemeralItems() {
        queue.removeAll { $0.profileMode == .ephemeral }
    }
}
