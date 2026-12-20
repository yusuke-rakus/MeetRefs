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
