import Foundation
import Testing
@testable import MeetDocsCore

private func question(_ text: String) -> QuestionRow {
    QuestionRow(text: text, detectedAt: .now, transcriptionMS: nil, judgementMS: 2)
}

@Test func historySearchFindsLiteralTermsAcrossFieldsAndProjects() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = HistoryStore(directory: folder)
    var meeting = MeetingRecord(projectName: "A")
    var row = question("Ｆｉｒｅｂａｓｅって？")
    row.finish(.success(Answer(summary: "認証機能", source: .init(title: "認証の手順",
                                                      url: URL(string: "https://example.org/faq?id=42")!))), now: .now)
    meeting.questions = [row]
    try store.save(meeting)
    var other = MeetingRecord()
    other.questions = [question("Firebase 認証 100%"), question("Firebase")]
    try store.save(other)
    let hits = try store.search("  firebase　認証 ")
    #expect(hits.matches.map(\.id) == [other.questions[0].id, row.id])
    #expect(try store.search("firebase 認証", project: .named("A")).matches.map(\.id) == [row.id])
    #expect(try store.search("認証機能", project: .unassigned).matches.isEmpty)
    #expect(try store.search("手順").matches.first?.excerpt == "認証の手順")
    #expect(try store.search("FAQ?id=42").matches.first?.id == row.id)
    #expect(try store.search("%").matches.map(\.id) == [other.questions[0].id])
    #expect(try store.search("_").matches.isEmpty)
    let summary = "Firebase Authentication ではメールアドレスなどで認証できます。"
    meeting.questions[0].finish(.success(Answer(summary: summary, source: nil)), now: .now)
    #expect(try store.search("firebase 認証", project: .named("A"), current: meeting).matches.first?.excerpt == summary)
    try store.remove(meeting.id)
    #expect(try store.search("認証機能").matches.isEmpty)
}

@Test func historySearchMergesLiveAnswersAndUsesPinOrderWithoutDuplicates() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = HistoryStore(directory: folder)
    var old = MeetingRecord(projectName: "A")
    old.questions = [question("見積もり")]
    try store.save(old)
    var live = MeetingRecord(projectName: "B")
    live.questions = [question("費用は？")]
    try store.save(live)
    #expect(try store.search("見積もり", current: live).matches.count == 1)
    live.questions[0].finish(.success(Answer(summary: "見積もり中", source: nil)), now: .now)
    live.questions.append(question("見積もりの期限"))
    let ids = [live.questions[1].id, live.questions[0].id, old.questions[0].id]
    #expect(try store.search("見積もり", current: live).matches.map(\.id) == ids)
    #expect(try store.search("費用", current: live).matches.count == 1)
    let pins = [ids[2], ids[0], ids[1]]
    #expect(try store.search("", current: live, pinned: pins).matches.map(\.id) == pins)
    #expect(try store.search("見積もり", project: .named("B"), current: live, pinned: pins).matches.map(\.id)
            == [ids[0], ids[1]])
    #expect(try store.search("見積もり", current: live, pinned: []).matches.isEmpty)
}

@Test func historySearchPagesAcrossEqualMeetingTimesAndMixedPins() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = HistoryStore(directory: folder)
    let date = Date()
    var first = MeetingRecord(started: date)
    var second = MeetingRecord(started: date)
    first.questions = (0..<34).map { question("A 質問\($0)") }
    second.questions = (0..<33).map { question("B 質問\($0)") }
    try store.save(first)
    try store.save(second)
    let ordered = [first, second].sorted { $0.id.uuidString > $1.id.uuidString }
        .flatMap { $0.questions.reversed().map(\.id) }
    let pins = zip(first.questions, second.questions).flatMap { [$0.id, $1.id] }
    for order in [nil, pins] as [[UUID]?] {
        let page = try store.search("質問", current: second, pinned: order)
        #expect(page.matches.count == 30 && page.hasMore)
        let next = try store.search("質問", current: second, pinned: order, after: page.matches.last)
        #expect(next.matches.count == 30 && next.hasMore)
        let end = try store.search("質問", current: second, pinned: order, after: next.matches.last)
        #expect(!end.hasMore)
        #expect((page.matches + next.matches + end.matches).map(\.id) == order ?? ordered)
    }
}

@Test @MainActor func resumeAppendsWithoutSendingPreviousContentOrRewritingRows() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = HistoryStore(directory: folder)
    var original = MeetingRecord(projectName: "A")
    let task = FollowUp(id: UUID(), turn: 17, quote: "前回専用", kind: .task, content: "前回専用",
                        owner: "", deadline: "", withdrawn: false)
    try store.save(task, for: original)
    let empty = try store.resume(original.id)
    #expect(empty.record.questions.isEmpty && empty.items == [task])
    original.questions = [question("前回専用"), question("二件目"), question("三件目")]
    original.questions[0].finish(.success(Answer(summary: "前回の回答", source: nil)), now: .now)
    try store.save(original)
    try store.setPinned(true, for: original.questions[0].id)
    let saved = try store.resume(original.id)
    var resumed = saved.record
    #expect(resumed.projectName == "A")
    let context = ContextAssistance(meetingID: resumed.id, after: saved.items.map(\.turn).max() ?? 0)
    defer { context.stop() }
    let list = FollowUps(context: context, studio: nil)
    defer { list.stop() }
    #expect(list.accepted.isEmpty)
    #expect(context.append("今回の内容", end: .now).id == 18)
    let batch = try #require(list.nextBatch())
    #expect(!list.missing)
    #expect(batch.turns.map(\.text) == ["今回の内容"])
    #expect(!String(decoding: try batch.body(model: "local"), as: UTF8.self).contains("前回専用"))
    resumed.questions += [question("四件目"), question("五件目")]
    let db = try store.database()
    try db.execute("""
        CREATE TRIGGER preserve_prior BEFORE UPDATE ON questions WHEN OLD.position < 3
        BEGIN SELECT RAISE(ABORT, 'old question changed'); END
        """)
    try db.execute("""
        CREATE TRIGGER fail_last BEFORE INSERT ON questions WHEN NEW.position = 4
        BEGIN SELECT RAISE(ABORT, 'test'); END
        """)
    let newRows = original.questions.count..<resumed.questions.count
    #expect(throws: SQLite.Failure.self) { try store.save(resumed, positions: newRows) }
    #expect(try store.questions(for: original.id).map(\.id) == original.questions.map(\.id))
    try db.execute("DROP TRIGGER fail_last")
    try store.save(resumed, positions: newRows)
    let reopened = HistoryStore(directory: folder)
    #expect(try reopened.meetings().map(\.id) == [original.id])
    #expect(try reopened.resume(original.id).record.questions.map(\.id) == resumed.questions.map(\.id))
    #expect(try reopened.pinnedQuestionIDs() == [original.questions[0].id])
    #expect(try reopened.search("前回の回答").matches.count == 1)
    #expect(try reopened.followUps(for: original.id) == [task])
    try reopened.remove(original.id)
    #expect(throws: SQLite.Failure.self) { try reopened.resume(original.id) }
}
