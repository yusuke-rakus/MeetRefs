import AVFoundation
import Foundation
import Testing
@testable import MeetDocsCore

@Test func audioMeterTracksInputVolume() {
    #expect([Float]().withUnsafeBufferPointer(audioMeterLevel) == 0)
    #expect([Float(0), 0].withUnsafeBufferPointer(audioMeterLevel) == 0)
    #expect([Float(0.001), -0.001].withUnsafeBufferPointer(audioMeterLevel) == 0)
    let quiet = [Float(0.01), -0.01].withUnsafeBufferPointer(audioMeterLevel)
    let loud = [Float(0.1), -0.1].withUnsafeBufferPointer(audioMeterLevel)
    #expect(0 < quiet && quiet < loud && loud < 1)
    #expect([Float(1), -1].withUnsafeBufferPointer(audioMeterLevel) == 1)
}

@Test func questionDecisionChecksNormalizedSubstringAndTypes() throws {
    let direct = #"{"search":true,"topic":"ＩＳＯ 9001","question":"ISO 9001の規格は何ですか？","evidence":""}"#
    let result = try QuestionDecision.confirmedQuestion(direct, utterance: "それで。ISO 9001の規格は何ですか？次は")
    #expect(result == .direct(text: "ISO 9001の規格は何ですか？", topic: "ISO 9001"))
    let skipped = #"{"search":false,"topic":"","question":"","evidence":""}"#
    #expect(try QuestionDecision.confirmedQuestion(skipped, utterance: "聞こえますか？") == nil)
    for invalid in [
        #"{"search":true,"topic":"別の製品","question":"富士山の標高は？","evidence":""}"#,
        #"{"search":true,"topic":"富士山。","question":"富士山の標高は？","evidence":""}"#,
        #"{"search":1,"topic":"富士山","question":"富士山の標高は？","evidence":""}"#,
        #"{"search":false,"search":true,"topic":"富士山","question":"富士山の標高は？","evidence":""}"#,
        #"{"search":true,"topic":"富士山","question":"富士山はどこ？","evidence":""}"#,
    ] {
        #expect(throws: (any Error).self) {
            try QuestionDecision.confirmedQuestion(invalid, utterance: "富士山の標高は？")
        }
    }
}

@Test func conditionalPlanUsesOnlyTheQuotedAction() throws {
    let speech = "で今回なんですけど、まあの最悪とかそういう縛りではないんで、このナビ設定して一般道を優先にしてで、それで出てきたルートで行こうかなと思います。はいの国道 4号を出したらそれで行こうかなと思いますが。今はこれ有料流先になってますね。もうすぐ乗って直前まで降りない"
    let decision = #"{"search":false,"topic":"","question":"国道4号が表示されたらどうする予定ですか？","evidence":"国道 4号を出したらそれで行こうかなと思います"}"#
    let wholeTurn = #"{"search":true,"topic":"一般道","question":"\#(speech)","evidence":""}"#
    #expect(throws: QuestionDecision.Invalid.self) {
        try QuestionDecision.confirmedQuestion(wholeTurn, utterance: speech)
    }
    let result = try QuestionDecision.confirmedQuestion(decision, utterance: speech)
    #expect(result == .inferred(text: "国道4号が表示されたらどうする予定ですか？",
                                evidence: "国道 4号を出したらそれで行こうかなと思います"))
    #expect(result?.cardText == "【推定】国道4号が表示されたらどうする予定ですか？")
    #expect(throws: QuestionDecision.Invalid.self) {
        try QuestionDecision.confirmedQuestion(decision, utterance: "今はこれ有料流先になってますね。")
    }
}

@Test func citationsUseTheCurrentSearchResultAndRejectUnsafeLinks() throws {
    let confirmed = "https://example.org/mountain"
    let answer = try Citation.answer(topic: "富士山", raw: searchOutput(cited: confirmed, answer: confirmed))
    #expect(answer.source?.title == "検索結果のページ名")
    #expect(answer.source?.url.absoluteString == confirmed)
    #expect(throws: SearchFailure.unverified) {
        try Citation.answer(topic: "富士山", raw: searchOutput(cited: confirmed, answer: "https://example.org/other"))
    }
    for url in ["http://example.org", "https://example.org@localhost/a", "https://127.0.0.1",
                "https://foo.internal", "https://example.org:7000", "https://example.org\\index"] {
        #expect(Citation.publicURL(url) == nil)
    }
}

