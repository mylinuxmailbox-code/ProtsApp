import Foundation
import WebKit
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Structured summary produced 100% locally on-device.
public struct ChatSummaryOutput: Codable, Equatable, Sendable {
    public let bulletPoints: [String]
    public let actionItems: [String]
    public let sentimentTag: String
    public let usedFoundationModels: Bool

    public init(
        bulletPoints: [String],
        actionItems: [String],
        sentimentTag: String,
        usedFoundationModels: Bool
    ) {
        self.bulletPoints = bulletPoints
        self.actionItems = actionItems
        self.sentimentTag = sentimentTag
        self.usedFoundationModels = usedFoundationModels
    }
}

/// Three distinct, context-aware editable reply drafts (never auto-sent).
public struct SmartReplyDrafts: Codable, Equatable, Sendable {
    public let casual: String
    public let friendly: String
    public let professional: String

    public init(casual: String, friendly: String, professional: String) {
        self.casual = casual
        self.friendly = friendly
        self.professional = professional
    }

    public var areAllDistinct: Bool {
        let normalized = [casual, friendly, professional].map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        return Set(normalized).count == 3 && normalized.allSatisfy { !$0.isEmpty }
    }
}

/// 100% on-device AI summarizer and smart-reply generator.
/// Uses Apple's `FoundationModels` framework (`SystemLanguageModel.default` + `LanguageModelSession`)
/// when available on macOS 26+, with a deterministic local extractive fallback otherwise.
@MainActor
public final class LocalAIAssistant: ObservableObject {
    public nonisolated static let maxMessagesToExtract = 30

    public nonisolated static let systemInstructionsText = """
    You are a private, on-device WhatsApp assistant.
    Strict rules:
    - Base every summary and reply strictly on the provided chat transcript.
    - Never invent facts, dates, names, or commitments absent from the conversation.
    - Summaries must capture key decisions, open questions, dates/times, and action items.
    - Suggested replies must be natural, specific to the last messages, and varied in tone.
    - Avoid generic filler like "Got it", "Thanks", or "Understood" unless the conversation truly warrants a brief acknowledgement.
    """

    @Published private(set) public var latestSummary: ChatSummaryOutput?
    @Published private(set) public var latestReplies: SmartReplyDrafts?
    @Published private(set) public var isProcessing: Bool = false
    @Published public var isPanelPresented: Bool = false

    public init() {}

