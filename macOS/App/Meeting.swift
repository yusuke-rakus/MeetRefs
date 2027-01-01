import AppKit
import Foundation
import MeetDocsCore
import Observation
import Speech

@Observable @MainActor
final class AudioMeter {
    private(set) var levels = Array(repeating: Float.zero, count: 13)

    func append(_ level: Float) {
        guard level > 0 || levels.contains(where: { $0 > 0 }) else { return }
        levels.removeFirst()
        levels.append(level)
    }

    func reset() {
        levels = Array(repeating: 0, count: levels.count)
    }
}

@Observable @MainActor
final class Meeting {
    enum Phase { case idle, starting, running, stopping, stopped }
    var browsers: [Browser] = []
    var browserID: pid_t?
    var projects: [CodexProject] = []
    let knowledge = ProjectKnowledge()
    var projectID = "" {
        didSet { if oldValue != projectID && !busy { knowledge.reset() } }
    }
    var selectedProject: CodexProject? { projects.first { $0.id == projectID } }
    private(set) var current = MeetingRecord()
    private(set) var priorItems: [FollowUp] = []
    private(set) var previousCount = 0
    private(set) var resumed = false
    private(set) var historyRevision = 0
    var items: [FollowUp] { priorItems + (followUps?.accepted ?? []) }
    let history: HistoryStore
    let answerPins: AnswerPins
    let glossary = Glossary()
    private(set) var ask: ConversationAsk?
    private(set) var clarifications: Clarifications?
    private(set) var followUps: FollowUps?
    var reviewingFollowUps = false
    var hasPending: Bool { followUps?.pending.isEmpty == false }
    private(set) var context: ContextAssistance?
    @ObservationIgnored private var activeSearch: MeetingSearch?
    private(set) var saveFailed = false
    let preferences = MeetingPreferences()

    init(history: HistoryStore = HistoryStore()) {
        self.history = history
        answerPins = AnswerPins(history: history)
        do { try history.recoverRecordings() }
        catch { problem = "中断した記録を確認できませんでした。" }
    }

    private func saveHistory(at index: Int) {
        do {
            // Retry only this run's rows. Older answers must never be rewritten.
            if saveFailed {
                try history.save(current, positions: previousCount..<current.questions.count)
            } else {
                try history.save(current, changedIndex: index)
            }
            saveFailed = false
        } catch {
            saveFailed = true
        }
    }

    func updateAssignment(_ item: FollowUp, owner: String, deadline: String) throws {
        guard phase == .stopped else { throw CocoaError(.fileWriteUnknown) }
        if let index = priorItems.firstIndex(of: item) {
            priorItems[index] = try history.updateAssignment(item, owner: owner, deadline: deadline, for: current.id)
        } else if let followUps {
            try followUps.updateAssignment(item, owner: owner, deadline: deadline, meeting: current, history: history)
        } else {
            throw CocoaError(.fileWriteUnknown)
        }
        historyRevision += 1
    }

    func deleteHistory(_ id: UUID) throws {
        guard id != current.id || (!busy && !hasPending) else { return }
        try history.remove(id)
        generations.removeValue(forKey: id)?.cancel()
        historyRevision += 1
        answerPins.reload()
        if id == current.id {
            clarifications = nil
            followUps = nil
            current = MeetingRecord()
            priorItems = []
            previousCount = 0
            resumed = false
            phase = .idle
            saveFailed = false
        }
    }

    var projectIssue = false
    var phase: Phase = .idle
    var status = ""
    var problem: String?
    var needsScreenPermission = false
    var microphone = false
    var microphoneUnknown = true
    private(set) var microphoneMuted = false
    private(set) var recordingStart: ContinuousClock.Instant?
    private var requests: [UUID: (question: String, topic: String)] = [:]
    private var stopState: RunState = .interrupted
    private var activeRun: Recording?
    @ObservationIgnored private var generations: [UUID: Task<Void,Never>] = [:]
    var microphoneProblem = false
    var loadingProjects = false
    let audioMeter = AudioMeter()

    @ObservationIgnored private let clock = ContinuousClock()
    @ObservationIgnored private var meetingTask: Task<Void, Never>?
    @ObservationIgnored private var microphoneTask: Task<Void, Never>?
    @ObservationIgnored private var projectsTask: Task<Void, Never>?
    @ObservationIgnored private var capture: BrowserCapture?
    @ObservationIgnored private var startedAt: ContinuousClock.Instant?

    var busy: Bool { phase == .starting || phase == .running || phase == .stopping }

    func selectBrowser(_ id: pid_t?) {
        guard let browser = browsers.first(where: { $0.id == id }) else { return }
        browserID = browser.id
        preferences.browserBundleID = browser.bundleID
    }

