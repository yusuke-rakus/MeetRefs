import Foundation

public enum OpenAIQuestionError: LocalizedError, Equatable {
    case missingKey, invalidKey, authorization, configuration, rateLimit, connection, unavailable, invalidResponse

    public var errorDescription: String? {
        switch self {
        case .missingKey: "設定で OpenAI API キーを入力してください。"
        case .invalidKey: "設定の OpenAI API キーに空白や無効な文字が含まれています。"
        case .authorization: "OpenAI API の認証に失敗しました。設定の API キーとプロジェクトの権限を確認してください。"
        case .configuration: "OpenAI API が質問判定のリクエストを拒否しました。モデルの利用権限を確認してください。"
        case .rateLimit: "OpenAI API の利用制限に達しました。"
        case .connection: "OpenAI API に接続できませんでした。"
        case .unavailable: "OpenAI API を利用できませんでした。"
        case .invalidResponse: "OpenAI API の質問判定結果を検証できませんでした。"
        }
    }

    public var stopsMeeting: Bool {
        switch self {
        case .missingKey, .invalidKey, .authorization, .configuration: true
        case .rateLimit, .connection, .unavailable, .invalidResponse: false
        }
    }
}

public struct OpenAIQuestionSession: QuestionSession, ClarificationProvider {
    private static let endpoint = URL(string: "https://api.openai.com/v1/chat/completions")!
    private static let model = "gpt-6-luna"
    private let key: String
    private let client: URLSession

    public init(apiKey: String) throws {
        try self.init(apiKey: apiKey, configuration: .ephemeral)
    }

    init(apiKey: String, configuration: URLSessionConfiguration) throws {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw OpenAIQuestionError.missingKey }
        guard key.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else { throw OpenAIQuestionError.invalidKey }
        self.key = key
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 15
        client = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    public func prepare(progress: @Sendable (String) async -> Void) async throws {
        try Task.checkCancellation()
    }

    public func finish() async {
        client.invalidateAndCancel()
    }

    public func question(for text: String) async throws -> ExtractedQuestion? {
        try Task.checkCancellation()
        guard let text = QuestionDecision.utterance(text) else { return nil }
        let body = try QuestionDecision.requestBody(utterance: text, model: Self.model, parameters: [
            "store": false, "reasoning_effort": "none", "max_completion_tokens": 384,
        ])

        let data = try await send(body)
        do {
            return try QuestionDecision.question(in: data, utterance: text)
        } catch {
            throw OpenAIQuestionError.invalidResponse
        }
    }

    func analyze(_ batch: ClarificationBatch) async throws -> Data? {
        try await send(batch.body(model: Self.model, remote: true))
    }

    private func send(_ body: Data) async throws -> Data {
        try Task.checkCancellation()
        var request = URLRequest(url: Self.endpoint, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await client.data(for: request)
        } catch {
            try Task.checkCancellation()
            throw OpenAIQuestionError.connection
        }
        try Task.checkCancellation()

        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 401, 403: throw OpenAIQuestionError.authorization
        case 400, 404: throw OpenAIQuestionError.configuration
        case 429: throw OpenAIQuestionError.rateLimit
        default: throw OpenAIQuestionError.unavailable
        }
        return data
    }
}
