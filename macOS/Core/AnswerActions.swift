import Foundation

/// A draft never edits the saved answer. For an inferred card only the proposed
/// question is editable, so the words attributed to the speaker remain exact.
public struct AnswerCopy: Sendable {
    private let answer: Answer
    public let isInferred: Bool
    public let original: String
    public var body: String
    public var includeSource = true

    public init(answer: Answer, question: String) {
        self.answer = answer
        let prefix = "【推定】"
        isInferred = question.hasPrefix(prefix) && answer.source == nil
        original = isInferred ? String(question.dropFirst(prefix.count)) : answer.summary
        body = original
    }

    public var text: String {
        if isInferred {
            let label = body == original ? "【推定】" : "【推定】【編集済み】"
            return label + body + "\n" + answer.summary
        }
        guard includeSource, let source = answer.source else { return body }
        let summary = body == original ? body : "【編集済み】" + body
        return Answer(summary: summary, source: source).copyText
    }
}

extension HistoryStore {
    private func pinsDatabase() throws -> SQLite {
        let db = try database()
        try db.execute("""
            CREATE TABLE IF NOT EXISTS answer_pins (
                question_id TEXT PRIMARY KEY NOT NULL REFERENCES questions(id) ON DELETE CASCADE,
                pinned_at REAL NOT NULL
            ) STRICT
            """)
        return db
    }

    public func setPinned(_ pinned: Bool, for id: UUID, at date: Date = Date()) throws {
        let db = try pinsDatabase()
        if pinned {
            // A missing or unfinished answer must fail even if its question was already saved.
            try db.execute("""
                INSERT INTO answer_pins(question_id, pinned_at)
                VALUES ((SELECT id FROM questions WHERE id = ? AND answer IS NOT NULL), ?)
                ON CONFLICT(question_id) DO NOTHING
                """, [.text(id.uuidString), .real(date.timeIntervalSince1970)])
        } else {
            try db.execute("DELETE FROM answer_pins WHERE question_id = ?", [.text(id.uuidString)])
        }
    }

    public func pinnedQuestionIDs() throws -> [UUID] {
        var ids: [UUID] = []
        try pinsDatabase().query("SELECT question_id FROM answer_pins ORDER BY pinned_at DESC, rowid DESC") { row in
            guard let id = SQLite.text(row, 0).flatMap(UUID.init(uuidString:)) else {
                throw SQLite.Failure.invalidRecord
            }
            ids.append(id)
        }
        return ids
    }
}