    func selectProject(_ id: String) {
        projectID = id
        preferences.projectID = id
    }

    func refreshBrowsers() {
        guard !isUITestApp else { return }
        browsers = Browser.running()
        if busy {
            if let browserID, !browsers.contains(where: { $0.id == browserID }) {
                stop(message: "対象のブラウザが終了しました。")
            }
        } else if let preferredBrowser = preferences.browserBundleID,
                  let preferred = browsers.first(where: { $0.bundleID == preferredBrowser }) {
            browserID = preferred.id
        } else if browserID == nil || !browsers.contains(where: { $0.id == browserID }) {
            browserID = browsers.first?.id
        }
    }

    func loadProjects() {
        guard !isUITestApp else { return }
        guard !busy else { return }
        projectsTask?.cancel()
        projectIssue = false
        loadingProjects = true
        projectsTask = Task {
            do {
                let projects = try await Self.codex().projects()
                try Task.checkCancellation()
                if selectedProject?.roots != projects.first(where: { $0.id == projectID })?.roots {
                    knowledge.reset()
                }
                self.projects = projects
                let candidate = projectID.isEmpty ? preferences.projectID : projectID
                projectID = projects.contains { $0.id == candidate } ? candidate : ""
                loadingProjects = false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                projects = []
                projectID = ""
                knowledge.reset()
                projectIssue = true
                loadingProjects = false
            }
        }
    }

    func start(resuming id: UUID? = nil) {
        guard !isUITestApp else { return }
        if hasPending { reviewingFollowUps = true; return }
        guard !busy, !loadingProjects || projectID.isEmpty, let browser = browsers.first(where: { $0.id == browserID }) else { return }
        problem = nil
        needsScreenPermission = false
        let record: MeetingRecord
        let items: [FollowUp]
        do {
            if let id {
                (record, items) = try history.resume(id)
            } else {
                record = MeetingRecord(projectName: selectedProject?.name)
                items = []
            }
        } catch {
            problem = "履歴を読み込めなかったため再開できませんでした。"
            return
        }
        let provider = QuestionProvider.saved
        let judge: any QuestionSession
        do {
            judge = try provider.makeSession()
        } catch {
            knowledge.reset()
            problem = (error as? LocalizedError)?.errorDescription ?? "質問判定を準備できませんでした。"
            return
        }
        if loadingProjects {
            projectsTask?.cancel()
            loadingProjects = false
        }
        stopState = .interrupted
        microphoneUnknown = true
        microphoneMuted = false
        phase = .starting
        microphone = false
        microphoneProblem = false
        audioMeter.reset()
        clarifications = nil
        followUps = nil
        current = record
        priorItems = items
        previousCount = record.questions.count
        resumed = id != nil
        knowledge.begin(current.id, project: selectedProject)
        saveFailed = false
        startedAt = nil
        let useContext = UserDefaults.standard.object(forKey: ContextAssistance.preference) as? Bool ?? true
        let clarify = provider.clarificationsEnabled
        meetingTask = Task { await run(browser: browser, judge: judge, useContext: useContext, clarify: clarify) }
    }

    func end(_ run: Recording) {
        do {
            if let job = try history.finishRecording(run, as: .ended) { generate(job) }
            historyRevision += 1
        } catch { problem = "会議を終了できませんでした。" }
    }

    private func generate(_ job: Generation) {
        let id = job.run.meeting
        generations[id]?.cancel()
        generations[id] = Task {
            defer {
                if !Task.isCancelled {
                    generations[id] = nil
                    historyRevision += 1
                }
            }
            do {
                let codex = try Self.codex()
                let archive = try history.archive(id)
                guard archive.run == job.run else { return }
                let minutes = try await codex.minutes(for: archive)
                try Task.checkCancellation()
                try history.complete(job, minutes: minutes)
            } catch {
                guard !Task.isCancelled else { return }
                let reason = (error as? SearchFailure)?.message ?? "議事録を生成できませんでした。"
                do { try history.complete(job, minutes: nil, failure: reason) }
                catch { problem = "議事録の状態を保存できませんでした。" }
            }
        }
    }

