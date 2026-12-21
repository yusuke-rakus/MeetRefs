import Foundation
import Observation

public struct ClarificationPoint: Identifiable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case owner = "担当者", deadline = "期限", scope = "対象範囲", criteria = "完了条件"
        case decision = "意思決定", dependency = "前提条件", conflict = "認識の齟齬", risk = "リスク・例外"
    }
    public enum Priority: String, CaseIterable, Codable, Sendable {
        case high = "高", medium = "中", low = "低"
        var rank: Int { switch self { case .high: 0; case .medium: 1; case .low: 2 } }
    }
    public enum State: String, Sendable {
        case open = "未解決", automatic = "自動解決", manual = "手動解決", dismissed = "不要"
    }
    public struct Evidence: Sendable {
        public let turn: Int
        public let quote: String
        public let time: Date
    }

    public let id: Int
    public let meetingID: UUID
    let topic: String
    public let kind: Kind
    public let priority: Priority
    public let question: String
    public let reason: String
    public let evidence: Evidence
    public fileprivate(set) var state: State = .open
    public fileprivate(set) var answer: Evidence?
    fileprivate var revision = 0
}

@MainActor @Observable
public final class Clarifications {
    public typealias Point = ClarificationPoint
    public private(set) var points: [Point] = []
    public private(set) var missing = false
    public private(set) var problem: String?
    public var open: [Point] {
        points.filter { $0.state == .open }.sorted {
            ($0.priority.rank, $0.id) < ($1.priority.rank, $1.id)
        }
    }

    private var context: ContextAssistance?
    private let meetingID: UUID
    private var cursor = 0
    @ObservationIgnored private var worker: Task<Void, Never>?

    init(context: ContextAssistance) {
        self.context = context
        meetingID = context.conversation.meetingID
        cursor = (context.conversation.oldestID.map { $0 - 1 } ?? context.conversation.sequence)
    }

    public convenience init?(context: ContextAssistance, judge: any QuestionSession) {
        guard let provider = judge as? any ClarificationProvider else { return nil }
        self.init(context: context)
        worker = Task { [weak self] in
            var delay = 10
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self else { return }
                guard let batch = nextBatch() else { continue }
                do {
                    guard let data = try await provider.analyze(batch) else { continue }
                    try Task.checkCancellation()
                    try apply(batch, response: data)
                    delay = 10
                } catch {
                    guard !Task.isCancelled else { return }
                    if let api = error as? OpenAIQuestionError, api.stopsMeeting {
                        problem = "確認ポイントの分析を停止しました。OpenAI API のキーとモデルの利用権限を確認してください。"
                        return
                    }
                    if case StudioError.authorization = error {
                        problem = "確認ポイントの分析を停止しました。LM Studio の認証を確認してください。"
                        return
                    }
                    delay = min(60, delay * 2)
                    problem = "確認ポイントの分析に失敗しました。\(delay)秒後に再試行します。"
                }
            }
        }
    }

    func nextBatch() -> ClarificationBatch? {
        guard let context else { return nil }
        context.expire()
        let turns = context.conversation.analysisWindow(cursor: &cursor, missing: &missing)
        guard !turns.isEmpty else { return nil }
        let text = turns.map(\.text).joined()
        let candidates = points.filter { $0.state == .open || $0.state == .automatic }
        func score(_ point: Point) -> Int {
            (text.contains(point.topic) ? 4 : 0) + (point.state == .open ? 1 : 0)
        }
        var budget = 1200
        var known = [Point]()
        for point in candidates.sorted(by: { (score($0), $0.id) > (score($1), $1.id) }) {
            let cost = point.question.utf8.count + point.topic.utf8.count + 100
            if cost > budget { continue }
            budget -= cost
            known.append(point)
        }
        return ClarificationBatch(turns: turns, after: cursor, known: known)
    }

    func apply(_ batch: ClarificationBatch, response: Data) throws {
        guard let context, batch.after == cursor, let last = batch.turns.last,
              batch.turns.allSatisfy({ $0.meetingID == meetingID }) else { return }
        let items = try batch.validate(response)
        context.expire()
        let buffer = context.conversation
        if (buffer.oldestID ?? Int.max) > cursor + 1 { missing = true }
        for item in items {
            guard let turn = buffer.turns.first(where: { $0.id == item.turn }) else { continue }
            let evidence = Point.Evidence(turn: turn.id, quote: item.quote,
                time: Date(timeIntervalSinceNow: -Double(turn.end.duration(to: .now).components.seconds)))
            if item.action == .add {
                if let index = points.firstIndex(where: {
                    $0.kind == item.kind && (key($0.topic) == key(item.topic) || key($0.question) == key(item.question))
                }) {
                    // Some local models describe a withdrawal as a new question.
                    let original = points[index]
                    if original.state == .automatic, item.quote.contains(original.topic),
                       matches(item.quote, #"白紙に戻|撤回し|取り消し|再調整し|未定に戻"#),
                       !matches(item.quote, #"しない|しません|戻さない|[?？]"#),
                       batch.known.contains(where: { $0.id == original.id && $0.revision == original.revision }) {
                        points[index] = Point(id: original.id, meetingID: meetingID, topic: original.topic,
                                              kind: original.kind, priority: item.priority, question: original.question,
                                              reason: item.reason, evidence: evidence, revision: original.revision + 1)
                    }
                    continue
                }
                points.append(Point(id: points.count + 1, meetingID: meetingID, topic: item.topic,
                                    kind: item.kind, priority: item.priority, question: item.question,
                                    reason: item.reason, evidence: evidence))
            } else {
                guard let index = points.firstIndex(where: { $0.id == item.target }),
                      let snapshot = batch.known.first(where: { $0.id == item.target }),
                      snapshot.revision == points[index].revision else { continue }
                if item.action == .resolve {
                    points[index].state = .automatic
                    points[index].answer = evidence
                    points[index].revision += 1
                } else {
                    points[index] = Point(id: snapshot.id, meetingID: meetingID, topic: snapshot.topic,
                                          kind: snapshot.kind, priority: item.priority, question: item.question,
                                          reason: item.reason, evidence: evidence, revision: snapshot.revision + 1)
                }
            }
        }
        cursor = last.id
        problem = nil
    }

    private func key(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
    }

    public func mark(_ id: Int, as state: Point.State) {
        guard state != .automatic, let index = points.firstIndex(where: { $0.id == id }) else { return }
        points[index].state = state
        points[index].answer = nil
        points[index].revision += 1
    }

    public func stop() {
        if let context, cursor < context.conversation.sequence { missing = true }
        worker?.cancel()
        worker = nil
        context = nil
        problem = nil
    }
}
