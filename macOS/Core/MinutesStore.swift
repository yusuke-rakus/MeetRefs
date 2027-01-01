import Foundation
import SQLite3

public enum RunState: String, Sendable {
    case recording, paused, interrupted, ended
    public var label: String {
        switch self {
        case .recording: "記録中"
        case .paused: "一時停止"
        case .interrupted: "中断"
        case .ended: "終了"
        }
    }
}

public struct Recording: Sendable, Equatable {
    public let meeting: UUID
    public let id: String
}

public struct Generation: Sendable {
    public let run: Recording
    public let attempt: String
}

public struct SpeechLine: Identifiable, Codable, Sendable {
    public let id: String
    public let time: Date
    public let speaker: String
    public let text: String
}

public struct Minutes: Codable, Sendable {
    public struct Item: Codable, Sendable {
        public let section: String
        public let body: String
        public let sources: [String]
    }
    public let items: [Item]
}

public struct MeetingArchive: Sendable {
    public var run: Recording?
    public var state: RunState?
    public var lines: [SpeechLine] = []
    public var gaps: [String] = []
    public var minutes: Minutes?
    public var stale = false
    public var job: String?
    public var error: String?
    public init() {}
}

extension SQLite {
    func scalar(_ sql: String, _ args: [Value] = []) throws -> String? {
        var value: String?
        try query(sql, args) { value = SQLite.text($0, 0) }
        return value
    }

    func migrateMinutes() throws {
        guard try scalar("PRAGMA user_version") == "0" else { return }
        try transaction {
            for definition in [
                """
                meeting_runs(
                    id TEXT PRIMARY KEY, meeting_id TEXT NOT NULL REFERENCES meetings ON DELETE CASCADE,
                    number INTEGER NOT NULL, started REAL NOT NULL, ended REAL,
                    state TEXT NOT NULL CHECK(state IN ('recording','paused','interrupted','ended')),
                    UNIQUE(meeting_id, number), UNIQUE(meeting_id, id))
                """,
                """
                utterances(
                    id TEXT PRIMARY KEY, run_id TEXT NOT NULL REFERENCES meeting_runs ON DELETE CASCADE,
                    source TEXT NOT NULL CHECK(source IN ('microphone','browser')), sequence INTEGER NOT NULL,
                    start_ms INTEGER NOT NULL CHECK(start_ms>=0), end_ms INTEGER NOT NULL CHECK(end_ms>=start_ms),
                    body TEXT NOT NULL, UNIQUE(run_id, source, sequence))
                """,
                """
                capture_gaps(
                    id INTEGER PRIMARY KEY, run_id TEXT NOT NULL REFERENCES meeting_runs ON DELETE CASCADE,
                    source TEXT NOT NULL, start_ms INTEGER NOT NULL, end_ms INTEGER, reason TEXT NOT NULL)
                """,
                """
                meeting_documents(
                    id TEXT PRIMARY KEY, meeting_id TEXT NOT NULL UNIQUE, run_id TEXT NOT NULL,
                    body TEXT NOT NULL, version INTEGER NOT NULL, generated REAL NOT NULL,
                    FOREIGN KEY(meeting_id,run_id) REFERENCES meeting_runs(meeting_id,id) ON DELETE CASCADE)
                """,
                """
                generation_jobs(
                    meeting_id TEXT NOT NULL, run_id TEXT NOT NULL, attempt TEXT NOT NULL,
                    state TEXT NOT NULL, updated REAL NOT NULL, error TEXT,
                    PRIMARY KEY(meeting_id,run_id),
                    FOREIGN KEY(meeting_id,run_id) REFERENCES meeting_runs(meeting_id,id) ON DELETE CASCADE)
                """,
                """
                document_sources(
                    document_id TEXT NOT NULL REFERENCES meeting_documents ON DELETE CASCADE,
                    item INTEGER NOT NULL, utterance_id TEXT NOT NULL REFERENCES utterances ON DELETE CASCADE,
                    PRIMARY KEY(document_id,item,utterance_id))
                """,
            ] {
                try execute("CREATE TABLE IF NOT EXISTS \(definition) STRICT")
            }
            try execute("CREATE INDEX IF NOT EXISTS transcript_order ON utterances(run_id,start_ms,id)")
            try query("PRAGMA foreign_key_check") { _ in throw Failure.invalidRecord }
            try execute("PRAGMA user_version = 1")
        }
    }
}

