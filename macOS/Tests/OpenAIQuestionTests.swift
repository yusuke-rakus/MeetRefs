import Foundation
import Testing
@testable import MeetDocsCore

@Test func openAIQuestionRequestSendsOnlyOneUtteranceAndUsesStructuredOutput() async throws {
    let judge = try makeJudge(scenario: "question")
    #expect(try await judge.question(for: "  富士山の標高は？  ") == .direct(text: "富士山の標高は？", topic: "富士山の標高"))
    await judge.finish()

    let noQuestion = try makeJudge(scenario: "statement")
    #expect(try await noQuestion.question(for: "聞こえますか？") == nil)
    await noQuestion.finish()

    let noRequest = try makeJudge(scenario: "unexpected")
    #expect(try await noRequest.question(for: " ") == nil)
    #expect(try await noRequest.question(for: String(repeating: "あ", count: 601)) == nil)
    await noRequest.finish()
}

@Test(arguments: [
    ("401", OpenAIQuestionError.authorization), ("403", .authorization), ("404", .configuration),
    ("429", .rateLimit), ("503", .unavailable), ("offline", .connection),
    ("incomplete", .invalidResponse), ("refusal", .invalidResponse), ("invented", .invalidResponse),
])
func openAIQuestionErrorsAreReportedWithoutUsingErrorBodies(scenario: String, expected: OpenAIQuestionError) async throws {
    let judge = try makeJudge(scenario: scenario)
    await #expect(throws: expected) { try await judge.question(for: "富士山の標高は？") }
    await judge.finish()
}

@Test func openAIQuestionRequiresAKeyAndDistinguishesFatalErrors() throws {
    #expect(throws: OpenAIQuestionError.missingKey) { try OpenAIQuestionSession(apiKey: " \n ") }
    #expect(throws: OpenAIQuestionError.invalidKey) { try OpenAIQuestionSession(apiKey: "test\nkey") }
    #expect(OpenAIQuestionError.authorization.stopsMeeting)
    #expect(!OpenAIQuestionError.rateLimit.stopsMeeting)
    #expect(!OpenAIQuestionError.connection.stopsMeeting)
}

@Test func stoppingAQuestionCancelsTheInFlightOpenAIRequest() async throws {
    let judge = try makeJudge(scenario: "cancel")
    let task = Task { try await judge.question(for: "富士山の標高は？") }
    defer { task.cancel() }
    let started = try await withDeadline(.seconds(5)) {
        var events = OpenAIStub.started.stream.makeAsyncIterator()
        return await events.next() != nil
    }
    try #require(started)
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    await judge.finish()
}

@Test @MainActor func openAIClarificationUsesSeparateContextAndHandlesRateLimit() async throws {
    let context = ContextAssistance(meetingID: UUID())
    defer { context.stop() }
    let list = Clarifications(context: context)
    for n in 1...8 { _ = context.append("発言" + String(n), end: .now) }
    let first = try #require(list.nextBatch())
    let empty = Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"{\"items\":[]}"}}]}"#.utf8)
    try list.apply(first, response: empty)
    let batch = try #require(list.nextBatch())
    let judge = try makeJudge(scenario: "clarify")
    let data = try await judge.analyze(batch)
    try list.apply(batch, response: #require(data))
    #expect(list.nextBatch() == nil)
    await judge.finish()
    let limited = try makeJudge(scenario: "429")
    await #expect(throws: OpenAIQuestionError.rateLimit) { try await limited.analyze(batch) }
    await limited.finish()
}

private func makeJudge(scenario: String) throws -> OpenAIQuestionSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [OpenAIStub.self]
    return try OpenAIQuestionSession(apiKey: "fake-\(scenario)", configuration: configuration)
}

private final class OpenAIStub: URLProtocol, @unchecked Sendable {
    static let started = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            try respond()
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func respond() throws {
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let authorization = try #require(request.value(forHTTPHeaderField: "Authorization"))
        #expect(authorization.hasPrefix("Bearer fake-"))
        let scenario = String(authorization.dropFirst("Bearer fake-".count))
        if scenario == "cancel" {
            Self.started.continuation.yield(())
            return
        }
        if scenario == "offline" { throw URLError(.notConnectedToInternet) }

        let status = Int(scenario) ?? 200
        var body = Data(#"{"error":{"message":"private diagnostics"}}"#.utf8)
        if scenario == "clarify" {
            let data = try request.httpBody ?? streamBody(try #require(request.httpBodyStream))
            let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(payload["store"] as? Bool == false)
            #expect(payload["model"] as? String == "gpt-6-luna")
            let messages = try #require(payload["messages"] as? [[String: String]])
            let input = try #require(messages.last?["content"])
            let object = try #require(JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any])
            #expect(Set(object.keys) == ["turns", "known"])
            let turns = try #require(object["turns"] as? [[String: Any]])
            #expect(turns.compactMap { $0["turn"] as? Int } == Array(2...8))
            body = Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"{\"items\":[]}"}}]}"#.utf8)
        } else if status == 200 {
            let utterance = try checkedUtterance()
            let topic: String
            switch scenario {
            case "statement":
                #expect(utterance == "聞こえますか？")
                topic = ""
            case "invented": topic = "別の山"
            case "question", "incomplete", "refusal":
                #expect(utterance == "富士山の標高は？")
                topic = "富士山の標高"
            default: Issue.record("Unexpected inference request for \(scenario)"); topic = ""
            }
            let decision: [String: Any] = ["search": !topic.isEmpty, "topic": topic,
                                           "question": topic.isEmpty ? "" : utterance, "evidence": ""]
            let encoded = try JSONSerialization.data(withJSONObject: decision)
            let message: [String: Any] = ["content": String(decoding: encoded, as: UTF8.self),
                                          "refusal": scenario == "refusal" ? "refused" as Any : NSNull()]
            let choice: [String: Any] = ["message": message, "finish_reason": scenario == "incomplete" ? "length" : "stop"]
            body = try JSONSerialization.data(withJSONObject: ["choices": [choice]])
        }
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func checkedUtterance() throws -> String {
        let data = try request.httpBody ?? streamBody(try #require(request.httpBodyStream))
        let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(payload["model"] as? String == "gpt-6-luna")
        #expect(payload["store"] as? Bool == false)
        #expect(payload["reasoning_effort"] as? String == "none")
        #expect(payload["max_completion_tokens"] as? Int == 384)
        #expect(payload["stream"] as? Bool == false)
        let format = try #require(payload["response_format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        let schema = try #require(format["json_schema"] as? [String: Any])
        #expect(schema["strict"] as? Bool == true)

        let messages = try #require(payload["messages"] as? [[String: String]])
        #expect(messages.compactMap { $0["role"] } == ["system", "user"])
        let content = try #require(messages.last?["content"])
        let input = try JSONDecoder().decode([String: String].self, from: Data(content.utf8))
        #expect(Set(input.keys) == ["utterance"])
        return try #require(input["utterance"])
    }

    private func streamBody(_ stream: InputStream) throws -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count == 0 { return data }
            if count < 0 { throw URLError(.cannotDecodeContentData) }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
}
