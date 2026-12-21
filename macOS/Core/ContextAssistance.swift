import Foundation
import Observation

/// Lives only for the active meeting. The normal single-turn judge always has priority.
@MainActor @Observable
public final class ContextAssistance {
    public static let preference = "ConversationContextEnabled"

    public struct Pending: Identifiable {
        public fileprivate(set) var review: ContextReview
        let transcriptionMS: Int?
        let judgementMS: Int
        public var id: UUID { review.id }
    }

    public private(set) var pending: [Pending] = []
    public private(set) var resolving: UUID?
    private(set) var conversation: ConversationContext
    @ObservationIgnored private var inference: Task<Void, Never>?
    @ObservationIgnored private var expiry: Task<Void, Never>?

    public init(meetingID: UUID, after: Int = 0) {
        conversation = ConversationContext(meetingID: meetingID, after: after)
    }

    public func append(_ text: String, end: ContinuousClock.Instant) -> ConversationContext.Turn {
        cancelInference()
        let turn = conversation.append(text, end: end)
        expire()
        if expiry == nil {
            expiry = Task { [weak self] in
                while let deadline = self?.conversation.expiration {
                    do { try await Task.sleep(until: deadline, clock: .continuous) }
                    catch { return }
                    self?.expire()
                }
                self?.expiry = nil
            }
        }
        return turn
    }

    func expire() {
        conversation.expire(at: .now)
        let oldest = conversation.oldestID ?? Int.max
        // A draft must not keep an evicted quotation alive.
        pending.removeAll { ($0.review.previous.first?.id ?? $0.review.turn.id) < oldest }
        if let resolving, !pending.contains(where: { $0.id == resolving }) { cancelInference() }
    }

    public func offer(_ question: String, for turn: ConversationContext.Turn, studio: StudioSession?,
                      transcriptionMS: Int?, judgementMS: Int) {
        expire()
        guard let review = conversation.review(for: turn, question: question) else { return }
        cancelInference()
        if pending.count == 3 { pending.removeFirst() }
        pending.append(Pending(review: review, transcriptionMS: transcriptionMS, judgementMS: judgementMS))
        guard let studio, !review.previous.isEmpty, conversation.latestID == turn.id else { return }
        resolving = review.id
        inference = Task { [weak self] in
            let candidates = (try? await studio.resolve(review)) ?? []
            guard !Task.isCancelled, let self, resolving == review.id,
                  let index = pending.firstIndex(where: { $0.id == review.id }) else { return }
            pending[index].review.candidates = candidates
            resolving = nil
            inference = nil
        }
    }

    public func dismiss(_ id: UUID) {
        _ = take(id)
    }

    public func confirm(_ id: UUID, meetingID: UUID, topic: String) -> QuestionRow? {
        guard conversation.meetingID == meetingID, ContextReview.isValidTopic(topic),
              let item = take(id), let question = item.review.confirmedQuestion(topic: topic) else { return nil }
        return QuestionRow(text: question, detectedAt: .now, transcriptionMS: item.transcriptionMS,
                           judgementMS: item.judgementMS)
    }

    private func take(_ id: UUID) -> Pending? {
        expire()
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return nil }
        if resolving == id { cancelInference() }
        return pending.remove(at: index)
    }

    private func cancelInference() {
        inference?.cancel()
        inference = nil
        resolving = nil
    }

    public func stop() {
        cancelInference()
        expiry?.cancel()
        expiry = nil
        pending.removeAll()
        conversation = ConversationContext(meetingID: conversation.meetingID)
    }
}