extension HistoryStore {
    public func recoverRecordings() throws {
        let db = try database()
        try db.transaction {
            try db.execute("UPDATE meeting_runs SET state='interrupted' WHERE state='recording'")
            try db.execute(
                """
                UPDATE generation_jobs SET state='failed', error='生成が中断されました。'
                WHERE state IN ('pending','running')
                """)
        }
    }

    public func beginRecording(_ record: MeetingRecord) throws -> Recording {
        let db = try database()
        let run = Recording(meeting: record.id, id: UUID().uuidString)
        let key = SQLite.Value.text(record.id.uuidString)
        try db.transaction {
            try ensureMeeting(record, in: db)
            try db.execute("UPDATE generation_jobs SET state='obsolete' WHERE meeting_id=?", [key])
            try db.execute(
                """
                INSERT INTO meeting_runs(id,meeting_id,number,started,state)
                SELECT ?,?,COALESCE(MAX(number),0)+1,?,'recording' FROM meeting_runs WHERE meeting_id=?
                """, [.text(run.id), key, .real(Date().timeIntervalSince1970), key])
        }
        return run
    }

    public func appendLine(_ run: Recording, mic: Bool, sequence: Int, start: Int, end: Int, text: String) throws {
        let db = try database()
        try db.execute(
            """
            INSERT INTO utterances SELECT ?,id,?,?,?,?,? FROM meeting_runs WHERE id=? AND state='recording'
            ON CONFLICT(run_id,source,sequence) DO NOTHING
            """,
            [
                .text(UUID().uuidString), .text(mic ? "microphone" : "browser"), .integer(sequence),
                .integer(start), .integer(end), .text(text), .text(run.id),
            ])
    }

    public func microphoneGap(_ run: Recording, missing: Bool, at ms: Int) throws {
        let db = try database()
        if missing {
            try db.execute(
                """
                INSERT INTO capture_gaps(run_id,source,start_ms,reason) VALUES (?,'microphone',?,'マイク状態を確認できません')
                """, [.text(run.id), .integer(ms)])
        } else {
            try db.execute(
                "UPDATE capture_gaps SET end_ms=? WHERE run_id=? AND end_ms IS NULL",
                [.integer(ms), .text(run.id)])
        }
    }

    public func finishRecording(_ run: Recording, as state: RunState) throws -> Generation? {
        let db = try database()
        let key = SQLite.Value.text(run.meeting.uuidString)
        let now = SQLite.Value.real(Date().timeIntervalSince1970)
        var job: Generation?
        try db.transaction {
            guard state != .recording,
                try db.scalar(
                    """
                    SELECT id FROM meeting_runs WHERE meeting_id=? ORDER BY number DESC LIMIT 1
                    """, [key]) == run.id
            else { throw SQLite.Failure.invalidRecord }
            let previous = try db.scalar("SELECT state FROM meeting_runs WHERE id=?", [.text(run.id)])
            if previous == "ended" {
                guard state == .ended,
                    try db.scalar("SELECT state FROM generation_jobs WHERE run_id=?", [.text(run.id)]) == "failed"
                else { return }
            }
            try db.execute(
                "UPDATE meeting_runs SET state=?,ended=COALESCE(ended,?) WHERE id=?",
                [.text(state.rawValue), now, .text(run.id)])
            guard state == .ended,
                try db.scalar(
                    """
                    SELECT 1 FROM utterances u JOIN meeting_runs r ON r.id=u.run_id WHERE r.meeting_id=? LIMIT 1
                    """, [key]) != nil
            else { return }
            let attempt = UUID().uuidString
            try db.execute(
                """
                INSERT INTO generation_jobs VALUES(?,?,?,'running',?,NULL)
                ON CONFLICT(meeting_id,run_id) DO UPDATE SET state='running',attempt=excluded.attempt,
                  updated=excluded.updated,error=NULL
                """, [key, .text(run.id), .text(attempt), now])
            job = Generation(run: run, attempt: attempt)
        }
        return job
    }