    /// Reports whether Apple's on-device `SystemLanguageModel` is available right now.
    public nonisolated static func isFoundationModelsAvailable() -> Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return SystemLanguageModel.default.availability == .available
        }
        #endif
        return false
    }

    /// Strictly caps extracted messages to the last `limit` (default 30) to bound token/memory usage.
    public nonisolated static func capMessages(_ messages: [String], limit: Int = maxMessagesToExtract) -> [String] {
        let cleaned = messages
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard cleaned.count > limit else { return cleaned }
        return Array(cleaned.suffix(limit))
    }

    /// Clears all in-memory AI outputs (called on Ephemeral mode exit, Lock, or Panic Wipe).
    public func purgeInMemoryState() {
        latestSummary = nil
        latestReplies = nil
        isPanelPresented = false
    }

    /// Summarizes recent messages and generates 3 contextual reply drafts locally.
    /// Refuses execution if `isLocked` is true or if the conversation is empty.
    public func summarize(
        messages: [String],
        isLocked: Bool,
        isEphemeralMode: Bool
    ) async {
        guard !isLocked else { return }
        let capped = Self.capMessages(messages)
        guard !capped.isEmpty else {
            latestSummary = nil
            latestReplies = nil
            return
        }

        isProcessing = true
        defer { isProcessing = false }

        let (summary, replies) = await Self.generateSummaryAndRepliesOnDevice(messages: capped)
        latestSummary = summary
        latestReplies = replies
        isPanelPresented = true
    }

    /// Deterministic local extractive summarizer (zero cloud calls) capturing decisions,
    /// questions, dates/times, and action items without inventing facts.
    public nonisolated static func generateLocalFallbackSummary(from messages: [String]) -> ChatSummaryOutput {
        let capped = capMessages(messages)
        guard !capped.isEmpty else {
            return ChatSummaryOutput(
                bulletPoints: [],
                actionItems: [],
                sentimentTag: "Empty",
                usedFoundationModels: false
            )
        }

        let actionKeywords = ["please", "can you", "could you", "need to", "send", "call", "tomorrow", "today", "deadline", "schedule", "meet", "?"]
        let decisionKeywords = ["decided", "agreed", "confirmed", "let's", "sounds good", "will do", "booked"]

        let highlights = capped.filter { msg in
            let lower = msg.lowercased()
            return decisionKeywords.contains(where: { lower.contains($0) }) ||
                   actionKeywords.contains(where: { lower.contains($0) }) ||
                   msg.contains("?")
        }

        let bulletsSource = highlights.isEmpty ? Array(capped.suffix(3)) : Array(highlights.suffix(4))
        let bullets = bulletsSource.map { msg in
            msg.count > 120 ? String(msg.prefix(117)) + "..." : msg
        }

        let actions = capped.filter { msg in
            let lower = msg.lowercased()
            return actionKeywords.contains { lower.contains($0) }
        }.suffix(3).map { String($0.prefix(100)) }

        let joined = capped.joined(separator: " ").lowercased()
        let sentiment: String
        if joined.contains("urgent") || joined.contains("asap") || joined.contains("issue") || joined.contains("error") {
            sentiment = "Urgent"
        } else if joined.contains("thanks") || joined.contains("awesome") || joined.contains("great") || joined.contains("excited") {
            sentiment = "Positive"
        } else if joined.contains("?") {
            sentiment = "Question"
        } else {
            sentiment = "Neutral"
        }

        return ChatSummaryOutput(
            bulletPoints: bullets,
            actionItems: Array(actions),
            sentimentTag: sentiment,
            usedFoundationModels: false
        )
    }

    /// Context-aware local fallback reply generator (returns `nil` for empty conversations).
    public nonisolated static func generateFallbackReplies(from messages: [String]) -> SmartReplyDrafts? {
        let capped = capMessages(messages)
        guard let last = capped.last else { return nil }
        let lower = last.lowercased()

        if lower.contains("meet") || lower.contains("call") || lower.contains("tomorrow") || lower.contains("pm") || lower.contains("am") {
            return SmartReplyDrafts(
                casual: "Works for me—see you then!",
                friendly: "That timing sounds great, looking forward to catching up!",
                professional: "That schedule works on my end. I will be ready at that time."
            )
        }

        if lower.contains("send") || lower.contains("file") || lower.contains("report") || lower.contains("doc") || lower.contains("link") {
            return SmartReplyDrafts(
                casual: "On it, I'll send that over shortly.",
                friendly: "Happy to share that—I'll send it your way in a bit!",
                professional: "I will prepare and send that over to you shortly."
            )
        }

        if lower.contains("?") {
            return SmartReplyDrafts(
                casual: "Let me check and get right back to you.",
                friendly: "Good question! Let me take a quick look and follow up.",
                professional: "Let me review the details and follow up with a clear answer."
            )
        }

        // Reference a short snippet of the actual topic rather than generic "Got it" / "Thanks".
        let topicHint = extractTopicHint(from: last)
        if !topicHint.isEmpty {
            return SmartReplyDrafts(
                casual: "Makes sense about \(topicHint)—let's go with that.",
                friendly: "Appreciate the update on \(topicHint)! Let me know if you need anything.",
                professional: "Noted regarding \(topicHint). Please let me know the next steps."
            )
        }

        return SmartReplyDrafts(
            casual: "Sounds like a plan—keep me posted.",
            friendly: "Appreciate you sharing that! Let me know how it goes.",
            professional: "Acknowledged. Please keep me informed of any updates."
        )
    }

    private nonisolated static func extractTopicHint(from message: String) -> String {
        let stopWords: Set<String> = ["the", "and", "for", "that", "this", "with", "have", "from", "your", "just", "will", "about", "what", "when", "they", "them", "been"]
        let words = message
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 4 && !stopWords.contains($0.lowercased()) }
        guard let first = words.first else { return "" }
        return first.lowercased()
    }

    /// Parses labeled reply lines (`CASUAL:`, `FRIENDLY:`, `PROFESSIONAL:`) from FoundationModels output.
    public nonisolated static func parseModelReplies(from text: String) -> SmartReplyDrafts? {
        var casual = ""
        var friendly = ""
        var professional = ""

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.uppercased().hasPrefix("CASUAL:") {
                casual = String(line.dropFirst("CASUAL:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if line.uppercased().hasPrefix("FRIENDLY:") {
                friendly = String(line.dropFirst("FRIENDLY:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if line.uppercased().hasPrefix("PROFESSIONAL:") {
                professional = String(line.dropFirst("PROFESSIONAL:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        let drafts = SmartReplyDrafts(casual: casual, friendly: friendly, professional: professional)
        return drafts.areAllDistinct ? drafts : nil
    }

    private nonisolated static func generateSummaryAndRepliesOnDevice(
        messages: [String]
    ) async -> (ChatSummaryOutput, SmartReplyDrafts?) {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), SystemLanguageModel.default.availability == .available {
            do {
                let session = LanguageModelSession(instructions: systemInstructionsText)
                let transcript = messages.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")

                let summaryPrompt = """
                Summarize this WhatsApp conversation strictly using only facts present in the transcript.
                Highlight key decisions, open questions, dates/times, and action items in up to 4 concise bullet points.
                Transcript:
                \(transcript)
                """
                let summaryResponse = try await session.respond(to: summaryPrompt)
                let lines = summaryResponse.content
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }

                let replyPrompt = """
                Based strictly on the conversation above, write 3 distinct, natural, context-specific reply drafts.
                Avoid generic filler like "Got it" or "Thanks".
                Format strictly as:
                CASUAL: <reply>
                FRIENDLY: <reply>
                PROFESSIONAL: <reply>
                """
                let replyResponse = try await session.respond(to: replyPrompt)
                let parsedReplies = parseModelReplies(from: replyResponse.content) ?? generateFallbackReplies(from: messages)

                if !lines.isEmpty {
                    let summary = ChatSummaryOutput(
                        bulletPoints: Array(lines.prefix(4)),
                        actionItems: Array(lines.dropFirst(4).prefix(3)),
                        sentimentTag: "On-Device AI",
                        usedFoundationModels: true
                    )
                    return (summary, parsedReplies)
                }
            } catch {
                // Fall back gracefully to deterministic local summary & contextual replies.
            }
        }
        #endif
        return (generateLocalFallbackSummary(from: messages), generateFallbackReplies(from: messages))
    }

    /// Extracts up to the last 30 visible message bubbles from the active WhatsApp chat DOM.
    public nonisolated static func makeExtractRecentMessagesScript() -> String {
        """
        (function() {
            const nodes = Array.from(document.querySelectorAll('#main .selectable-text.copyable-text span, #main [data-testid="msg-container"] .selectable-text, #main .message-in .copyable-text, #main .message-out .copyable-text'));
            const texts = nodes.map(function(n) { return (n.innerText || n.textContent || '').trim(); }).filter(Boolean);
            const deduped = [];
            for (let i = 0; i < texts.length; i++) {
                if (i === 0 || texts[i] !== texts[i - 1]) { deduped.push(texts[i]); }
            }
            return deduped.slice(-\(maxMessagesToExtract));
        })();
        """
    }

    /// Inserts a smart reply draft into WhatsApp's message composer without auto-sending.
    public nonisolated static func insertDraftIntoComposerScript(_ draft: String) -> String {
        let encoded = jsonEncodedString(draft)
        return """
        (function() {
            const composer = document.querySelector('#main footer [contenteditable="true"], [data-testid="conversation-compose-box-input"]');
            if (!composer) { return; }
            composer.focus();
            document.execCommand('insertText', false, \(encoded));
        })();
        """
    }

    private nonisolated static func jsonEncodedString(_ string: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [string], options: []),
              let arrayString = String(data: data, encoding: .utf8),
              arrayString.count >= 2 else {
            return "\"\""
        }
        return String(arrayString.dropFirst().dropLast())
    }
}
