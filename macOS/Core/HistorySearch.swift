import Foundation
import SQLite3

public enum HistoryProject: Hashable, Sendable {
    case all, unassigned, named(String)

    public func includes(_ name: String?) -> Bool {
        switch self {
        case .all: true
        case .unassigned: name == nil
        case .named(let target): target == name
        }
    }
}

public struct HistoryMatch: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let meetingID: UUID
    public let started: Date
    public let projectName: String?
    public let position: Int
    public let question: String
    public let excerpt: String

    fileprivate var order: (Double, String, Int) {
        (started.timeIntervalSince1970, meetingID.uuidString, position)
    }
}

public struct HistoryPage: Sendable {
    public let matches: [HistoryMatch]
    public let hasMore: Bool
}

private struct HistoryTerms {
    let words: [String]

    init(_ query: String) {
        words = normalized(query).lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    // Every term must occur, but question, answer and citation may contribute different terms.
    func excerpt(_ question: String, _ summary: String?, _ title: String?, _ url: String?) -> String? {
        if words.isEmpty { return summary ?? "" }
        var unmatched = words
        var preview: String?
        for case let field? in [question, summary, title, url] {
            let folded = normalized(field).lowercased()
            unmatched.removeAll { word in
                guard let range = folded.range(of: word, options: .literal) else { return false }
                if preview == nil || preview == question {
                    let start = folded.distance(from: folded.startIndex, to: range.lowerBound)
                    // Keep short answers intact. Only shift the excerpt for a distant hit.
                    preview = start <= 48 ? field : "…" + field.dropFirst(start - 18)
                }
                return true
            }
            if unmatched.isEmpty { break }
        }
        return unmatched.isEmpty ? (preview == question ? summary ?? "" : preview) : nil
    }
}

extension HistoryStore {
    /// Fetch one more match than displayed to determine whether another page exists.
    /// The live meeting replaces its saved copy, even when saving failed.
    public func search(_ query: String, project: HistoryProject = .all, current: MeetingRecord? = nil,
                       pinned: [UUID]? = nil, after: HistoryMatch? = nil) throws -> HistoryPage {
        try Task.checkCancellation()
        let size = 30
        let terms = HistoryTerms(query)
        var sql = """
            SELECT q.id, q.meeting_id, m.started, m.project_name, q.position, q.question,
                   q.answer, q.source_title, q.source_url
            FROM questions q JOIN meetings m ON q.meeting_id = m.id
            """
        var values: [SQLite.Value] = []
        var conditions: [String] = []
        var order = "m.started DESC, m.id DESC, q.position DESC"
        // json_each keeps the supplied pin order without a dependency on how pins are stored.
        let pinOrder = pinned.map { Dictionary(zip($0, $0.indices), uniquingKeysWith: min) }
        if let pinned {
            guard pinOrder?.count == pinned.count else { throw SQLite.Failure.invalidRecord }
            let ids = try JSONEncoder().encode(pinned)
            sql += " JOIN json_each(?) p ON p.value = q.id"
            values.append(.text(String(decoding: ids, as: UTF8.self)))
            order = "p.key"
            if let after, let rank = pinOrder?[after.id] {
                conditions.append("p.key > ?")
                values.append(.integer(rank))
            }
        } else if let after {
            conditions.append("(m.started, m.id, q.position) < (?, ?, ?)")
            values += [.real(after.order.0), .text(after.order.1), .integer(after.position)]
        }
        if let current {
            conditions.append("m.id != ?")
            values.append(.text(current.id.uuidString))
        }
        switch project {
        case .all: break
        case .unassigned: conditions.append("m.project_name IS NULL")
        case .named(let name):
            conditions.append("m.project_name = ?")
            values.append(.text(name))
        }
        if !conditions.isEmpty { sql += " WHERE " + conditions.joined(separator: " AND ") }
        sql += " ORDER BY " + order

        var matches: [HistoryMatch] = []
        try database().query(sql, values, while: { matches.count <= size }) { row in
            try Task.checkCancellation()
            guard let question = SQLite.text(row, 5) else { throw SQLite.Failure.invalidRecord }
            guard let preview = terms.excerpt(question, SQLite.text(row, 6), SQLite.text(row, 7), SQLite.text(row, 8))
            else { return }
            guard let id = SQLite.text(row, 0).flatMap(UUID.init(uuidString:)),
                  let meetingID = SQLite.text(row, 1).flatMap(UUID.init(uuidString:)),
                  let position = SQLite.integer(row, 4)
            else { throw SQLite.Failure.invalidRecord }
            matches.append(HistoryMatch(id: id, meetingID: meetingID,
                                        started: Date(timeIntervalSince1970: sqlite3_column_double(row, 2)),
                                        projectName: SQLite.text(row, 3), position: position,
                                        question: question, excerpt: preview))
        }

        if let current, project.includes(current.projectName) {
            var liveCount = 0
            for (position, row) in current.questions.enumerated().reversed() {
                try Task.checkCancellation()
                if let pinOrder {
                    guard let rank = pinOrder[row.id], rank > (after.flatMap { pinOrder[$0.id] } ?? -1) else { continue }
                } else if let after, (current.started.timeIntervalSince1970, current.id.uuidString, position) >= after.order {
                    continue
                }
                var answer: Answer?
                if case .success(let result) = row.result { answer = result }
                guard let preview = terms.excerpt(row.text, answer?.summary, answer?.source?.title,
                                                  answer?.source?.url.absoluteString) else { continue }
                matches.append(HistoryMatch(id: row.id, meetingID: current.id, started: current.started,
                                            projectName: current.projectName, position: position,
                                            question: row.text, excerpt: preview))
                liveCount += 1
                if pinOrder == nil, liveCount > size { break }
            }
            matches.sort {
                if let pinOrder { return pinOrder[$0.id, default: .max] < pinOrder[$1.id, default: .max] }
                return $0.order > $1.order
            }
        }
        return HistoryPage(matches: Array(matches.prefix(size)), hasMore: matches.count > size)
    }
}
