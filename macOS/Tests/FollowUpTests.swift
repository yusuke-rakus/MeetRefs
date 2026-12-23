import Foundation
import Testing
@testable import MeetDocsCore

private func response(_ items: [FollowUpBatch.Item]) throws -> Data {
    let raw = try JSONEncoder().encode(["items": items])
    return try JSONSerialization.data(withJSONObject: [
        "choices": [["finish_reason": "stop", "message": ["content": String(decoding: raw, as: UTF8.self)]]]
    ])
}

private func item(_ id: Int, _ text: String, kind: FollowUp.Kind = .decision,
                  owner: String = "", deadline: String = "", replaces: Int = 0,
                  withdrawn: Bool = false) -> FollowUpBatch.Item {
    .init(turn: id, quote: text, kind: kind, content: text, owner: owner,
          deadline: deadline, replaces: replaces, withdrawn: withdrawn)
}

@Test @MainActor func followUpEvidenceAndCorrection() throws {
    let context = ContextAssistance(meetingID: UUID())
    let list = FollowUps(context: context, studio: nil)
    let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let history = HistoryStore(directory: directory)
    let meeting = MeetingRecord(id: list.meetingID)
    let lines = ["A案も良さそう", "A案に決定しません", "A案で進めることに決めました", "移行方法は次回決めましょう"]
    for line in lines { _ = context.append(line, end: .now) }
    let first = try #require(list.nextBatch())
    _ = try JSONSerialization.jsonObject(with: first.body(model: "local"))
    let decision = item(3, lines[2], owner: "田中", deadline: "来週")
    let valid = try first.validate(response([item(1, lines[0]), item(2, "A案に決定"), decision, decision,
                                             item(4, lines[3], kind: .deferred), item(3, "存在しない引用")]))
    list.finish(first, items: valid)
    list.finish(first, items: valid)
    #expect(list.pending.map(\.item.kind) == [.decision, .deferred])
    let draft = try #require(list.pending.first)
    #expect(draft.item.owner.isEmpty && draft.item.deadline.isEmpty)
    list.dismiss(list.pending[1].id)
    var edited = draft.item
    edited.content = "A案で進行"
    let db = try history.database()
    try db.execute("""
        CREATE TRIGGER reject_item BEFORE INSERT ON follow_ups
        BEGIN SELECT RAISE(ABORT, 'test'); END
        """)
    #expect(throws: SQLite.Failure.self) {
        try list.accept(draft.id, edited: edited, meeting: meeting, history: history)
    }
    #expect(list.pending.count == 1 && list.accepted.isEmpty)
    #expect(try history.meetings().isEmpty)
    try db.execute("DROP TRIGGER reject_item")
    try list.accept(draft.id, edited: edited, meeting: meeting, history: history)
    let reopened = HistoryStore(directory: directory)
    #expect(try reopened.meetings().map(\.id) == [meeting.id])
    #expect(try reopened.questions(for: meeting.id).isEmpty)
    #expect(try reopened.followUps(for: meeting.id) == [edited])
    _ = context.append("やはりB案に変更", end: .now)
    let second = try #require(list.nextBatch())
    let change = item(5, "やはりB案に変更", replaces: 3)
    list.finish(second, items: try second.validate(response([decision, change])))
    #expect(try history.followUps(for: meeting.id) == [edited])
    #expect(list.accepted == [edited])
    let amendment = try #require(list.pending.first)
    #expect(amendment.previous == edited)
    try list.accept(amendment.id, edited: amendment.item, meeting: meeting, history: history)
    #expect(list.accepted == [amendment.item])
    _ = context.append("B案を撤回します", end: .now)
    let third = try #require(list.nextBatch())
    let withdrawal = item(6, "B案を撤回します", replaces: 5, withdrawn: true)
    list.finish(third, items: try third.validate(response([withdrawal])))
    list.stop()
    context.stop()
    #expect(list.turns.isEmpty)
    let cancel = try #require(list.pending.first)
    try list.accept(cancel.id, edited: cancel.item, meeting: meeting, history: history)
    #expect(list.accepted.first?.progress == "撤回")
    #expect(try reopened.followUps(for: meeting.id) == [cancel.item])
    try history.remove(meeting.id)
    #expect(try reopened.followUps(for: meeting.id).isEmpty)
    #expect(try reopened.meetings().isEmpty)
}