    public func complete(_ job: Generation, minutes: Minutes?, failure: String? = nil) throws {
        let db = try database()
        let key = SQLite.Value.text(job.run.meeting.uuidString)
        let now = SQLite.Value.real(Date().timeIntervalSince1970)
        try db.transaction {
            guard
                try db.scalar(
                    """
                    SELECT attempt FROM generation_jobs WHERE meeting_id=? AND run_id=? AND state='running'
                    """, [key, .text(job.run.id)]) == job.attempt
            else { return }
            if let minutes {
                let body = String(decoding: try JSONEncoder().encode(minutes), as: UTF8.self)
                try db.execute("DELETE FROM meeting_documents WHERE meeting_id=?", [key])
                try db.execute(
                    "INSERT INTO meeting_documents VALUES(?,?,?,?,1,?)",
                    [key, key, .text(job.run.id), .text(body), now])
                for (index, item) in minutes.items.enumerated() {
                    for id in Set(item.sources) {
                        guard
                            try db.scalar(
                                """
                                SELECT r.meeting_id FROM utterances u JOIN meeting_runs r ON r.id=u.run_id WHERE u.id=?
                                """, [.text(id)]) == job.run.meeting.uuidString
                        else { throw SQLite.Failure.invalidRecord }
                        try db.execute("INSERT INTO document_sources VALUES(?,?,?)", [key, .integer(index), .text(id)])
                    }
                }
            }
            try db.execute(
                "UPDATE generation_jobs SET state=?,updated=?,error=? WHERE run_id=?",
                [.text(minutes == nil ? "failed" : "success"), now, .text(failure), .text(job.run.id)])
        }
    }

    public func archive(_ id: UUID) throws -> MeetingArchive {
        let db = try database()
        let args = [SQLite.Value.text(id.uuidString)]
        var result = MeetingArchive()
        try db.query(
            """
            SELECT r.id,r.state,j.state,j.error,d.body,d.run_id FROM meeting_runs r
            LEFT JOIN generation_jobs j ON j.run_id=r.id LEFT JOIN meeting_documents d ON d.meeting_id=r.meeting_id
            WHERE r.meeting_id=? ORDER BY r.number DESC LIMIT 1
            """, args
        ) { row in
            guard let run = SQLite.text(row, 0) else { return }
            result.run = Recording(meeting: id, id: run)
            result.state = SQLite.text(row, 1).flatMap(RunState.init)
            result.job = SQLite.text(row, 2)
            result.error = SQLite.text(row, 3)
            if let body = SQLite.text(row, 4) {
                result.minutes = try JSONDecoder().decode(Minutes.self, from: Data(body.utf8))
                result.stale = SQLite.text(row, 5) != run
            }
        }
        try db.query(
            """
            SELECT u.id,r.started+u.start_ms/1000.0,u.source,u.body FROM meeting_runs r JOIN utterances u ON r.id=u.run_id
            WHERE r.meeting_id=? ORDER BY r.number,u.start_ms,u.id
            """, args
        ) { row in
            result.lines.append(
                SpeechLine(
                    id: SQLite.text(row, 0)!, time: Date(timeIntervalSince1970: sqlite3_column_double(row, 1)),
                    speaker: SQLite.text(row, 2) == "microphone" ? "自分" : "相手", text: SQLite.text(row, 3)!))
        }
        try db.query(
            """
            SELECT r.started+g.start_ms/1000.0,r.started+g.end_ms/1000.0,g.reason FROM meeting_runs r
            JOIN capture_gaps g ON r.id=g.run_id WHERE r.meeting_id=? ORDER BY r.number,g.start_ms
            """, args
        ) { row in
            func time(_ i: Int32) -> String {
                Date(timeIntervalSince1970: sqlite3_column_double(row, i)).formatted(date: .omitted, time: .standard)
            }
            result.gaps.append(
                "\(time(0))〜\(SQLite.text(row,1) == nil ? "区間終了" : time(1)) 自分の声なし（\(SQLite.text(row,2)!)）")
        }
        return result
    }
}