@Test func failedAndUnfinishedTurnsDoNotShowAnswers() throws {
    let url = "https://example.org/mountain"
    for mode in ["error", "command_execution", "item.started"] {
        #expect(throws: SearchFailure.invalid) {
            try Citation.answer(topic: "富士山", raw: searchOutput(cited: url, answer: url, terminal: mode))
        }
    }
}

private func searchOutput(cited: String, answer: String, terminal: String = "turn.completed") throws -> Data {
    let card = try JSONEncoder().encode(["summary": "富士山の標高は3776メートルです。", "url": answer, "source": "推測したページ名"])
    let events: [[String: Any]] = [
        ["type": "item.completed", "item": ["type": "web_search", "action": ["type": "search"],
                                           "results": [["url": cited, "title": "検索結果のページ名"]]]],
        ["type": "item.completed", "item": ["type": "agent_message", "text": String(decoding: card, as: UTF8.self)]],
        terminal == "command_execution"
            ? ["type": "item.completed", "item": ["type": "command_execution"]]
            : ["type": terminal],
    ]
    return try events.reduce(into: Data()) { data, event in
        data.append(try JSONSerialization.data(withJSONObject: event))
        data.append(10)
    }
}

private let fixtureAnswer = Answer(summary: "確認済み", source: .init(title: "出典", url: URL(string: "https://example.org")!))

@Test func sameQuestionSharesResultAndCachesWhileDifferentQuestionSearches() async throws {
    let calls = InvocationList()
    let search = MeetingSearch { topic, _ in
        await calls.add(topic)
        try await Task.sleep(for: .milliseconds(60))
        return fixtureAnswer
    }
    var events = search.events.makeAsyncIterator()
    let original = UUID(), duplicate = UUID(), cached = UUID(), separate = UUID()
    await search.submit(original, question: "ＩＳＯ 9001 ですか？", topic: "ISO 9001")
    await search.submit(duplicate, question: "ISO 9001 ですか。", topic: "ISO 9001")
    for _ in 0..<4 {
        _ = await events.next()
    }
    await search.submit(cached, question: "ISO 9001 ですか?", topic: "ISO 9001")
    let first = await events.next()
    guard case .progress(cached, .cached) = first else {
        Issue.record("Expected a cache hit for the normalized question")
        await search.stop()
        return
    }
    _ = await events.next()
    await search.submit(separate, question: "ISO 9001 の発行日は？", topic: "ISO 9001")
    _ = await events.next()
    _ = await events.next()
    await search.stop()
    #expect(await calls.topics == ["ISO 9001", "ISO 9001"])
}

@Test func stopCancelsRunningAndWaitingSearches() async {
    let (started, signal) = AsyncStream<String>.makeStream()
    let search = MeetingSearch { topic, _ in
        signal.yield(topic)
        try await Task.sleep(for: .seconds(60))
        return fixtureAnswer
    }
    let first = UUID(), second = UUID(), waiting = UUID()
    await search.submit(first, question: "富士山の標高は？", topic: "富士山")
    await search.submit(second, question: "東京タワーの高さは？", topic: "東京タワー")
    await search.submit(waiting, question: "日本の人口は？", topic: "日本の人口")
    var startedEvents = started.makeAsyncIterator()
    let startedTopics = await [startedEvents.next(), startedEvents.next()]
    #expect(Set(startedTopics.compactMap { $0 }) == ["富士山", "東京タワー"])
    await search.stop()
    signal.finish()
    #expect(await startedEvents.next() == nil)
    var completed = Set<UUID>()
    for await event in search.events {
        if case let .finished(id, .failure(.stopped)) = event { completed.insert(id) }
    }
    #expect(completed == [first, second, waiting])
}