@Test @MainActor func followUpExpirationAndManualChoice() throws {
    let context = ContextAssistance(meetingID: UUID())
    let list = FollowUps(context: context, studio: nil)
    _ = context.append("期限切れ", end: .now.advanced(by: .seconds(-310)))
    let text = "田中さんが金曜日までに見積もりを作ります"
    _ = context.append(text, end: .now)
    let batch = try #require(list.nextBatch())
    #expect(list.missing)
    let task = item(2, text, kind: .task, owner: "田中さん", deadline: "金曜日")
    list.finish(batch, items: try batch.validate(response([task])))
    #expect(list.pending.first?.item.owner == "田中さん")
    #expect(list.pending.first?.item.deadline == "金曜日")
    list.discard()
    list.select(1)
    #expect(list.pending.isEmpty)
    list.select(2)
    list.select(2)
    #expect(list.pending.count == 1)
    _ = context.append("新しい発言", end: .now)
    let late = try #require(list.nextBatch())
    list.stop()
    list.finish(late, items: [item(3, "新しい発言")])
    #expect(list.pending.count == 1)
    let next = FollowUps(context: ContextAssistance(meetingID: UUID()), studio: nil)
    #expect(next.pending.isEmpty)
}

@Test @MainActor func followUpUpgradeAndPrivacy() throws {
    let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = HistoryStore(directory: directory)
    var meeting = MeetingRecord()
    meeting.questions = [QuestionRow(text: "既存の質問", detectedAt: .now, transcriptionMS: nil, judgementMS: 2)]
    try store.save(meeting)
    try store.database().execute("DROP TABLE follow_ups")
    let upgraded = HistoryStore(directory: directory)
    #expect(try upgraded.followUps(for: meeting.id).isEmpty)
    let context = ContextAssistance(meetingID: meeting.id)
    let list = FollowUps(context: context, studio: nil)
    _ = context.append("保存しない前置き。金曜までに見積もりを作成", end: .now)
    _ = context.append("未確認の項目", end: .now)
    let batch = try #require(list.nextBatch())
    let task = item(1, "金曜までに見積もりを作成", kind: .task, deadline: "金曜")
    list.finish(batch, items: try batch.validate(response([task, item(2, "未確認の項目")])))
    let draft = try #require(list.pending.first)
    var edited = draft.item
    edited.deadline = "12月25日"
    #expect(throws: SQLite.Failure.self) {
        try list.accept(draft.id, edited: edited, meeting: MeetingRecord(), history: upgraded)
    }
    try list.accept(draft.id, edited: edited, meeting: meeting, history: upgraded)
    try upgraded.save(meeting)
    #expect(try upgraded.questions(for: meeting.id).map(\.text) == ["既存の質問"])
    #expect(try upgraded.followUps(for: meeting.id) == [edited])
    let data = try Data(contentsOf: directory.appending(path: "history.sqlite"))
    for text in ["保存しない前置き", "未確認の項目"] {
        #expect(data.range(of: Data(text.utf8)) == nil)
    }
}

@Test @MainActor func meetingCountsAndAssignmentEdits() throws {
    let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let history = HistoryStore(directory: directory)
    var meeting = MeetingRecord()
    meeting.questions = [QuestionRow(text: "担当は？", detectedAt: .now, transcriptionMS: nil, judgementMS: 2)]
    try history.save(meeting)
    let context = ContextAssistance(meetingID: meeting.id)
    let list = FollowUps(context: context, studio: nil)
    defer { list.stop(); context.stop() }
    let turn = context.append("手順を更新します", end: .now)
    list.select(turn.id)
    let draft = try #require(list.pending.first)
    var original = draft.item
    original.content = "手順を更新"
    try list.accept(draft.id, edited: original, meeting: meeting, history: history)
    try list.updateAssignment(original, owner: "田中", deadline: "金曜", meeting: meeting, history: history)
    let saved = try #require(history.meetings().first)
    #expect(saved.savedQuestionCount == 1)
    #expect(saved.savedFollowUpCount == 1)
    #expect(try history.questions(for: meeting.id).first?.detectedTime == nil)
    let edited = try #require(list.accepted.first)
    #expect(edited.owner == "田中" && edited.deadline == "金曜")
    #expect(edited.quote == original.quote)
    #expect(throws: SQLite.Failure.self) {
        _ = try history.updateAssignment(original, owner: "古い編集", deadline: "", for: meeting.id)
    }
    #expect(throws: SQLite.Failure.self) {
        try list.updateAssignment(edited, owner: String(repeating: "人", count: 51), deadline: "", meeting: meeting, history: history)
    }
    #expect(try history.followUps(for: meeting.id) == [edited])
    #expect(list.accepted == [edited])
}