    private func monitor(_ browser: Browser, capture: BrowserCapture, run: Recording) async {
        let observer = MeetMicrophone(pid: browser.id)
        var gap = false
        let start = clock.now
        while !Task.isCancelled && phase == .running {
            let requested = clock.now
            let reading = browser.bundleID.hasPrefix("com.google.Chrome") ? await observer.read() : nil
            guard !Task.isCancelled else { break }
            let state = requested.duration(to: clock.now) < .milliseconds(250) ? reading : nil
            if state != true { capture.confirmMicrophone(false) }
            if state != true && !capture.microphone { microphoneProblem = false }
            microphoneUnknown = state == nil
            microphoneMuted = state == false
            microphone = state == true && capture.microphone
            let unavailable = microphoneUnknown || (state == true && !microphone)
            if unavailable != gap {
                gap = unavailable
                do { try history.microphoneGap(run, missing: gap, at: milliseconds(start.duration(to: clock.now))) }
                catch { stop(message: "マイクの記録状態を保存できませんでした。"); break }
            }
            if microphone { capture.confirmMicrophone(true) }
            if (state == true) != capture.microphone {
                do {
                    let changed = try await capture.setMicrophone(state == true)
                    microphoneProblem = !changed
                } catch { microphoneProblem = true }
            }
            try? await Task.sleep(for: .milliseconds(microphoneProblem ? 1000 : 80))
        }
    }

    func loadSampleMeeting() {
        guard isUITestApp, !busy else { return }
        let search = MeetingSearch { _, progress in
            await progress(.searching)
            return Answer(summary: "約43分12秒です。30日間を基準に計算しています。", source: nil)
        }
        activeSearch = search
        recordingStart = clock.now
        browsers = [Browser(id: 1, name: "Google Chrome", bundleID: "sample")]
        browserID = 1
        current = MeetingRecord(projectName: "サンプル定例")
        var row = QuestionRow(text: "稼働率99.9%なら月に何分停止できますか？", detectedAt: clock.now,
                              transcriptionMS: nil, judgementMS: 0)
        row.finish(.failure(.network), now: clock.now)
        requests[row.id] = (row.text, "稼働率")
        current.questions = [row]
        phase = .running
        meetingTask = Task {
            for await event in search.events { display(event) }
            phase = .stopped
        }
    }

    func stop(message: String? = nil, as state: RunState = .interrupted) {
        guard phase == .starting || phase == .running else { return }
        stopState = state
        phase = .stopping
        clearContext()
        status = "停止中"
        problem = message
        microphoneTask?.cancel()
        capture?.quiesce()
        meetingTask?.cancel()
    }

    func waitForStop() async { await meetingTask?.value }

    private func clearContext() {
        knowledge.reset()
        glossary.end()
        ask?.stop()
        ask = nil
        clarifications?.stop()
        followUps?.stop()
        context?.stop()
        context = nil
        activeSearch = nil
        requests.removeAll()
        recordingStart = nil
    }

    func confirmContext(_ id: UUID, topic: String) {
        guard phase == .running, let search = activeSearch,
              let row = context?.confirm(id, meetingID: current.id, topic: topic) else { return }
        current.questions.append(row)
        saveHistory(at: current.questions.count - 1)
        // The confirmed text includes the subject, so two identical pronouns can't share a cache entry.
        requests[row.id] = (row.text, topic)
        Task { await search.submit(row.id, question: row.text, topic: topic) }
    }

    func retryAction(for row: QuestionRow) -> (() -> Void)? {
        guard phase == .running, case .failure(let reason) = row.result, reason != .stopped,
              let request = requests[row.id], let search = activeSearch else { return nil }
        return { [weak self] in
            guard let self, phase == .running, activeSearch === search,
                  let index = current.questions.firstIndex(where: { $0.id == row.id }),
                  current.questions[index].retry(at: clock.now) else { return }
            Task { await search.submit(row.id, question: request.question, topic: request.topic) }
        }
    }

    private static func codex() throws -> Codex {
        guard let schema = Bundle.main.url(forResource: "answer-schema", withExtension: "json") else {
            throw SearchFailure.unavailable
        }
        return try Codex(schema: schema)
    }