private actor InvocationList {
    var topics: [String] = []
    func add(_ topic: String) { topics.append(topic) }
}

@Test func subprocessDrainsStdoutAndCanReadLoginDiagnostics() async throws {
    let result = try await inTemporaryDirectory { path in
        try await runCommand("/bin/sh", ["-c", "printf 'test\n' >&2; pwd"], environment: [:],
                             directory: path, mergeDiagnostics: true)
    }
    #expect(result.status == 0)
    #expect(String(decoding: result.output, as: UTF8.self).contains("test\n"))
    #expect(String(decoding: result.output, as: UTF8.self).contains("meet-docs-"))
}

@Test func subprocessDeadlineCancelsDescendants() async throws {
    await #expect(throws: DeadlineExceeded.self) {
        try await withDeadline(.milliseconds(100)) {
            try await inTemporaryDirectory { path in
                try await runCommand("/bin/sh", ["-c", "/bin/sleep 60 & wait"], environment: [:], directory: path)
            }
        }
    }
}

@Test func captureAudioIsNormalizedBeforeCreatingSpeechInputs() throws {
    let capturedFormat = try #require(AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1))
    let speechFormat = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                                  channels: 1, interleaved: true))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: capturedFormat, frameCapacity: 2205))
    buffer.frameLength = buffer.frameCapacity
    let samples = try #require(buffer.floatChannelData?[0])
    for frame in 0..<Int(buffer.frameLength) { samples[frame] = 0.25 }

    var converter: AVAudioConverter?
    let converted = try #require(convertPCM(buffer, to: speechFormat, using: &converter))
    #expect(converted.format == speechFormat)
    #expect(converted.frameLength >= 1550 && converted.frameLength <= 1616)
    #expect(converted.int16ChannelData?[0][400] ?? 0 > 0)
}

@Test func directAnswerRequiresNoWebActivityOrClaimedSource() throws {
    func output(_ title: String = "", _ url: String = "", web: Bool = false, summary: String = "光合成は光を使う反応です。") throws -> Data {
        let card = try JSONEncoder().encode(["summary": summary, "source": title, "url": url])
        var events: [[String: Any]] = []
        if web { events.append(["type": "item.completed", "item": ["type": "web_search"]]) }
        events.append(["type": "item.completed", "item": ["type": "agent_message", "text": String(decoding: card, as: UTF8.self)]])
        events.append(["type": "turn.completed"])
        return try events.reduce(into: Data()) { data, event in
            data.append(try JSONSerialization.data(withJSONObject: event))
            data.append(10)
        }
    }
    let direct = try Citation.answer(topic: "光合成", raw: output())
    #expect(direct.source == nil)
    #expect(direct.copyText == direct.summary)
    #expect(fixtureAnswer.copyText == "確認済み\n出典\nhttps://example.org")
    for raw in try [output("推測"), output("", "https://example.org"), output(web: true)] {
        #expect(throws: SearchFailure.unverified) { try Citation.answer(topic: "光合成", raw: raw) }
    }
    #expect(throws: SearchFailure.invalid) { try Citation.answer(topic: "東京", raw: output()) }
    #expect(throws: SearchFailure.noAnswer) { try Citation.answer(topic: "東京", raw: output(summary: "")) }
}

