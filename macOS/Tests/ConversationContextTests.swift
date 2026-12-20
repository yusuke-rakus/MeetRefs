import Foundation
import Testing
@testable import MeetDocsCore

@Test func contextUsesOnlyRecentEarlierTurnsInSameMeeting() throws {
    let now = ContinuousClock.now
    var buffer = ConversationContext(meetingID: UUID())
    buffer.append("旧話題", end: now - .seconds(61))
    let first = buffer.append("それは？", end: now)
    #expect(buffer.review(for: first, question: first.text)?.previous.isEmpty == true)
    for n in 1...7 { buffer.append("候補\(n)", end: now) }
    let query = buffer.append("料金は？", end: now)
    buffer.append("未来", end: now)
    let review = try #require(buffer.review(for: query, question: query.text))
    #expect(review.previous.map(\.text) == (2...7).map { "候補\($0)" })
    var other = ConversationContext(meetingID: UUID())
    other.append("新しい会議", end: now)
    #expect(other.review(for: first, question: first.text) == nil)
    buffer.expire(at: now + .seconds(300))
    #expect(buffer.oldestID == nil)
    buffer.append("A", end: now)
    let last = buffer.append(String(repeating: "あ", count: 8000), end: now)
    #expect(buffer.oldestID == last.id)
}

@Test func contextPreservesExplicitAndInferredQuestions() {
    let query = "それって PostgreSQL と互換性がありますか？"
    let partial = ExtractedQuestion.direct(text: "PostgreSQL と互換性がありますか？", topic: "互換性")
    #expect(ContextReview.dependentQuestion(in: "はい。"+query, judgement: partial) == query)
    for question in ["料金は？", "さっきの案はどうですか？", "それってどういう意味ですか。"] {
        #expect(ContextReview.dependentQuestion(in: question, judgement: nil) == question)
    }
    for text in ["それで行きます。", "これは聞こえますか？", "Firebaseの料金は？"] {
        #expect(ContextReview.dependentQuestion(in: text, judgement: nil) == nil)
    }
    #expect(ContextReview.dependentQuestion(in: query, judgement: .inferred(text: "条件は？", evidence: "発言")) == nil)
}

@Test func contextValidatesModelEvidenceAndKeepsTheComparisonTarget() throws {
    var buffer = ConversationContext(meetingID: UUID())
    buffer.append("CockroachDB と MySQL を比較中", end: .now)
    let turn = buffer.append("それって PostgreSQL と互換性がありますか？", end: .now)
    let review = try #require(buffer.review(for: turn, question: turn.text))
    func response(_ items: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["choices": [["finish_reason": "stop",
            "message": ["content": "{\"candidates\":[\(items)]}"]]]])
    }
    let data = try response(#"{"id":1,"subject":"CockroachDB"},{"id":1,"subject":"MySQL"},{"id":1,"subject":"Oracle"}"#)
    let candidates = try review.validatedCandidates(in: data)
    #expect(candidates.map(\.subject) == ["CockroachDB", "MySQL"])
    #expect(candidates.first?.topic == "CockroachDBとPostgreSQLの互換性")
    #expect(try review.validatedCandidates(in: response(#"{"id":2,"subject":"PostgreSQL"}"#)).isEmpty)
    #expect(try review.validatedCandidates(in: response("")).isEmpty)
}

@Test @MainActor func contextNeedsExplicitConfirmationAndSeparatesCacheKeys() throws {
    let meeting = UUID()
    let context = ContextAssistance(meetingID: meeting)
    _ = context.append("保存しない発言", end: .now)
    @MainActor func offer() throws -> UUID {
        let turn = context.append("料金は？", end: .now)
        context.offer(turn.text, for: turn, studio: nil, transcriptionMS: 12, judgementMS: 30)
        return try #require(context.pending.first?.id)
    }
    let skipped = try offer()
    context.dismiss(skipped)
    #expect(context.confirm(skipped, meetingID: meeting, topic: "Aの料金") == nil)
    let id = try offer()
    #expect(context.confirm(id, meetingID: UUID(), topic: "Aの料金") == nil)
    for invalid in ["", "A", "https://example.com", String(repeating: "A", count: 33)] {
        #expect(context.confirm(id, meetingID: meeting, topic: invalid) == nil)
    }
    let a = try #require(context.confirm(id, meetingID: meeting, topic: "Aの料金"))
    #expect(!a.text.contains("保存しない"))
    #expect(context.confirm(id, meetingID: meeting, topic: "Aの料金") == nil)
    let second = try offer()
    let b = try #require(context.confirm(second, meetingID: meeting, topic: "Bの料金"))
    #expect(MeetingSearch.questionKey(a.text) != MeetingSearch.questionKey(b.text))
    let stopped = try offer()
    context.stop()
    #expect(context.pending.isEmpty)
    #expect(context.confirm(stopped, meetingID: meeting, topic: "Aの料金") == nil)
}
