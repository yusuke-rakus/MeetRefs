import Foundation
import Testing
@testable import MeetDocsCore

@Test func conclusionKeepsConditionsAndQuotes() {
    let answer = Answer(summary: "30日なら43.2分です。 月の日数により変動します。", source: nil)
    #expect(answer.conclusion == "30日なら43.2分です。")
    #expect(answer.detail == "月の日数により変動します。")
    #expect(answer.copyText == answer.summary)
    for text in ["単文です", "発言より「はい。来週です。」"] {
        let row = Answer(summary: text, source: nil)
        #expect(row.conclusion == text)
        #expect(row.detail.isEmpty)
    }
}

@Test func webStatusRequiresToolEvents() {
    #expect(Codex.webStage(Data(#"{"type":"item.started","item":{"type":"web_search"}}"#.utf8)) == .web)
    #expect(Codex.webStage(Data(#"{"type":"item.completed","item":{"type":"web_search"}}"#.utf8)) == .searching)
    #expect(Codex.webStage(Data(#"{"type":"item.started","item":{"type":"agent_message"}}"#.utf8)) == nil)
}

@Test func onlyFailedLiveAnswersCanRestart() {
    var row = QuestionRow(text: "質問", detectedAt: .now, transcriptionMS: nil, judgementMS: 0)
    let id = row.id
    let pending = row.retry(at: .now)
    #expect(!pending)
    row.finish(.failure(.network), now: .now)
    let failed = row.retry(at: .now)
    #expect(failed)
    #expect(row.id == id && row.stage == .queued && row.totalMS == nil)
    let repeated = row.retry(at: .now)
    #expect(!repeated)
    row.finish(.failure(.stopped), now: .now)
    let stopped = row.retry(at: .now)
    #expect(!stopped)
}

@Test func outputLinesPreserveCommandResult() async throws {
    actor Lines {
        var values = [Data]()
        func append(_ data: Data) { values.append(data) }
    }
    let lines = Lines()
    let long = String(repeating: "あ", count: 8000)
    let input = Data((long + "\n次の行\n").utf8)
    let result = try await runCommand("/bin/cat", [], environment: [:], directory: FileManager.default.temporaryDirectory,
                                      input: input) { await lines.append($0) }
    #expect(result.output == input)
    let values = await lines.values
    #expect(values == [Data(long.utf8), Data("次の行".utf8)])
}
