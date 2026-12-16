import Foundation

public struct QuestionRow: Identifiable, Codable, Sendable {
    public struct Timing: Codable, Sendable {
        public let stage: SearchStage
        public let milliseconds: Int
    }

    public enum Outcome: Codable, Sendable {
        case success(Answer)
        case failure(SearchFailure)
    }

    public let id: UUID
    public let text: String
    public let transcriptionMS: Int?
    public let judgementMS: Int
    public private(set) var timings: [Timing] = []
    public private(set) var result: Outcome?
    public private(set) var totalMS: Int?
    public private(set) var stage: SearchStage?
    private var stageSince: ContinuousClock.Instant?
    private var detectedAt: ContinuousClock.Instant?

    private enum CodingKeys: CodingKey {
        case id, text, transcriptionMS, judgementMS, timings, result, totalMS
    }

    public init(text: String, detectedAt: ContinuousClock.Instant, transcriptionMS: Int?, judgementMS: Int) {
        id = UUID()
        self.text = text
        self.detectedAt = detectedAt
        self.transcriptionMS = transcriptionMS
        self.judgementMS = judgementMS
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

    fileprivate mutating func restore() throws {
        if result == nil { result = .failure(.stopped) }
        if case .success(let answer) = result, let source = answer.source,
           Citation.publicURL(source.url.absoluteString) == nil { throw SearchFailure.invalid }
    }
}

public func milliseconds(_ duration: Duration) -> Int {
    let parts = duration.components
    return Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
}

public struct MeetingRecord: Identifiable, Codable, Sendable {
    public let id: UUID
    public let started: Date
    public let projectName: String?
    public var questions: [QuestionRow] = []

    public init(projectName: String? = nil) {
        id = UUID()
        started = Date()
        self.projectName = projectName
    }
}

public struct HistoryStore: Sendable {
    private let directory: URL

    public init(directory: URL = URL.applicationSupportDirectory.appending(path: "Meet Docs/History")) {
        self.directory = directory
    }

    private func file(_ id: UUID) -> URL {
        directory.appending(path: id.uuidString + ".json")
    }

    public func save(_ record: MeetingRecord) throws {
        guard !record.questions.isEmpty else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(record).write(to: file(record.id), options: .atomic)
    }

    public func remove(_ id: UUID) throws {
        try FileManager.default.removeItem(at: file(id))
    }

    public func load() throws -> (records: [MeetingRecord], unreadable: Int) {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch CocoaError.fileReadNoSuchFile {
            return ([], 0)
        }
        var records: [MeetingRecord] = []
        var unreadable = 0
        for url in files where url.pathExtension == "json" {
            do {
                var record = try JSONDecoder().decode(MeetingRecord.self, from: Data(contentsOf: url))
                guard url.lastPathComponent == file(record.id).lastPathComponent else { throw SearchFailure.invalid }
                for index in record.questions.indices { try record.questions[index].restore() }
                records.append(record)
            } catch {
                unreadable += 1
            }
        }
        return (records.sorted { $0.started > $1.started }, unreadable)
    }
}
