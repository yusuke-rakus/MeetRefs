import Foundation
import Observation

public struct GlossaryTerm: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public var name: String
    public var fullName: String
    public var aliases: [String]
    public var meaning: String

    public init(_ name: String, _ fullName: String, _ meaning: String, aliases: [String] = [],
                id: String = UUID().uuidString) {
        self.id = id
        self.name = name
        self.fullName = fullName
        self.meaning = meaning
        self.aliases = aliases
    }

    public var personal: Bool { !id.hasPrefix("builtin.") }
    public var spellings: [String] { ([name, fullName] + aliases).filter { !$0.isEmpty } }

    private static func builtin(_ name: String, _ fullName: String, _ meaning: String,
                                aliases: [String] = []) -> GlossaryTerm {
        GlossaryTerm(name, fullName, meaning, aliases: aliases, id: "builtin." + name)
    }

    static let builtins: [GlossaryTerm] = [
        builtin("CQRS", "Command Query Responsibility Segregation", "データを更新する処理と読み取る処理を分け、それぞれに適した設計を使う手法。", aliases: ["シーキューアールエス"]),
        builtin("Event Sourcing", "", "注文や取り消しなどの出来事を順に記録し、そこから現在の状態を再現する設計手法。", aliases: ["イベントソーシング", "イベント ソーシング"]),
        builtin("API", "Application Programming Interface", "アプリ同士で処理を依頼したりデータを受け渡したりするための取り決め。", aliases: ["エーピーアイ"]),
        builtin("REST API", "Representational State Transfer API", "情報をリソースとして扱い、HTTP の GET や POST などで操作する API。", aliases: ["RESTful API"]),
        builtin("SDK", "Software Development Kit", "特定の環境やサービス向けに開発するためのツールやライブラリのセット。"),
        builtin("SQL", "Structured Query Language", "関係データベースの表を検索・更新するための言語。"),
        builtin("DB", "Database", "情報を整理し、必要に応じて検索・更新できるようにしたもの。", aliases: ["データベース"]),
        builtin("OAuth", "Open Authorization", "利用者が別のアプリにアクセス範囲を指定して権限を委ねる仕組み。", aliases: ["OAuth2", "OAuth 2.0"]),
        builtin("OIDC", "OpenID Connect", "OAuth 2.0 を使って、ログインした利用者の身元をアプリが確認するための規格。"),
        builtin("SSO", "Single Sign-On", "一度のログインで複数のサービスを使える仕組み。", aliases: ["シングルサインオン"]),
        builtin("CI/CD", "Continuous Integration / Continuous Delivery", "変更を頻繁に統合してテストし、リリースできる状態を維持する開発手法。", aliases: ["CI CD"]),
        builtin("SLA", "Service Level Agreement", "稼働率や応答時間など、サービス提供者と利用者が合意した品質条件。"),
        builtin("SLO", "Service Level Objective", "サービス品質についてチームが目指す具体的な数値目標。"),
        builtin("LLM", "Large Language Model", "大量の文章などから言葉の関係を学習し、文章生成や要約に使うモデル。", aliases: ["大規模言語モデル"]),
        builtin("RAG", "Retrieval-Augmented Generation", "質問に関係する文書を検索し、その内容を使って回答を生成する手法。", aliases: ["検索拡張生成"]),
        builtin("KPI", "Key Performance Indicator", "目標に向けた進み具合を測る重要な指標。", aliases: ["重要業績評価指標"]),
        builtin("OKR", "Objectives and Key Results", "達成したい目標と、その達成度を測る主な成果を組み合わせた目標管理の方法。"),
        builtin("ROI", "Return on Investment", "投資額に対してどれだけ利益を得たかを示す割合。", aliases: ["投資利益率"]),
        builtin("MVP", "Minimum Viable Product", "顧客に提供する価値を検証するために、必要最小限の機能を備えた製品。"),
        builtin("PoC", "Proof of Concept", "本格導入の前に、技術やアイデアが実現できるかを小規模に試すこと。", aliases: ["概念実証"])
    ]
}

struct TermMatcher: Sendable {
    private let entries: [(String, [String])]

    init(_ terms: [GlossaryTerm]) {
        entries = terms.map { ($0.id, $0.spellings.map(Self.fold).filter { !$0.isEmpty }) }
    }