@Test func historyRestoresMeetingsAndUpdatesIndividualQuestions() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = HistoryStore(directory: folder)
    #expect(try store.meetings().isEmpty)
    var first = MeetingRecord(projectName: "例")
    try store.save(first)
    #expect(try store.meetings().isEmpty)
    let start = ContinuousClock.now
    first.questions.append(QuestionRow(text: "質問", detectedAt: start, transcriptionMS: 20, judgementMS: 10))
    try store.save(first)
    first.questions[0].advance(to: .searching, now: start)
    first.questions[0].finish(.success(fixtureAnswer), now: start + .milliseconds(60))
    try store.save(first)
    var second = MeetingRecord()
    second.questions.append(QuestionRow(text: "中断", detectedAt: start, transcriptionMS: nil, judgementMS: 15))
    try store.save(second)
    var failed = QuestionRow(text: "失敗", detectedAt: start, transcriptionMS: nil, judgementMS: 1)
    failed.finish(.failure(.timeout), now: start)
    first.questions.append(failed)
    try store.save(first, changedIndex: 1)
    let reopened = HistoryStore(directory: folder)
    let loaded = try reopened.meetings()
    #expect(loaded.map(\.id) == [second.id, first.id])
    #expect(loaded.last?.projectName == "例")
    let questions = try reopened.questions(for: first.id)
    #expect(questions.map(\.id) == first.questions.map(\.id))
    let interrupted = try reopened.questions(for: second.id)
    let row = try #require(questions.first)
    #expect(row.text == "質問")
    #expect(row.totalMS == 80)
    #expect(row.timings.first?.milliseconds == 60)
    guard case .success(let answer) = row.result, case .failure(.stopped) = interrupted.first?.result,
          case .failure(.timeout) = questions.last?.result
    else { Issue.record("Unexpected restored outcome"); return }
    #expect(answer == fixtureAnswer)
    try store.remove(first.id)
    #expect(try reopened.questions(for: first.id).isEmpty)
    #expect(try store.meetings().map(\.id) == [second.id])
}

@Test @MainActor func sidebarInsertionUsesGapBeforeRemovingSource() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = MeetingPreferences(defaults: defaults)
    let rows: [MeetingPreferences.ProjectRowID] = [.project("A"), .history("B"), .project("C")]
    settings.moveProject(rows[0], toInsertionIndex: 2, in: rows)
    #expect(settings.orderedProjects(rows) == [rows[1], rows[0], rows[2]])
    settings.moveProject(rows[1], toInsertionIndex: 3, in: settings.orderedProjects(rows))
    #expect(settings.orderedProjects(rows) == [rows[0], rows[2], rows[1]])
    settings.moveProject(rows[2], toInsertionIndex: 0, in: settings.orderedProjects(rows))
    let expected = [rows[2], rows[0], rows[1]]
    #expect(settings.orderedProjects(rows) == expected)
    for gap in [1, 2] {
        settings.moveProject(rows[0], toInsertionIndex: gap, in: expected)
        #expect(settings.orderedProjects(rows) == expected)
    }
}

@Test @MainActor func sidebarOrderSurvivesReloadAndMissingProjects() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = MeetingPreferences(defaults: defaults)
    let rows: [MeetingPreferences.ProjectRowID] = [.project("A"), .history("A"), .project("B")]
    #expect(settings.orderedProjects(rows) == rows)
    settings.moveProject(.project("A"), to: .project("B"), in: rows)

    let restored = MeetingPreferences(defaults: defaults)
    #expect(restored.orderedProjects(rows) == [.history("A"), .project("B"), .project("A")])
    let partial = restored.orderedProjects([.project("A"), .history("A"), .project("C")])
    #expect(partial == [.history("A"), .project("A"), .project("C")])
    restored.moveProject(.project("C"), to: .history("A"), in: partial)
    #expect(MeetingPreferences(defaults: defaults).orderedProjects(rows + [.project("C")]) ==
        [.project("C"), .project("B"), .history("A"), .project("A")])
}

@Test @MainActor func meetingPreferencesRestoreSelectionsAndIndependentRows() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = MeetingPreferences(defaults: defaults)
    settings.browserBundleID = "com.example.browser"
    settings.projectID = "A"
    settings.setExpanded(false, for: .project("A"))
    settings.setExpanded(false, for: .history("A"))
    settings.setExpanded(true, for: .project("A"))

    let restored = MeetingPreferences(defaults: defaults)
    #expect(restored.browserBundleID == "com.example.browser")
    #expect(restored.projectID == "A")
    #expect(restored.collapsed == [.history("A")])
    restored.projectID = ""
    restored.setExpanded(true, for: .history("A"))
    let cleared = MeetingPreferences(defaults: defaults)
    #expect(cleared.projectID.isEmpty)
    #expect(cleared.collapsed.isEmpty)
    #expect(cleared.browserBundleID == "com.example.browser")
}
