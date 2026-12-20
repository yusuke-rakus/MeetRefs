import Foundation
import Testing
@testable import MeetDocsCore

@Test func copyDraftPreservesOriginalAnswerAndSource() throws {
    let url = try #require(URL(string: "https://example.org/reference"))
    let answer = Answer(summary: "元の回答", source: .init(title: "資料", url: url))
    var draft = AnswerCopy(answer: answer, question: "質問")
    #expect(draft.text == answer.copyText)
    draft.body = "編集後"
    #expect(draft.text == "【編集済み】編集後\n資料\nhttps://example.org/reference")
    draft.includeSource = false
    #expect(draft.text == "編集後")
    draft.body = draft.original
    #expect(draft.text == "元の回答")
    #expect(answer.copyText == "元の回答\n資料\nhttps://example.org/reference")
    let plain = Answer(summary: "未検索", source: nil)
    #expect(AnswerCopy(answer: plain, question: "質問").text == plain.summary)
}

@Test func inferredCopyKeepsTheQuoteEvenWhenEdited() {
    let answer = Answer(summary: "発言より「雨なら延期します」", source: nil)
    var draft = AnswerCopy(answer: answer, question: "【推定】雨ならどうしますか？")
    #expect(draft.text == "【推定】雨ならどうしますか？\n発言より「雨なら延期します」")
    draft.body = "雨天時の予定は？"
    draft.includeSource = false
    #expect(draft.text == "【推定】【編集済み】雨天時の予定は？\n発言より「雨なら延期します」")
}

@Test func pinsSurviveHistoryUpdatesAndFollowMeetingDeletion() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = HistoryStore(directory: folder)
    let now = ContinuousClock.now
    let date = Date(timeIntervalSince1970: 100)
    var first = MeetingRecord()
    var second = MeetingRecord()
    var a = QuestionRow(text: "質問A", detectedAt: now, transcriptionMS: nil, judgementMS: 1)
    var b = QuestionRow(text: "質問B", detectedAt: now, transcriptionMS: nil, judgementMS: 1)
    a.finish(.success(Answer(summary: "回答A", source: nil)), now: now)
    b.finish(.success(Answer(summary: "回答B", source: nil)), now: now)
    first.questions = [a]
    second.questions = [b]
    try store.save(first)
    try store.save(second)
    // Exercise the first pin against a populated history without the pins table.
    #expect(try store.pinnedQuestionIDs().isEmpty)
    try store.setPinned(true, for: a.id, at: date)
    try store.setPinned(true, for: b.id, at: date.addingTimeInterval(1))
    try store.setPinned(true, for: a.id, at: date.addingTimeInterval(2))
    try store.save(first, changedIndex: 0)
    let reopened = HistoryStore(directory: folder)
    #expect(try reopened.pinnedQuestionIDs() == [b.id, a.id])
    try reopened.setPinned(false, for: a.id)
    try reopened.setPinned(false, for: a.id)
    #expect(try store.pinnedQuestionIDs() == [b.id])
    #expect(try store.questions(for: first.id).first?.text == "質問A")
    try store.remove(second.id)
    #expect(try reopened.pinnedQuestionIDs().isEmpty)
    #expect(try reopened.questions(for: second.id).isEmpty)
}

@Test func pinsRejectUnsavedAndUnansweredQuestions() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = HistoryStore(directory: folder)
    var meeting = MeetingRecord()
    let row = QuestionRow(text: "質問", detectedAt: .now, transcriptionMS: nil, judgementMS: 1)
    meeting.questions.append(row)
    #expect(throws: SQLite.Failure.self) { try store.setPinned(true, for: row.id) }
    try store.save(meeting)
    #expect(throws: SQLite.Failure.self) { try store.setPinned(true, for: row.id) }
    meeting.questions[0].finish(.failure(.timeout), now: .now)
    try store.save(meeting)
    #expect(throws: SQLite.Failure.self) { try store.setPinned(true, for: row.id) }
    #expect(try store.pinnedQuestionIDs().isEmpty)
}