    private func run(browser: Browser, judge: any QuestionSession, useContext: Bool, clarify: Bool) async {
        let (inputs, audio) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(40))
        let (micInputs, micAudio) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(40))
        let (levels, levelUpdates) = AsyncStream<Float>.makeStream(bufferingPolicy: .bufferingNewest(1))
        var analyzers: [SpeechAnalyzer] = []
        var searches: MeetingSearch?
        var speechTasks: [Task<Void,Never>] = []
        var renderTask: Task<Void, Never>?

        do {
            status = "音声取得の権限を確認中"
            try BrowserCapture.requirePermission()
            try Task.checkCancellation()
            status = "Codex のログインを確認中"
            let codex = try Self.codex()
            try await codex.checkLogin()

            let transcriber = try await prepareSpeech()
            try await judge.prepare { [weak self] detail in await self?.setProgress(detail) }

            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let micTranscriber = try await prepareSpeech()
            let micAnalyzer = SpeechAnalyzer(modules: [micTranscriber])
            analyzers = [analyzer, micAnalyzer]
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
            else { throw CaptureProblem.audioFormat }
            try await analyzer.prepareToAnalyze(in: format)
            try await micAnalyzer.prepareToAnalyze(in: format)
            try Task.checkCancellation()

            let search = MeetingSearch(provider: codex.search)
            searches = search
            activeSearch = search
            glossary.begin()
            if useContext {
                let buffer = ContextAssistance(meetingID: current.id, after: priorItems.map(\.turn).max() ?? 0)
                context = buffer
                if clarify { clarifications = Clarifications(context: buffer, judge: judge) }
                followUps = FollowUps(context: buffer, studio: judge as? StudioSession)
                ask = ConversationAsk(context: buffer, studio: judge as? StudioSession)
            }
            renderTask = Task { for await event in search.events { display(event) } }

            typealias SpeechTurn = (String, Int?, ConversationContext.Turn?)
            let (turns, utterances) = AsyncStream<SpeechTurn>.makeStream(bufferingPolicy: .bufferingNewest(3))
            for (mic, transcriber) in [(false, transcriber), (true, micTranscriber)] {
                speechTasks.append(Task {
                    var sequence = 0
                    do {
                        for try await result in transcriber.results where result.isFinal {
                            guard !Task.isCancelled else { return }
                            let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !text.isEmpty else { continue }
                            guard let run = activeRun else { continue }
                            sequence += 1
                            let range = result.range
                            let start = range.start.seconds.isFinite ? max(0, Int(range.start.seconds * 1000)) : 0
                            let finish = range.end.seconds.isFinite ? max(start, Int(range.end.seconds * 1000)) : start
                            do {
                                try history.appendLine(run, mic: mic, sequence: sequence, start: start, end: finish, text: text)
                            } catch {
                                problem = "発言の保存に失敗しました。"
                                stopState = .interrupted
                                stop(message: problem)
                                return
                            }
                            guard phase == .running else { continue }
                            let latency = startedAt.map { milliseconds($0.duration(to: clock.now)) }
                            let ended = result.range.end.seconds
                            let timing = latency.flatMap { duration in
                                ended.isFinite && ended >= 0 && ended < Double(duration) / 1000
                                    ? duration - Int(ended * 1000) : nil
                            }
                            let end = clock.now.advanced(by: .milliseconds(-(timing ?? 0)))
                            let turn = context?.append(text, end: end)
                            glossary.receive(text)
                            utterances.yield((text, timing, turn))
                        }
                    } catch {
                        if !Task.isCancelled { stop(message: "日本語の文字起こしが中断されました。") }
                    }
                })
            }
            try await analyzer.start(inputSequence: inputs)
            try await micAnalyzer.start(inputSequence: micInputs)

            let capture = try await BrowserCapture(
                browser: browser, format: format, input: audio, micInput: micAudio, levels: levelUpdates, started: { [weak self] in
                    Task { @MainActor in self?.startedAt = .now }
                }, interrupted: { [weak self] error in
                    Task { @MainActor in self?.stop(message: error.errorDescription) }
                }
            )
            self.capture = capture
            try Task.checkCancellation()
            try await capture.start()
            try Task.checkCancellation()
            let run: Recording
            do { run = try history.beginRecording(current) }
            catch {
                problem = "会話履歴を保存できないため記録を開始できません。"
                throw CancellationError()
            }
            activeRun = run
            generations.removeValue(forKey: current.id)?.cancel()
            recordingStart = startedAt ?? clock.now
            phase = .running
            microphoneTask = Task { await monitor(browser, capture: capture, run: run) }
            status = "ブラウザの音声を待機中"

            let meterTask = Task {
                for await level in levels {
                    guard !Task.isCancelled, phase == .running else { return }
                    audioMeter.append(level)
                    if level > 0, status == "ブラウザの音声を待機中" { status = "音声取得中" }
                }
            }
            defer { meterTask.cancel() }

            for await (text, transcriptionMS, turn) in turns {
                try Task.checkCancellation()
                let judging = clock.now
                func offerContext(_ result: ExtractedQuestion?) -> Bool {
                    guard let turn, let context, !Task.isCancelled,
                          let question = ContextReview.dependentQuestion(in: text, judgement: result) else { return false }
                    context.offer(question, for: turn, studio: judge as? StudioSession, transcriptionMS: transcriptionMS,
                                  judgementMS: milliseconds(judging.duration(to: clock.now)))
                    return true
                }
                do {
                    let result = try await judge.question(for: text)
                    try Task.checkCancellation()
                    status = "音声取得中"
                    if !offerContext(result), let question = result {
                        var row = QuestionRow(text: question.cardText, detectedAt: judging, transcriptionMS: transcriptionMS,
                                              judgementMS: milliseconds(judging.duration(to: clock.now)))
                        if case .inferred(_, let evidence) = question {
                            row.finish(.success(Answer(summary: "発言より「\(evidence)」", source: nil)), now: clock.now)
                        }
                        current.questions.append(row)
                        saveHistory(at: current.questions.count - 1)
                        if case .direct(let excerpt, let topic) = question {
                            requests[row.id] = (excerpt, topic)
                            await search.submit(row.id, question: excerpt, topic: topic)
                        }
                    }
                } catch let failure as OpenAIQuestionError {
                    try Task.checkCancellation()
                    if failure.stopsMeeting { throw failure }
                    if failure == .invalidResponse { _ = offerContext(nil) }
                    status = "\(failure.localizedDescription) 音声取得を続けています。"
                } catch {
                    try Task.checkCancellation()
                    _ = offerContext(nil)
                    status = "質問判定に失敗しました。音声取得を続けています。"
                }
            }
        } catch is CancellationError {
            // The user or the capture delegate has already set the stop state.
        } catch {
            if !Task.isCancelled {
                if let captureProblem = error as? CaptureProblem, case .screenPermission = captureProblem {
                    needsScreenPermission = true
                }
                if let search = error as? SearchFailure {
                    problem = search == .unavailable
                        ? "Codex CLI をインストールし、ChatGPT でログインしてください。" : search.message
                } else {
                    problem = (error as? LocalizedError)?.errorDescription
                        ?? "会議を開始できませんでした。ブラウザと質問判定の設定を確認してください。"
                }
            }
        }

        phase = .stopping
        clearContext()
        levelUpdates.finish()
        let currentCapture = capture
        currentCapture?.quiesce()
        let currentMicTask = microphoneTask
        currentMicTask?.cancel()
        audio.finish()
        micAudio.finish()
        let drain = activeRun != nil
        let pending = analyzers
        // The meeting task is cancelled on stop. Drain both recognition streams independently.
        let finalization = Task {
            await withTaskGroup(of: Void.self) { group in
                for analyzer in pending {
                    group.addTask {
                        if drain {
                            do { try await analyzer.finalizeAndFinishThroughEndOfInput(); return }
                            catch { await self.finalizationFailed() }
                        }
                        await analyzer.cancelAndFinishNow()
                    }
                }
            }
        }
        // Release capture, cancel searches, and shut down the question session together.
        await withTaskGroup(of: Void.self) { group in
            group.addTask { [searches] in await searches?.stop() }
            group.addTask { await judge.finish() }
            await currentCapture?.stop()
        }
        await finalization.value
        for task in speechTasks { await task.value }
        if let run = activeRun {
            do {
                if let job = try history.finishRecording(run, as: stopState) { generate(job) }
            } catch { problem = "記録を終了できませんでした。" }
        }
        activeRun = nil
        await renderTask?.value
        await currentMicTask?.value
        capture = nil
        microphoneTask = nil
        microphone = false
        microphoneUnknown = true
        meetingTask = nil
        phase = .stopped
        status = "停止済み"
        historyRevision += 1
        refreshBrowsers()
    }

    private func finalizationFailed() {
        problem = "末尾の発言を確定できませんでした。"
    }

    private func prepareSpeech() async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ja-JP"))
        else { throw CaptureProblem.noJapaneseSpeech }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if let download = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            status = "日本語の音声認識モデルを準備中"
            let displayProgress = Task {
                while !Task.isCancelled {
                    let percent = Int(download.progress.fractionCompleted * 100)
                    setProgress("日本語の音声認識モデルを準備中（\(percent)%）")
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
            defer { displayProgress.cancel() }
            try await download.downloadAndInstall()
        }
        return transcriber
    }

    private func setProgress(_ message: String) { if phase == .starting { status = message } }

    private func display(_ event: SearchEvent) {
        let now = clock.now
        switch event {
        case let .progress(id, stage):
            if let index = current.questions.firstIndex(where: { $0.id == id }) {
                if current.questions[index].stage != stage { current.questions[index].advance(to: stage, now: now) }
            }
        case let .finished(id, result):
            if let index = current.questions.firstIndex(where: { $0.id == id }) {
                if case .success = result { requests.removeValue(forKey: id) }
                current.questions[index].finish(result, now: now)
                saveHistory(at: index)
            }
        }
    }
}
