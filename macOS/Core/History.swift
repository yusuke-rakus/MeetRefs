import Foundation
import SQLite3

public struct QuestionRow: Identifiable, Sendable {
    public struct Timing: Sendable {
        public let stage: SearchStage
        public let milliseconds: Int
    }

    public enum Outcome: Sendable {
        case success(Answer)
        case failure(SearchFailure)
    }

    public let id: UUID
    public let text: String
    // Wall time is only available for questions detected in this session.
    public let detectedTime: Date?
    public let transcriptionMS: Int?
    public let judgementMS: Int
    public private(set) var timings: [Timing] = []
    public private(set) var result: Outcome?
    public private(set) var totalMS: Int?
    public private(set) var stage: SearchStage?
    private var stageSince: ContinuousClock.Instant?
    private var detectedAt: ContinuousClock.Instant?

    public init(text: String, detectedAt: ContinuousClock.Instant, transcriptionMS: Int?, judgementMS: Int) {
        id = UUID()
        self.text = text
        detectedTime = Date()
        self.detectedAt = detectedAt
        self.transcriptionMS = transcriptionMS
        self.judgementMS = judgementMS
    }

    public mutating func retry(at now: ContinuousClock.Instant) -> Bool {
        guard case .failure(let failure) = result, failure != .stopped, detectedAt != nil else { return false }
        result = nil
        totalMS = nil
        timings.removeAll()
        detectedAt = now
        advance(to: .queued, now: now)
        return true
    }

    public mutating func advance(to next: SearchStage?, now: ContinuousClock.Instant) {
        if let stage, let stageSince {
            timings.append(Timing(stage: stage, milliseconds: milliseconds(stageSince.duration(to: now))))
        }
        stage = next
        stageSince = next == nil ? nil : now
    }

    public mutating func finish(_ outcome: Result<Answer, SearchFailure>, now: ContinuousClock.Instant) {
        advance(to: nil, now: now)
        switch outcome {
        case .success(let answer): result = .success(answer)
        case .failure(let error): result = .failure(error)
        }
        if let detectedAt { totalMS = milliseconds(detectedAt.duration(to: now)) + (transcriptionMS ?? 0) }
    }

    fileprivate init(row: OpaquePointer) throws {
        guard let id = SQLite.text(row, 0).flatMap(UUID.init(uuidString:)),
              let text = SQLite.text(row, 1), let judgement = SQLite.integer(row, 3)
        else { throw SQLite.Failure.invalidRecord }
        self.id = id
        detectedTime = nil
        self.text = text
        transcriptionMS = SQLite.integer(row, 2)
        judgementMS = judgement
        totalMS = SQLite.integer(row, 4)
        if let summary = SQLite.text(row, 5) {
            var source: Answer.Source?
            if let raw = SQLite.text(row, 7) {
                guard let url = Citation.publicURL(raw), let title = SQLite.text(row, 6)
                else { throw SQLite.Failure.invalidRecord }
                source = Answer.Source(title: title, url: url)
            }
            result = .success(Answer(summary: summary, source: source))
        } else if let raw = SQLite.text(row, 8) {
            guard let failure = SearchFailure(rawValue: raw) else { throw SQLite.Failure.invalidRecord }
            result = .failure(failure)
        } else {
            result = .failure(.stopped)
        }
    }

    fileprivate mutating func appendTiming(from row: OpaquePointer) throws {
        guard let raw = SQLite.text(row, 9) else { return }
        guard let stage = SearchStage(rawValue: raw), let duration = SQLite.integer(row, 10)
        else { throw SQLite.Failure.invalidRecord }
        timings.append(Timing(stage: stage, milliseconds: duration))
    }
}

public func milliseconds(_ duration: Duration) -> Int {
    let parts = duration.components
    return Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
}

public struct MeetingRecord: Identifiable, Sendable {
    public let id: UUID
    public let started: Date
    public let projectName: String?
    public var questions: [QuestionRow] = []
    public fileprivate(set) var runState: RunState?
    public fileprivate(set) var savedQuestionCount = 0
    public fileprivate(set) var savedFollowUpCount = 0

    public init(id: UUID = UUID(), started: Date = Date(), projectName: String? = nil) {
        self.id = id
        self.started = started
        self.projectName = projectName
    }
}

public struct HistoryStore: Sendable {
    private let directory: URL

    public init(directory: URL = URL.applicationSupportDirectory.appending(path: "Meet Docs/History")) {
        self.directory = directory
    }

