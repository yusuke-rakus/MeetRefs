import Foundation
import Testing

@testable import MeetDocsCore

@Test func recordingLifecycleAndLateGeneration() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = HistoryStore(directory: dir)
    let record = MeetingRecord()
    let run = try store.beginRecording(record)
    try store.microphoneGap(run, missing: true, at: 0)
    try store.microphoneGap(run, missing: false, at: 900)
    for _ in 0..<2 {
        try store.appendLine(run, mic: true, sequence: 1, start: 1000, end: 1300, text: "了解")
    }
    try store.appendLine(run, mic: false, sequence: 1, start: 0, end: 800, text: "金曜公開")
    let old = try store.archive(record.id)
    #expect(old.lines.map(\.speaker) == ["相手", "自分"])
    #expect(old.gaps.count == 1)
    #expect(try store.finishRecording(run, as: .paused) == nil)
    #expect(try store.resume(record.id).record.runState == .paused)
    let first = try #require(try store.finishRecording(run, as: .ended))
    #expect(try store.finishRecording(run, as: .ended) == nil)
    let doc = Minutes(items: [.init(section: "決定事項", body: "金曜公開", sources: [old.lines[0].id])])
    try store.complete(first, minutes: doc)
    let next = try store.beginRecording(record)
    try store.recoverRecordings()
    #expect(try store.archive(record.id).state == .interrupted)
    let second = try #require(try store.finishRecording(next, as: .ended))
    try store.complete(second, minutes: nil, failure: "失敗")
    #expect(try store.archive(record.id).stale)
    #expect(try store.archive(record.id).minutes?.items.first?.body == "金曜公開")
    let retry = try #require(try store.finishRecording(next, as: .ended))
    let other = try store.beginRecording(MeetingRecord())
    try store.complete(retry, minutes: doc)
    #expect(try store.archive(record.id).stale == false)
    let last = try store.beginRecording(record)
    let late = try #require(try store.finishRecording(last, as: .ended))
    try store.remove(record.id)
    try store.complete(late, minutes: doc)
    #expect(try store.meetings().map(\.id) == [other.meeting])
    for table in ["utterances", "capture_gaps", "meeting_documents", "generation_jobs", "document_sources"] {
        #expect(try store.database().scalar("SELECT count(*) FROM \(table)") == "0")
    }
}

@Test func microphoneFollowsOnlyKnownMeetActions() {
    #expect(MeetMicLabel.enabled("マイクをオフにする（⌘ + D）") == true)
    #expect(MeetMicLabel.enabled("マイクをオンにする") == false)
    #expect(MeetMicLabel.enabled("Turn off microphone (⌘ + d)") == true)
    #expect(MeetMicLabel.enabled("Turn on microphone") == false)
    #expect(MeetMicLabel.enabled("Turn off microphone for everyone") == nil)
    #expect(MeetMicLabel.enabled("タブをミュート") == nil)
    #expect(MeetMicLabel.enabled("") == nil)
}

@Test func migrationAndInterruptedGeneration() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try SQLite(url: dir.appending(path: "history.sqlite"))
    try db.execute("CREATE TABLE meetings(id TEXT PRIMARY KEY, started REAL NOT NULL, project_name TEXT) STRICT")
    let id = UUID()
    try db.execute("INSERT INTO meetings VALUES(?,1,'以前の会議')", [.text(id.uuidString)])
    let store = HistoryStore(directory: dir)
    let old = try #require(try store.meetings().first)
    #expect(old.id == id && old.runState == nil)
    #expect(try db.scalar("PRAGMA user_version") == "1")
    let first = try store.beginRecording(old)
    try store.appendLine(first, mic: false, sequence: 1, start: 0, end: 100, text: "開始")
    let job = try #require(try store.finishRecording(first, as: .ended))
    try store.recoverRecordings()
    #expect(try store.archive(id).job == "failed")
    let retry = try #require(try store.finishRecording(first, as: .ended))
    try store.complete(job, minutes: nil, failure: "古い処理")
    #expect(try store.archive(id).job == "running")
    let second = try store.beginRecording(old)
    try store.complete(retry, minutes: Minutes(items: []))
    #expect(try store.archive(id).minutes == nil)
    try store.appendLine(second, mic: true, sequence: 1, start: 0, end: 10, text: "再開")
    #expect(try store.archive(id).lines.map(\.text) == ["開始", "再開"])
}

@Test func migrationRollsBackOnIndexConflict() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try SQLite(url: dir.appending(path: "history.sqlite"))
    try db.execute("CREATE TABLE transcript_order(id TEXT)")
    #expect(throws: SQLite.Failure.self) { try HistoryStore(directory: dir).database() }
    #expect(try db.scalar("PRAGMA user_version") == "0")
    #expect(try db.scalar("SELECT name FROM sqlite_master WHERE name='meeting_runs'") == nil)
    try db.execute("DROP TABLE transcript_order")
    #expect(try HistoryStore(directory: dir).meetings().isEmpty)
}
