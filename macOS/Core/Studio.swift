import Foundation

public enum StudioError: LocalizedError {
    case missingCLI, command(String), install(String), wrongPort, notReady, authorization

    public var errorDescription: String? {
        switch self {
        case .missingCLI: "LM Studio を開き、CLI の lms をセットアップしてください。"
        case let .command(name): "LM Studio の操作に失敗しました（\(name)）。LM Studio の状態を確認してください。"
        case let .install(model): "LM Studio で \(model) を取得してください。"
        case .wrongPort: "起動中の LM Studio のポートを 1234 に設定してください。"
        case .notReady: "LM Studio のローカルサーバーとモデルを確認してください。"
        case .authorization: "LM Studio の API トークンを設定で確認してください。"
        }
    }
}

public struct StudioConfiguration: Sendable {
    public static let defaultModel = "qwen/qwen3-4b-2507"
    public let model: String
    public let token: String

    public init(model: String, token: String) {
        let env = ProcessInfo.processInfo.environment
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = model.isEmpty ? env["MEET_LM_STUDIO_MODEL"] ?? Self.defaultModel : model
        self.token = token.isEmpty ? env["MEET_LM_STUDIO_TOKEN"] ?? "" : token
    }
}

private struct StudioCLI: Sendable {
    struct Model: Sendable {
        let key: String
        let variants: [String]
        let path: String?
    }

    private let binary: String
    private let paths: ToolPaths

    init() throws {
        let paths = ToolPaths()
        guard let binary = paths.find("lms") else { throw StudioError.missingCLI }
        self.binary = binary
        self.paths = paths
    }

    func installedModels() async throws -> [Model] {
        let data = try await run(["ls", "--llm", "--json"])
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { throw StudioError.notReady }
        return rows.compactMap { row in
            guard let key = row["modelKey"] as? String, !key.isEmpty else { return nil }
            return Model(key: key, variants: row["variants"] as? [String] ?? [], path: row["path"] as? String)
        }
    }

    func run(_ args: [String], timeout: Duration = .seconds(12)) async throws -> Data {
        do {
            let result = try await withDeadline(timeout) { [binary, paths] in
                try await runCommand(binary, args, environment: paths.localEnvironment, directory: paths.home)
            }
            guard result.status == 0 else { throw StudioError.command(args.prefix(2).joined(separator: " ")) }
            return result.output
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw StudioError.command(args.prefix(2).joined(separator: " "))
        }
    }
}