    func database() throws -> SQLite {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let db = try SQLite(url: directory.appending(path: "history.sqlite"))
        try db.execute("""
            CREATE TABLE IF NOT EXISTS meetings (
                id TEXT PRIMARY KEY, started REAL NOT NULL, project_name TEXT
            ) STRICT
            """)
        try db.execute("""
            CREATE TABLE IF NOT EXISTS questions (
                id TEXT PRIMARY KEY,
                meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
                position INTEGER NOT NULL, question TEXT NOT NULL,
                transcription_ms INTEGER, judgement_ms INTEGER NOT NULL, total_ms INTEGER,
                answer TEXT, source_title TEXT, source_url TEXT, failure TEXT,
                UNIQUE(meeting_id, position)
            ) STRICT
            """)
        try db.execute("""
            CREATE TABLE IF NOT EXISTS timings (
                question_id TEXT NOT NULL REFERENCES questions(id) ON DELETE CASCADE,
                position INTEGER NOT NULL, stage TEXT NOT NULL, milliseconds INTEGER NOT NULL,
                PRIMARY KEY(question_id, position)
            ) STRICT
            """)
        try db.execute("""
            CREATE TABLE IF NOT EXISTS follow_ups (
                meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
                id TEXT NOT NULL, kind TEXT NOT NULL, content TEXT NOT NULL,
                owner TEXT NOT NULL, deadline TEXT NOT NULL, progress TEXT NOT NULL,
                turn INTEGER NOT NULL, quote TEXT NOT NULL,
                PRIMARY KEY(meeting_id, id)
            ) STRICT
            """)
        try db.migrateMinutes()
        return db
    }

    func ensureMeeting(_ meeting: MeetingRecord, in db: SQLite) throws {
        try db.execute("""
            INSERT INTO meetings(id, started, project_name) VALUES (?, ?, ?)
            ON CONFLICT(id) DO NOTHING
            """, [.text(meeting.id.uuidString), .real(meeting.started.timeIntervalSince1970),
                  .text(meeting.projectName)])
    }

    func save(_ item: FollowUp, for meeting: MeetingRecord) throws {
        guard item.valid, item.turn > 0, (1...100).contains(item.quote.count) else {
            throw SQLite.Failure.invalidRecord
        }
        let db = try database()
        try db.transaction {
            try ensureMeeting(meeting, in: db)
            try db.execute("""
                INSERT INTO follow_ups(meeting_id, id, kind, content, owner, deadline, progress, turn, quote)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(meeting_id, id) DO UPDATE SET kind = excluded.kind, content = excluded.content,
                    owner = excluded.owner, deadline = excluded.deadline, progress = excluded.progress,
                    turn = excluded.turn, quote = excluded.quote
                """, [.text(meeting.id.uuidString), .text(item.id.uuidString), .text(item.kind.rawValue),
                      .text(item.content), .text(item.owner), .text(item.deadline), .text(item.progress),
                      .integer(item.turn), .text(item.quote)])
        }
    }

    public func updateAssignment(_ original: FollowUp, owner: String, deadline: String, for id: UUID) throws -> FollowUp {
        var edited = original
        edited.owner = owner
        edited.deadline = deadline
        guard edited.valid, !original.withdrawn else { throw SQLite.Failure.invalidRecord }
        let db = try database()
        try db.transaction {
            try db.execute("""
                UPDATE follow_ups SET owner = ?, deadline = ?
                WHERE meeting_id = ? AND id = ? AND turn = ? AND owner = ? AND deadline = ? AND progress = ?
                """, [.text(owner), .text(deadline), .text(id.uuidString), .text(original.id.uuidString),
                      .integer(original.turn), .text(original.owner), .text(original.deadline), .text(original.progress)])
            try db.query("SELECT changes()") { row in
                guard SQLite.integer(row, 0) == 1 else { throw SQLite.Failure.invalidRecord }
            }
        }
        return edited
    }

    public func followUps(for id: UUID) throws -> [FollowUp] {
        var items = [FollowUp]()
        try database().query("""
            SELECT id, kind, content, owner, deadline, progress, turn, quote
            FROM follow_ups WHERE meeting_id = ? ORDER BY turn, rowid
            """, [.text(id.uuidString)]) { row in
            guard let key = SQLite.text(row, 0).flatMap(UUID.init(uuidString:)),
                  let kind = SQLite.text(row, 1).flatMap(FollowUp.Kind.init(rawValue:)),
                  let content = SQLite.text(row, 2), let owner = SQLite.text(row, 3),
                  let deadline = SQLite.text(row, 4), let progress = SQLite.text(row, 5),
                  let turn = SQLite.integer(row, 6), let quote = SQLite.text(row, 7)
            else { throw SQLite.Failure.invalidRecord }
            let item = FollowUp(id: key, turn: turn, quote: quote, kind: kind, content: content,
                                owner: owner, deadline: deadline, withdrawn: progress == "撤回")
            guard item.progress == progress else { throw SQLite.Failure.invalidRecord }
            items.append(item)
        }
        return items
    }

