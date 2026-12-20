import Foundation
import Testing
@testable import MeetDocsCore

private func reply(_ id: Int, _ quote: String, advice: String = "決定は確認できません。") throws -> Data {
    let content = try JSONSerialization.data(withJSONObject: [
        "refs": [["id": id, "quote": quote]], "advice": advice
    ])
    return try JSONSerialization.data(withJSONObject: [
        "choices": [["finish_reason": "stop", "message": ["content": String(decoding: content, as: UTF8.self)]]]
    ])
}

@Test func askRequiresExactEvidenceFromItsOwnBatch() throws {
    var buffer = ConversationContext(meetingID: UUID())
    let first = buffer.append("金曜を提案しました。", end: .now)
    buffer.append(String(repeating: "例", count: 860), end: .now)
    buffer.append("火曜に決定", end: .now)
    let split = AskBatch.split(buffer.turns, question: "決定日は？")
    #expect(split.incomplete)
    #expect(split.batches.count == 2)
    let batch = try #require(split.batches.first)
    #expect(try batch.validate(reply(first.id, "金曜を提案"))?.ids == [first.id])
    #expect(try batch.validate(reply(first.id, "金曜", advice: "")) == nil)
    #expect(throws: (any Error).self) { try batch.validate(reply(first.id, "金曜に決定")) }
    #expect(throws: (any Error).self) { try batch.validate(reply(3, "火曜に決定")) }
    #expect(throws: (any Error).self) { try batch.validate(reply(99, "金曜")) }
}

@MainActor @Test func askSearchLimitsWindowAndExpiresSources() {
    let context = ContextAssistance(meetingID: UUID())
    let ask = ConversationAsk(context: context, studio: nil)
    let now = ContinuousClock.now
    let old = context.append("金曜の朝", end: now - .seconds(301))
    let match = context.append("金曜の昼", end: now - .seconds(45))
    ask.draft = "金曜"
    ask.seconds = 30
    ask.submit()
    #expect(ask.parts.isEmpty)
    ask.seconds = 300
    ask.submit()
    #expect(ask.parts.first?.ids == [match.id])
    #expect(ask.source(old.id) == nil)
    #expect(ask.source(match.id)?.text == match.text)
    _ = context.append(String(repeating: "あ", count: 8000), end: .now)
    #expect(ask.source(match.id) == nil)
    ask.stop()
    context.stop()
    #expect(ask.parts.isEmpty && ask.draft.isEmpty && ask.submitted.isEmpty)
}

@MainActor @Test func askFreezesSpeechAndIgnoresCancelledResults() async {
    let context = ContextAssistance(meetingID: UUID())
    let ask = ConversationAsk(context: context) { batch in
        #expect(batch.turns.map(\.id) == [1])
        return try reply(1, "金曜を提案")
    }
    ask.draft = "決定日は？"
    ask.submit()
    #expect(!ask.busy)
    _ = context.append("金曜を提案", end: .now)
    ask.submit()
    _ = context.append("水曜を提案", end: .now)
    while ask.busy { await Task.yield() }
    #expect(ask.parts.first?.ids == [1])
    let pending = ConversationAsk(context: context) { _ in
        try? await Task.sleep(for: .milliseconds(100))
        return try reply(1, "金曜を提案")
    }
    pending.draft = "要約"
    pending.submit()
    await Task.yield()
    pending.cancel()
    #expect(!pending.busy && pending.draft == "要約")
    pending.submit()
    pending.stop()
    context.stop()
    try? await Task.sleep(for: .milliseconds(120))
    #expect(pending.parts.isEmpty && !pending.canSubmit)
}

@MainActor @Test func askRestartDoesNotReuseTurnIDsAcrossSessions() async {
    let meeting = UUID()
    let old = ContextAssistance(meetingID: meeting)
    _ = old.append("昨日の議題", end: .now)
    let prior = ConversationAsk(context: old, studio: nil)
    prior.draft = "昨日"
    prior.submit()
    #expect(prior.source(1)?.text == "昨日の議題")
    prior.stop()
    old.stop()

    let new = ContextAssistance(meetingID: meeting)
    _ = new.append("今日の議題", end: .now)
    let resumed = ConversationAsk(context: new, studio: nil)
    #expect(resumed.draft.isEmpty && resumed.parts.isEmpty)
    #expect(prior.source(1) == nil && resumed.source(1)?.text == "今日の議題")
    resumed.draft = "昨日"
    resumed.submit()
    #expect(resumed.parts.isEmpty)
    resumed.stop()
    new.stop()
}
