import Foundation
import Observation
import CryptoKit

public struct KnowledgeHit: Identifiable, Sendable {
    public let id = UUID()
    public let document: KnowledgeDocument
    public let lines: ClosedRange<Int>
    public let heading: String
    public let excerpt: String
    fileprivate let version: SHA256.Digest
    fileprivate let score: Int
}

private struct Results: Sendable {
    var hits: [KnowledgeHit] = []
    var unreadable: [String] = []

    mutating func search(_ document: KnowledgeDocument, term: String) {
        guard let lines = try? document.read() else {
            unreadable.append(document.path)
            return
        }
        let version = Self.version(lines)
        var heading = ""
        var headingLine = 0
        var start = 0
        var hasParagraph = false

        func consider(_ range: ClosedRange<Int>, body: String) {
            let titleMatch = heading.localizedCaseInsensitiveContains(term)
            let match = body.range(of: term, options: .caseInsensitive)
            guard titleMatch || match != nil else { return }
            let score = match == nil ? 1 : (titleMatch ? 3 : 2)
            guard hits.count < 3 || score > hits[2].score else { return }
            let from = match.map { body.index($0.lowerBound, offsetBy: -45, limitedBy: body.startIndex) ?? body.startIndex }
                ?? body.startIndex
            let excerpt = (from == body.startIndex ? "" : "…") + body[from...].prefix(180)
            let hit = KnowledgeHit(document: document, lines: range, heading: String(heading.prefix(120)),
                                   excerpt: String(excerpt), version: version, score: score)
            hits.insert(hit, at: hits.firstIndex { $0.score < score } ?? hits.count)
            if hits.count > 3 { hits.removeLast() }
        }

        for index in 0...lines.count {
            if Task.isCancelled { return }
            let line = index == lines.count ? "" : lines[index].trimmingCharacters(in: .whitespaces)
            let hashes = line.prefix(while: { $0 == "#" }).count
            let title = (1...6).contains(hashes) && line.dropFirst(hashes).first?.isWhitespace == true
            if line.isEmpty || title {
                if start < index {
                    consider((start + 1)...index, body: lines[start..<index].joined(separator: " "))
                    hasParagraph = true
                }
                start = index + 1
                if title || index == lines.count {
                    if !hasParagraph && headingLine > 0 { consider(headingLine...headingLine, body: "") }
                    heading = String(line.dropFirst(hashes)).trimmingCharacters(in: .whitespaces)
                    headingLine = index + 1
                    hasParagraph = false
                }
            }
        }
    }

    static func version(_ lines: [String]) -> SHA256.Digest {
        SHA256.hash(data: Data(lines.joined(separator: "\n").utf8))
    }

    @concurrent static func find(_ term: String, in documents: [KnowledgeDocument]) async -> Results {
        var result = Results()
        for document in documents {
            if Task.isCancelled { break }
            result.search(document, term: term)
        }
        return result
    }

    @concurrent static func source(_ hit: KnowledgeHit) async -> [String]? {
        guard let lines = try? hit.document.read(), version(lines) == hit.version else { return nil }
        return lines
    }
}

@Observable @MainActor
public final class ProjectKnowledge {
    public private(set) var documents: [KnowledgeDocument] = []
    public private(set) var meetingID: UUID?
    public private(set) var projectID: String?
    public private(set) var hits: [KnowledgeHit] = []
    public private(set) var message = ""
    public private(set) var source: (hit: KnowledgeHit, lines: [String])?
    public private(set) var busy = false
    public var query = "" {
        didSet { if query != oldValue { clearResults() } }
    }
    @ObservationIgnored private var work: Task<Void, Never>?

    public init() {}

    public func add(_ urls: [URL], project: CodexProject) {
        guard meetingID == nil else { return }
        if projectID != project.id { reset() }
        projectID = project.id
        message = ""
        for url in urls {
            guard let document = KnowledgeDocument(url, project: project) else {
                message = "対象外または読み取れない資料を除きました。"
                continue
            }
            if !documents.contains(where: { $0.root == document.root && $0.path == document.path }) {
                documents.append(document)
            }
        }
    }

    public func begin(_ id: UUID, project: CodexProject?) {
        guard meetingID == nil else { return }
        if projectID != project?.id || documents.contains(where: { project?.roots.contains($0.root) != true }) {
            reset()
        }
        projectID = project?.id
        meetingID = id
        clearResults()
    }

    public func remove(_ id: UUID) {
        documents.removeAll { $0.id == id }
        clearResults()
    }

    public func reset() {
        clearResults()
        query = ""
        documents = []
        meetingID = nil
        projectID = nil
    }

    private func clearResults() {
        work?.cancel()
        work = nil
        busy = false
        hits = []
        source = nil
        message = ""
    }

    public func search() {
        clearResults()
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let meetingID, !documents.isEmpty, !term.isEmpty else { return }
        busy = true
        work = Task { [documents] in
            let result = await Results.find(term, in: documents)
            guard !Task.isCancelled, self.meetingID == meetingID else { return }
            busy = false
            hits = result.hits
            if !result.unreadable.isEmpty {
                message = "読み取り不可・対象外　" + result.unreadable.joined(separator: "、")
            } else if hits.isEmpty {
                message = "該当する箇所はありません。"
            }
        }
    }

    public func open(_ id: UUID) {
        guard !busy, let meetingID, let hit = hits.first(where: { $0.id == id }),
              documents.contains(where: { $0.id == hit.document.id }) else { return }
        busy = true
        work = Task {
            let lines = await Results.source(hit)
            guard !Task.isCancelled, self.meetingID == meetingID else { return }
            busy = false
            if let lines {
                source = (hit, lines)
            } else {
                hits = []
                message = "資料が変更されたか、読み取れません。もう一度検索してください。"
            }
        }
    }

    public func closeSource() { source = nil }
    func waitForWork() async { await work?.value }
}
