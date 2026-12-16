import Dispatch
import Foundation

public enum ScheduledMessageStatus: String, Codable, Equatable, Sendable {
    case pending
    case dispatched
    case failed
    case cancelled
}

public struct ScheduledMessage: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let chatQuery: String
    public let messageBody: String
    public let scheduledAt: Date
    public let profileMode: ProtsAppSessionMode
    public var status: ScheduledMessageStatus
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        chatQuery: String,
        messageBody: String,
        scheduledAt: Date,
        profileMode: ProtsAppSessionMode,
        status: ScheduledMessageStatus = .pending,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.chatQuery = chatQuery
        self.messageBody = messageBody
        self.scheduledAt = scheduledAt
        self.profileMode = profileMode
        self.status = status
        self.createdAt = createdAt
    }
}

/// Local scheduled message queue backed by SQLite WAL (`StorageStore`) for persistent modes
/// and strictly volatile RAM for Ephemeral mode.
@MainActor
public final class MessageScheduler: ObservableObject {
    @Published private(set) public var queue: [ScheduledMessage] = []
    @Published public var isComposerPresented: Bool = false
    @Published public var draftChatQuery: String = ""
    @Published public var draftMessageBody: String = ""
    @Published public var draftDelayMinutes: Int = 15

    public var onDispatchDueMessage: ((ScheduledMessage) -> Void)?

    private let storageStore: StorageStore?
    private var timer: DispatchSourceTimer?

    public init(storageStore: StorageStore? = nil) {
        self.storageStore = storageStore
        setupCoalescedTimer()
    }

    deinit {
        timer?.cancel()
    }

    public func scheduleMessage(
        chatQuery: String,
        body: String,
        at date: Date,
        mode: ProtsAppSessionMode
    ) -> ScheduledMessage? {
        let trimmedChat = chatQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedChat.isEmpty, !trimmedBody.isEmpty else { return nil }

        let msg = ScheduledMessage(
            chatQuery: trimmedChat,
            messageBody: trimmedBody,
            scheduledAt: date,
            profileMode: mode
        )
        queue.append(msg)
        queue.sort { $0.scheduledAt < $1.scheduledAt }

        // Ephemeral privacy invariant: never write Ephemeral scheduled messages to disk.
        if mode.isPersistent, let storageStore {
            Task(priority: .utility) {
                await storageStore.saveScheduledMessage(msg)
            }
        }
        return msg
    }

    public func cancelMessage(id: String) {
        guard let idx = queue.firstIndex(where: { $0.id == id }) else { return }
        queue[idx].status = .cancelled
        let updated = queue[idx]
        if updated.profileMode.isPersistent, let storageStore {
            Task(priority: .utility) {
                await storageStore.saveScheduledMessage(updated)
            }
        }
    }

    public func pendingMessages() -> [ScheduledMessage] {
        queue.filter { $0.status == .pending }.sorted { $0.scheduledAt < $1.scheduledAt }
    }

    public func purgeEphemeralMessages() {
        queue.removeAll { $0.profileMode == .ephemeral }
    }

    /// Evaluates and returns all pending messages due at or before `now`, marking them dispatched.
    @discardableResult
    public func processDueMessages(now: Date = Date(), isLocked: Bool = false) -> [ScheduledMessage] {
        guard !isLocked else { return [] }
        var dispatched: [ScheduledMessage] = []
        for idx in queue.indices {
            if queue[idx].status == .pending && queue[idx].scheduledAt <= now {
                queue[idx].status = .dispatched
                let item = queue[idx]
                dispatched.append(item)
                if item.profileMode.isPersistent, let storageStore {
                    Task(priority: .utility) {
                        await storageStore.saveScheduledMessage(item)
                    }
                }
                onDispatchDueMessage?(item)
            }
        }
        return dispatched
    }

    private func setupCoalescedTimer() {
        let source = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        source.schedule(deadline: .now() + 15, repeating: 15, leeway: .seconds(2))
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.processDueMessages()
            }
        }
        source.resume()
        self.timer = source
    }
}
