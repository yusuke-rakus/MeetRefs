import Foundation

public struct Answer: Equatable, Sendable, Codable {
    public struct Source: Equatable, Sendable, Codable {
        public let title: String
        public let url: URL
    }

    public let summary: String
    public let source: Source?

    public init(summary: String, source: Source?) {
        self.summary = summary
        self.source = source
    }

    public var conclusion: String {
        guard let end = summary.firstIndex(of: "。"), !summary.hasPrefix("発言より「") else { return summary }
        return String(summary[...end])
    }

    public var detail: String {
        String(summary.dropFirst(conclusion.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var copyText: String {
        guard let source else { return summary }
        return [summary, source.title, source.url.absoluteString].joined(separator: "\n")
    }
}

public enum SearchFailure: String, Error, Sendable, Codable {
    case stopped, timeout, limit, network, noAnswer, unverified, invalid, unavailable, login

    public var message: String {
        switch self {
        case .stopped: "会議を停止しました"
        case .timeout: "回答が時間切れになりました"
        case .limit: "Codex の利用上限に達しました"
        case .network: "Codex に接続できませんでした"
        case .noAnswer: "回答を生成できませんでした"
        case .unverified: "回答の出典を確認できませんでした"
        case .invalid: "回答を検証できませんでした"
        case .unavailable: "Codex を利用できませんでした"
        case .login: "Codex CLI に ChatGPT でログインしてください"
        }
    }
}

public enum SearchStage: String, CaseIterable, Sendable, Codable {
    case queued, login, searching, web, verify, shared, cached
    public var label: String {
        switch self {
        case .queued: "質問を検出・回答待ち"
        case .login: "ログインを確認中"
        case .searching: "Codex が回答を作成中"
        case .web: "Web で情報を確認中"
        case .verify: "回答を検証中"
        case .shared: "同じ質問の回答を待機中"
        case .cached: "直近の回答を再利用"
        }
    }
}

public enum SearchEvent: Sendable {
    case progress(UUID, SearchStage)
    case finished(UUID, Result<Answer, SearchFailure>)
}

public typealias SearchProvider = @Sendable (
    String, @escaping @Sendable (SearchStage) async -> Void
) async throws -> Answer

public actor MeetingSearch {
    private struct Job {
        let key: String
        let topic: String
        var listeners: [UUID]
    }

    private let provider: SearchProvider
    private let clock = ContinuousClock()
    private let cacheLifetime: Duration
    private let continuation: AsyncStream<SearchEvent>.Continuation
    public nonisolated let events: AsyncStream<SearchEvent>
    private var recent: [String: (Answer, ContinuousClock.Instant)] = [:]
    private var waiting: [String] = []
    private var jobs: [String: Job] = [:]
    private var running: [String: Task<Void, Never>] = [:]
    private var stopped = false

    public init(cacheLifetime: Duration = .seconds(60), provider: @escaping SearchProvider) {
        self.cacheLifetime = cacheLifetime
        self.provider = provider
        (events, continuation) = AsyncStream.makeStream()
    }

    public func submit(_ id: UUID, question: String, topic: String) {
        guard !stopped else { return }
        let key = Self.questionKey(question)
        let now = clock.now
        recent = recent.filter { $0.value.1 >= now }
        if let (answer, _) = recent[key] {
            continuation.yield(.progress(id, .cached))
            continuation.yield(.finished(id, .success(answer)))
        } else if jobs[key] != nil {
            jobs[key]?.listeners.append(id)
            continuation.yield(.progress(id, .shared))
        } else {
            jobs[key] = Job(key: key, topic: topic, listeners: [id])
            waiting.append(key)
            continuation.yield(.progress(id, .queued))
            startWaiting()
        }
    }

    public func stop() async {
        stopped = true
        let active = Array(running.values)
        for job in jobs.values {
            for id in job.listeners { continuation.yield(.finished(id, .failure(.stopped))) }
        }
        waiting.removeAll()
        jobs.removeAll()
        recent.removeAll()
        running.removeAll()
        continuation.finish()
        for task in active { task.cancel() }
        for task in active { await task.value }
    }

    private func startWaiting() {
        while running.count < 2, let key = waiting.first, let job = jobs[key] {
            waiting.removeFirst()
            running[key] = Task {
                let result: Result<Answer, SearchFailure>
                do {
                    let answer = try await withDeadline(.seconds(45)) {
                        try await self.provider(job.topic) { stage in await self.progress(job.key, stage) }
                    }
                    result = .success(answer)
                } catch let failure as SearchFailure {
                    result = .failure(failure)
                } catch is DeadlineExceeded {
                    result = .failure(.timeout)
                } catch is CancellationError {
                    result = .failure(.stopped)
                } catch {
                    result = .failure(.unavailable)
                }
                complete(job.key, result: result)
            }
        }
    }

    private func progress(_ key: String, _ stage: SearchStage) {
        if let id = jobs[key]?.listeners.first { continuation.yield(.progress(id, stage)) }
    }

    private func complete(_ key: String, result: Result<Answer, SearchFailure>) {
        guard let job = jobs.removeValue(forKey: key) else { return }
        running.removeValue(forKey: key)
        if case let .success(answer) = result { recent[key] = (answer, clock.now + cacheLifetime) }
        for id in job.listeners { continuation.yield(.finished(id, result)) }
        startWaiting()
    }

    static func questionKey(_ question: String) -> String {
        let spaced = normalized(question).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return String(spaced.reversed().drop(while: { "?。 ".contains($0) }).reversed())
    }
}

struct DeadlineExceeded: Error {}

func withDeadline<T: Sendable>(
    _ duration: Duration, operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask(operation: operation)
        group.addTask {
            try await Task.sleep(for: duration)
            throw DeadlineExceeded()
        }
        defer { group.cancelAll() }
        guard let result = try await group.next() else { throw CancellationError() }
        return result
    }
}

func normalized(_ text: String) -> String { text.precomposedStringWithCompatibilityMapping }

func matches(_ text: String, _ pattern: String) -> Bool {
    text.range(of: pattern, options: .regularExpression) != nil
}

func validTopic(_ topic: String) -> Bool {
    matches(topic, #"\A(?:[一-龥々ぁ-んァ-ヶーa-zA-Z0-9_-]|(?<=[a-zA-Z0-9]) (?=[a-zA-Z0-9])){2,32}\z"#)
}

func printable(_ text: String) -> Bool {
    text.unicodeScalars.allSatisfy {
        $0.value == 32 || ![.control, .format, .lineSeparator, .paragraphSeparator,
                            .spaceSeparator, .surrogate, .privateUse, .unassigned].contains($0.properties.generalCategory)
    }
}

enum UniqueJSON {
    // Foundation accepts duplicate keys. Validate them before interpreting tool and model output.
    private static let token = try! NSRegularExpression(pattern: #""(?:[^"\\]|\\.)*"|[{}\[\]:]"#)

    static func object(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = String(data: data, encoding: .utf8) else { throw SearchFailure.invalid }
        var containers: [Set<String>?] = []
        var lastString: String?
        for match in token.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { throw SearchFailure.invalid }
            let part = text[range]
            switch part {
            case "{": containers.append(Set()); lastString = nil
            case "[": containers.append(nil); lastString = nil
            case "}", "]": _ = containers.popLast(); lastString = nil
            case ":":
                guard let literal = lastString, let index = containers.indices.last,
                      let key = try JSONSerialization.jsonObject(with: Data(literal.utf8),
                                                                options: .fragmentsAllowed) as? String,
                      containers[index]?.insert(key).inserted == true else { throw SearchFailure.invalid }
                lastString = nil
            default: lastString = String(part)
            }
        }
        return object
    }
}

enum Citation {
    static func publicURL(_ raw: String) -> URL? {
        guard raw.hasPrefix("https://"), raw.utf8.count <= 2048, printable(raw),
              !matches(raw, #"[\s\\]"#),
              let authority = raw.dropFirst(8).split(omittingEmptySubsequences: false,
                                                     whereSeparator: { "/?#".contains($0) }).first,
              authority.count <= 253,
              matches(authority.lowercased(), #"\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\z"#),
              !matches(authority.lowercased(), #"\.(?:localhost|local|internal|lan|home|arpa|invalid|test|onion)\z"#),
              let url = URL(string: raw), url.host()?.lowercased() == authority.lowercased() else { return nil }
        return url
    }

    static func answer(topic: String, raw: Data) throws -> Answer {
        var sources: [String: String] = [:]
        var usedWeb = false
        var searched = false
        var completed = false
        var lastMessage: String?
        for line in raw.split(separator: 10) {
            let event = try UniqueJSON.object(Data(line))
            guard let type = event["type"] as? String,
                  !completed, type != "error", type != "turn.failed" else { throw SearchFailure.invalid }
            if type == "turn.completed" { completed = true }
            guard let item = event["item"] as? [String: Any],
                  let itemType = item["type"] as? String else { continue }
            if itemType == "web_search" { usedWeb = true }
            guard type == "item.completed" else { continue }
            switch itemType {
            case "agent_message": lastMessage = item["text"] as? String
            case "web_search":
                if let action = item["action"] as? [String: Any], action["type"] as? String == "search" { searched = true }
                for result in item["results"] as? [[String: Any]] ?? [] {
                    if (result["error"] == nil || result["error"] is NSNull),
                       let url = result["url"] as? String, publicURL(url) != nil,
                       let title = (result["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !title.isEmpty, printable(title) {
                        sources[url] = title
                    }
                }
                lastMessage = nil
            case "mcp_tool_call", "command_execution", "file_change", "collab_tool_call", "dynamic_tool_call":
                throw SearchFailure.invalid
            default: break
            }
        }
        guard completed, let lastMessage, lastMessage.utf8.count <= 4096 else {
            throw SearchFailure.invalid
        }
        let card = try UniqueJSON.object(Data(lastMessage.utf8))
        guard Set(card.keys) == ["summary", "source", "url"], let summary = card["summary"] as? String,
              let claimedTitle = card["source"] as? String, let rawURL = card["url"] as? String else {
            throw SearchFailure.invalid
        }
        if summary.isEmpty, claimedTitle.isEmpty, rawURL.isEmpty { throw SearchFailure.noAnswer }
        guard (1...100).contains(summary.unicodeScalars.count), printable(summary),
              matches(summary, "[ぁ-んァ-ヶ一-龥]"),
              normalized(summary).range(of: topic, options: [.caseInsensitive, .literal]) != nil,
              !matches(summary, #"未定|未確定|該当なし|不明|確認できません|https?://|[<>\[\]]"#) else {
            throw SearchFailure.invalid
        }
        if !usedWeb, claimedTitle.isEmpty, rawURL.isEmpty {
            return Answer(summary: summary, source: nil)
        }
        guard searched, !claimedTitle.isEmpty, let source = sources[rawURL],
              let url = publicURL(rawURL) else { throw SearchFailure.unverified }
        return Answer(summary: summary, source: .init(title: String(source.prefix(80)), url: url))
    }
}