    public func save(_ meeting: MeetingRecord, changedIndex: Int? = nil) throws {
        if let changedIndex {
            guard meeting.questions.indices.contains(changedIndex) else { throw SQLite.Failure.invalidRecord }
            try save(meeting, positions: changedIndex..<(changedIndex + 1))
        } else {
            try save(meeting, positions: meeting.questions.indices)
        }
    }

    /// Retry the current run atomically without re-encoding rows from earlier runs.
    public func save(_ meeting: MeetingRecord, positions: Range<Int>) throws {
        guard positions.lowerBound >= 0, positions.upperBound <= meeting.questions.count else {
            throw SQLite.Failure.invalidRecord
        }
        guard !positions.isEmpty else { return }
        let db = try database()
        try db.transaction {
            try ensureMeeting(meeting, in: db)
            for index in positions {
                try save(meeting.questions[index], meetingID: meeting.id, position: index, in: db)
            }
        }
    }

    private func save(_ question: QuestionRow, meetingID: UUID, position: Int, in db: SQLite) throws {
        var answer: Answer?
        var failure: SearchFailure?
        switch question.result {
        case .success(let value): answer = value
        case .failure(let error): failure = error
        case nil: break
        }
        let id = SQLite.Value.text(question.id.uuidString)
        try db.execute("""
            INSERT INTO questions(id, meeting_id, position, question, transcription_ms, judgement_ms,
                                  total_ms, answer, source_title, source_url, failure)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET total_ms = excluded.total_ms, answer = excluded.answer,
                source_title = excluded.source_title, source_url = excluded.source_url, failure = excluded.failure
            """, [id, .text(meetingID.uuidString), .integer(position), .text(question.text),
                  .integer(question.transcriptionMS), .integer(question.judgementMS), .integer(question.totalMS),
                  .text(answer?.summary), .text(answer?.source?.title), .text(answer?.source?.url.absoluteString),
                  .text(failure?.rawValue)])
        try db.execute("DELETE FROM timings WHERE question_id = ?", [id])
        for (index, timing) in question.timings.enumerated() {
            try db.execute("""
                INSERT INTO timings(question_id, position, stage, milliseconds) VALUES (?, ?, ?, ?)
                """, [id, .integer(index), .text(timing.stage.rawValue), .integer(timing.milliseconds)])
        }
    }

    public func remove(_ id: UUID) throws {
        try database().execute("DELETE FROM meetings WHERE id = ?", [.text(id.uuidString)])
    }

    public func meetings() throws -> [MeetingRecord] {
        var records: [MeetingRecord] = []
        try database().query("""
            SELECT id, started, project_name,
                (SELECT count(*) FROM questions WHERE meeting_id = meetings.id),
                (SELECT count(*) FROM follow_ups WHERE meeting_id = meetings.id),
                (SELECT state FROM meeting_runs WHERE meeting_id = meetings.id ORDER BY number DESC LIMIT 1)
            FROM meetings ORDER BY started DESC, rowid DESC
            """) { row in
            guard let id = SQLite.text(row, 0).flatMap(UUID.init(uuidString:)) else {
                throw SQLite.Failure.invalidRecord
            }
            let started = Date(timeIntervalSince1970: sqlite3_column_double(row, 1))
            var record = MeetingRecord(id: id, started: started, projectName: SQLite.text(row, 2))
            record.savedQuestionCount = Int(sqlite3_column_int64(row, 3))
            record.savedFollowUpCount = Int(sqlite3_column_int64(row, 4))
            record.runState = SQLite.text(row, 5).flatMap(RunState.init)
            records.append(record)
        }
        return records
    }

    public func resume(_ id: UUID) throws -> (record: MeetingRecord, items: [FollowUp]) {
        guard var record = try meetings().first(where: { $0.id == id }) else {
            throw SQLite.Failure.invalidRecord
        }
        record.questions = try questions(for: id)
        let items = try followUps(for: id)
        guard !record.questions.isEmpty || !items.isEmpty || record.runState != nil else { throw SQLite.Failure.invalidRecord }
        return (record, items)
    }

    public func questions(for id: UUID) throws -> [QuestionRow] {
        var questions: [QuestionRow] = []
        try database().query("""
            SELECT q.id, q.question, q.transcription_ms, q.judgement_ms, q.total_ms,
                   q.answer, q.source_title, q.source_url, q.failure, t.stage, t.milliseconds
            FROM questions q LEFT JOIN timings t ON t.question_id = q.id
            WHERE q.meeting_id = ? ORDER BY q.position, t.position
            """, [.text(id.uuidString)]) { row in
            if questions.isEmpty || questions.last?.id.uuidString != SQLite.text(row, 0) {
                questions.append(try QuestionRow(row: row))
            }
            try questions[questions.count - 1].appendTiming(from: row)
        }
        return questions
    }
}