    static func fold(_ value: String) -> String {
        normalized(value).lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func isWord(_ c: Character) -> Bool {
        c.isASCII && (c.isLetter || c.isNumber || c == "_")
    }

    func find(_ text: String) -> [String] {
        let input = Self.fold(text)
        var hits: [(range: Range<String.Index>, rank: Int, length: Int)] = []
        for (rank, entry) in entries.enumerated() {
            if Task.isCancelled { return [] }
            for word in entry.1 {
                var start = input.startIndex
                while let range = input.range(of: word, options: .literal, range: start..<input.endIndex) {
                    start = range.upperBound
                    if range.lowerBound > input.startIndex, isWord(input[range.lowerBound]),
                       isWord(input[input.index(before: range.lowerBound)]) { continue }
                    if start < input.endIndex, isWord(input[input.index(before: start)]), isWord(input[start]) { continue }
                    hits.append((range, rank, word.count))
                }
            }
        }
        // Equal ranges may represent distinct meanings. Retain each in dictionary priority order.
        hits.sort {
            if $0.range.lowerBound != $1.range.lowerBound { return $0.range.lowerBound < $1.range.lowerBound }
            if $0.length != $1.length { return $0.length > $1.length }
            return $0.rank < $1.rank
        }
        var last: Range<String.Index>?
        var seen = Set<String>()
        return hits.compactMap { hit in
            if let last, hit.range != last && hit.range.overlaps(last) { return nil }
            last = hit.range
            let id = entries[hit.rank].0
            return seen.insert(id).inserted ? id : nil
        }
    }
}

@Observable @MainActor
public final class Glossary {
    private struct Preferences: Codable {
        var enabled = true
        var personal: [GlossaryTerm] = []
        var hidden = Set<String>()
    }

    private static let key = "MeetingGlossary"
    private let defaults: UserDefaults
    private var preferences: Preferences
    private var detected: [String] = []
    private var muted = Set<String>()
    @ObservationIgnored private var matcher: TermMatcher
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var input: AsyncStream<String>.Continuation?
    public private(set) var active = false

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Preferences.self, from: $0) }
            ?? Preferences()
        preferences = saved
        matcher = TermMatcher(saved.personal + GlossaryTerm.builtins)
    }

    public var terms: [GlossaryTerm] { preferences.personal + GlossaryTerm.builtins }
    public var enabled: Bool {
        get { preferences.enabled }
        set {
            preferences.enabled = newValue
            persist()
            if active { resetWorker() }
        }
    }
    public var recent: [GlossaryTerm] {
        let all = terms
        return detected.compactMap { id in
            guard !muted.contains(id), !preferences.hidden.contains(id) else { return nil }
            return all.first { $0.id == id }
        }
    }

    public func hidden(_ id: String) -> Bool { preferences.hidden.contains(id) }
    public func mutedForMeeting(_ id: String) -> Bool { muted.contains(id) }

    public func setHidden(_ id: String, permanently: Bool) {
        if permanently { preferences.hidden.insert(id); persist() }
        else { muted.insert(id) }
    }

    public func restore(_ id: String) {
        muted.remove(id)
        preferences.hidden.remove(id)
        persist()
    }

    public func save(_ term: GlossaryTerm) {
        guard term.personal, !term.name.isEmpty, !term.meaning.isEmpty else { return }
        preferences.personal.removeAll { $0.id == term.id }
        preferences.personal.insert(term, at: 0)
        rebuild()
    }

    public func delete(_ id: String) {
        guard preferences.personal.contains(where: { $0.id == id }) else { return }
        preferences.personal.removeAll { $0.id == id }
        preferences.hidden.remove(id)
        muted.remove(id)
        detected.removeAll { $0 == id }
        rebuild()
    }

    private func rebuild() {
        persist()
        matcher = TermMatcher(terms)
        if active { resetWorker() }
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Self.key)
    }

    public func begin() {
        end()
        active = true
        resetWorker()
    }

    public func end() {
        active = false
        resetWorker()
        muted.removeAll()
        detected.removeAll()
    }

    public func receive(_ text: String) { input?.yield(text) }

    private func resetWorker() {
        input?.finish()
        worker?.cancel()
        input = nil
        worker = nil
        guard active, enabled else { return }
        let (stream, sender) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(8))
        input = sender
        worker = Task { [weak self, matcher] in
            for await text in stream {
                guard !Task.isCancelled else { return }
                let ids = await Self.match(text, with: matcher)
                guard !Task.isCancelled, let self else { return }
                for id in ids.reversed() where !detected.contains(id) { detected.insert(id, at: 0) }
            }
        }
    }

    @concurrent private static func match(_ text: String, with matcher: TermMatcher) async -> [String] {
        matcher.find(text)
    }
}