public actor StudioSession: QuestionSession, ClarificationProvider {
    private let configuration: StudioConfiguration
    private let cli: StudioCLI
    private let client: URLSession
    private var ownedDaemon = false
    private var ownedServer = false
    private var ownedModel: String?
    private var identifier: String?

    public init(configuration: StudioConfiguration) throws {
        cli = try StudioCLI()
        self.configuration = configuration
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.httpShouldSetCookies = false
        config.timeoutIntervalForResource = 15
        client = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    public static func installedModelKeys() async throws -> [String] {
        let models = try await StudioCLI().installedModels()
        return Set(models.map(\.key)).sorted()
    }

    public func prepare(progress: @Sendable (String) async -> Void) async throws {
        await progress("LM Studio を確認中")
        let daemon = try object(await cli.run(["daemon", "status", "--json"]))
        if daemon["status"] as? String != "running" {
            _ = try await change(["daemon", "up"])
            ownedDaemon = true
        }

        let server = try object(await cli.run(["server", "status", "--json"]))
        guard let running = server["running"] as? Bool else { throw StudioError.notReady }
        if running, server["port"] as? Int != 1234 { throw StudioError.wrongPort }

        let requested = configuration.model
        var key = try await installedKey(requested)
        if key == nil {
            guard requested == StudioConfiguration.defaultModel else { throw StudioError.install(requested) }
            await progress("LM Studio の質問判定モデルを取得中")
            _ = try await cli.run(["get", requested + "@q4_k_m", "--gguf", "--yes"], timeout: .seconds(3600))
            key = try await installedKey(requested)
        }
        guard let key else { throw StudioError.install(requested) }

        let loaded = try rows(await cli.run(["ps", "--json"]))
        let instance: String
        if let existing = loaded.first(where: { $0["modelKey"] as? String == key }),
           let currentID = existing["identifier"] as? String, !currentID.isEmpty {
            instance = currentID
        } else {
            instance = "meet-docs-question-\(UUID().uuidString.lowercased())"
            await progress("LM Studio の質問判定モデルを読み込み中")
            _ = try await change(["load", key, "--identifier", instance, "--context-length", "4096",
                                  "--parallel", "1", "--yes"], timeout: .seconds(180))
            ownedModel = instance
        }

        if !running {
            _ = try await change(["server", "start", "--bind", "127.0.0.1", "--port", "1234"])
            ownedServer = true
        }
        try Task.checkCancellation()
        let models = try object(await request("/api/v1/models", timeout: 4))
        guard let catalog = models["models"] as? [[String: Any]],
              catalog.contains(where: { model in
                  model["type"] as? String == "llm" &&
                  (model["loaded_instances"] as? [[String: Any]])?.contains(where: {
                      $0["id"] as? String == instance
                  }) == true
              }) else { throw StudioError.notReady }
        identifier = instance
    }

    public func finish() async {
        identifier = nil
        client.invalidateAndCancel()
        if ownedServer {
            _ = try? await change(["server", "stop"], honorCancellation: false)
            ownedServer = false
        }
        if let ownedModel {
            _ = try? await change(["unload", ownedModel], honorCancellation: false)
            self.ownedModel = nil
        }
        if ownedDaemon {
            _ = try? await change(["daemon", "down"], honorCancellation: false)
            ownedDaemon = false
        }
    }

    private func installedKey(_ model: String) async throws -> String? {
        let installed = try await cli.installedModels()
        if let entry = installed.first(where: {
            $0.key == model || $0.variants.contains(model)
        }) { return entry.key }
        return model == StudioConfiguration.defaultModel ? installed.first(where: {
            $0.path?.lowercased().hasSuffix("/qwen3-4b-instruct-2507-q4_k_m.gguf") == true
        })?.key : nil
    }

    private func change(
        _ args: [String], timeout: Duration = .seconds(25), honorCancellation: Bool = true
    ) async throws -> Data {
        if honorCancellation { try Task.checkCancellation() }
        // Let state-changing commands finish so their results can be cleaned up after cancellation.
        return try await Task.detached { [cli] in try await cli.run(args, timeout: timeout) }.value
    }

    private func object(_ data: Data) throws -> [String: Any] {
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw StudioError.notReady
        }
        return result
    }

    private func rows(_ data: Data) throws -> [[String: Any]] {
        guard let result = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw StudioError.notReady
        }
        return result
    }

    private func request(_ route: String, body: Data? = nil, timeout: TimeInterval = 15) async throws -> Data {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:1234" + route)!, timeoutInterval: timeout)
        if !configuration.token.isEmpty {
            request.setValue("Bearer " + configuration.token, forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await client.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw StudioError.notReady }
        if status == 401 || status == 403 { throw StudioError.authorization }
        guard status == 200 else { throw StudioError.notReady }
        return data
    }

    public func resolve(_ review: ContextReview) async throws -> [ContextReview.Candidate] {
        foreground += 1
        extraction?.cancel()
        defer { foreground -= 1 }
        try Task.checkCancellation()
        guard let identifier else { throw StudioError.notReady }
        let body = try review.requestBody(model: identifier)
        let response = try await request("/v1/chat/completions", body: body, timeout: 6)
        return try review.validatedCandidates(in: response)
    }

    private var judging = 0
    private var foreground = 0
    private var extraction: Task<Data, Error>?

    func classify(_ batch: FollowUpBatch) async throws -> Data? {
        try await background { try batch.body(model: $0) }
    }

    func analyze(_ batch: ClarificationBatch) async throws -> Data? {
        try await background { try batch.body(model: $0, remote: false) }
    }

    private func background(_ build: (String) throws -> Data) async throws -> Data? {
        // Each of the two workers can have only one outstanding request.
        while extraction != nil && foreground == 0 {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard foreground == 0, let identifier else { return nil }
        let body = try build(identifier)
        let job = Task {
            try Task.checkCancellation()
            return try await request("/v1/chat/completions", body: body)
        }
        extraction = job
        defer { extraction = nil }
        return try await withTaskCancellationHandler {
            do { return try await job.value }
            catch where job.isCancelled { return nil }
        } onCancel: { job.cancel() }
    }


    func answer(_ batch: AskBatch) async throws -> Data {
        foreground += 1
        extraction?.cancel()
        defer { foreground -= 1 }
        guard let identifier else { throw StudioError.notReady }
        while judging > 0 { try await Task.sleep(for: .milliseconds(150)) }
        try Task.checkCancellation()
        return try await request("/v1/chat/completions", body: batch.body(model: identifier))
    }

    public func question(for text: String) async throws -> ExtractedQuestion? {
        foreground += 1
        extraction?.cancel()
        defer { foreground -= 1 }
        guard let text = QuestionDecision.utterance(text) else { return nil }
        guard let identifier else { throw StudioError.notReady }
        judging += 1
        defer { judging -= 1 }
        let body = try QuestionDecision.requestBody(utterance: text, model: identifier,
                                                    parameters: ["temperature": 0, "max_tokens": 384])
        let response = try await request("/v1/chat/completions", body: body)
        return try QuestionDecision.question(in: response, utterance: text)
    }
}
