import Foundation
import Testing
@testable import MeetDocsCore

private typealias Item = ClarificationBatch.Item

private func change(_ id: Int, _ quote: String, _ action: Item.Action = .add,
                    target: Int = 0, kind: ClarificationPoint.Kind = .deadline,
                    priority: ClarificationPoint.Priority = .high) -> Item {
    Item(action: action, target: target, turn: id, quote: quote, topic: "リリース", kind: kind,
         priority: priority, question: "リリースの\(kind.rawValue)はどうしますか？", reason: "準備に影響します。")
}

private func result(_ items: [Item]) throws -> Data {
    let data = try JSONEncoder().encode(["items": items])
    return try JSONSerialization.data(withJSONObject: [
        "choices": [["finish_reason": "stop", "message": ["content": String(decoding: data, as: UTF8.self)]]]
    ])
}

@Test @MainActor func clarificationLifecycle() throws {
    let context = ContextAssistance(meetingID: UUID())
    let list = Clarifications(context: context)
    defer { context.stop() }
    func submit(_ text: String, _ action: Item.Action, _ target: Int) throws {
        let turn = context.append(text, end: .now)
        let batch = try #require(list.nextBatch())
        let item = change(turn.id, text, action, target: target)
        try list.apply(batch, response: result([item, item]))
        #expect(list.points.count == 1)
        #expect(list.nextBatch() == nil)
    }
    try submit("来週リリースします", .add, 0)
    try submit("来週後半の予定です", .update, 1)
    #expect(list.open.first?.evidence.turn == 2)
    try submit("まだ未定です", .resolve, 1)
    #expect(list.open.count == 1)
    try submit("金曜にリリース確定です", .resolve, 1)
    #expect(list.open.isEmpty)
    #expect(list.points.first?.answer?.turn == 4)
    try submit("日程を再調整します", .reopen, 1)
    #expect(list.open.first?.answer == nil)
    try submit("水曜日に確定です", .resolve, 1)
    try submit("リリース日を白紙に戻します", .add, 0)
    #expect(list.open.count == 1)
    _ = context.append("金曜日で確定です", end: .now)
    let pending = try #require(list.nextBatch())
    list.mark(1, as: .manual)
    try list.apply(pending, response: result([change(8, "金曜日で確定です", .resolve, target: 1)]))
    #expect(list.points.first?.state == .manual)
    list.mark(1, as: .dismissed)
    try submit("来週リリース予定です", .add, 0)
    #expect(list.open.isEmpty)
    list.mark(1, as: .open)
    list.stop()
    #expect(list.open.count == 1)
}

@Test @MainActor func clarificationValidationAndMeetingIsolation() throws {
    let context = ContextAssistance(meetingID: UUID())
    defer { context.stop() }
    let list = Clarifications(context: context)
    let text = "リリースの準備を進めます"
    _ = context.append(text, end: .now)
    let batch = try #require(list.nextBatch())
    let invalid = [change(1, "架空の引用"), change(2, text), change(1, text, .resolve, target: 20)]
    #expect(try batch.validate(result(invalid)).isEmpty)
    for group in [Array(ClarificationPoint.Kind.allCases.prefix(4)), Array(ClarificationPoint.Kind.allCases.suffix(4))] {
        let turn = context.append(text, end: .now)
        let items = group.map { change(turn.id, text, kind: $0, priority: $0 == .owner ? .low : .high) }
        try list.apply(#require(list.nextBatch()), response: result(items))
    }
    #expect(list.open.count == 8)
    #expect(list.open.first?.kind == .deadline)
    #expect(list.open.last?.kind == .owner)
    let other = ContextAssistance(meetingID: UUID())
    _ = other.append(text, end: .now)
    let newList = Clarifications(context: other)
    try newList.apply(batch, response: result([change(1, text)]))
    #expect(newList.open.isEmpty)
    let pending = try #require(newList.nextBatch())
    newList.stop()
    try newList.apply(pending, response: result([change(1, text)]))
    #expect(newList.open.isEmpty && newList.missing)
    other.stop()
}
