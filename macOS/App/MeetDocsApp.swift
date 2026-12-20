import AppKit
import MeetDocsCore
import SwiftUI

// Use the property wrapper directly so builds also work with Command Line Tools.
private typealias ViewState<Value> = SwiftUI.State<Value>

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var meeting: Meeting?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let meeting else { return .terminateNow }
        if meeting.hasPending {
            meeting.stop()
            let alert = NSAlert()
            alert.messageText = "未確認の決定・宿題があります"
            alert.addButton(withTitle: "確認する")
            alert.addButton(withTitle: "破棄して終了")
            if alert.runModal() == .alertFirstButtonReturn {
                NSApp.windows.first { $0.title == "Meet Docs" }?.makeKeyAndOrderFront(nil)
                meeting.reviewingFollowUps = true
                return .terminateCancel
            }
            meeting.followUps?.discard()
        }
        guard meeting.busy else { return .terminateNow }
        meeting.stop()
        Task {
            await meeting.waitForStop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct MeetDocsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ViewState private var meeting = Meeting()

    var body: some Scene {
        Window("Meet Docs", id: "meeting") {
            MeetingView(meeting: meeting)
                .environment(meeting.answerPins)
                .frame(minWidth: 370, minHeight: 470)
                .onAppear {
                    delegate.meeting = meeting
                    meeting.refreshBrowsers()
                    meeting.loadProjects()
                }
                .onDisappear { meeting.stop() }
        }
        .defaultSize(width: 500, height: 650)
        Settings { QuestionSettings() }
    }
}

private struct MeetingView: View {
    @Bindable var meeting: Meeting
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var panel = AnswerPanel()
    @ViewState private var showingHistory = false
    @ViewState private var showingTerms = false
    @FocusState private var focusedRow: UUID?

    var body: some View {
        VStack(spacing: 0) {
            controls
                .padding(18)
                .background(.background)
            Divider()
            if meeting.glossary.active && meeting.glossary.enabled {
                GlossaryStrip(glossary: meeting.glossary)
            }
            if let list = meeting.followUps {
                Button {
                    meeting.reviewingFollowUps = true
                } label: {
                    HStack {
                        Label("決定・宿題", systemImage: "checklist")
                        Spacer()
                        if list.missing || list.failed { Image(systemName: "exclamationmark.triangle") }
                        Text("未確認 \(list.pending.count)件")
                        Image(systemName: "chevron.right")
                    }.padding(.horizontal, 18).padding(.vertical, 8).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Divider()
            }
            if let list = meeting.clarifications {
                ClarificationStrip(list: list, compact: false)
                    .padding(.horizontal, 18).padding(.vertical, 8)
                Divider()
            }
            if let context = meeting.context {
                ContextReviewButton(meeting: meeting, context: context)
            }
            history
        }
        .answerPanel(panel, meeting: meeting)
        .sheet(isPresented: $meeting.reviewingFollowUps) {
            if let list = meeting.followUps { FollowUpReview(meeting: meeting, list: list) }
        }
        .sheet(isPresented: $showingHistory) { HistoryView(meeting: meeting) }
        .sheet(isPresented: $showingTerms) { GlossaryLibrary(glossary: meeting.glossary) }
        .toolbar {
            ToolbarItem {
                Button("用語", systemImage: "book") { showingTerms = true }
                    .help("会議の用語と個人辞書を開く")
            }
            ToolbarItem { AnswerPanelButton(panel: panel, meeting: meeting) }
            ToolbarItem {
                Button("履歴", systemImage: "clock.arrow.circlepath") { showingHistory = true }
                    .help("会議履歴を開く")
            }
            ToolbarItem(placement: .primaryAction) {
                SettingsLink {
                    Label("設定", systemImage: "gearshape")
                }
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            meeting.refreshBrowsers()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            meeting.refreshBrowsers()
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 11) {
            LabeledContent("ブラウザ") {
                Picker("ブラウザ", selection: $meeting.browserID) {
                    if meeting.browsers.isEmpty { Text("ブラウザを開いてください").tag(nil as pid_t?) }
                    ForEach(meeting.browsers) { browser in
                        Text(browser.name).tag(browser.id as pid_t?)
                    }
                }
                .labelsHidden()
                .disabled(meeting.busy || meeting.browsers.isEmpty)
            }

            LabeledContent("プロジェクト") {
                HStack(spacing: 8) {
                    Picker("プロジェクト", selection: $meeting.projectID) {
                        Text("指定なし").tag("")
                        ForEach(meeting.projects) { project in
                            let duplicate = meeting.projects.contains { $0.name == project.name && $0.id != project.id }
                            Text(duplicate ? "\(project.name)（\(project.id)）" : project.name).tag(project.id)
                        }
                    }
                    .labelsHidden()
                    .disabled(meeting.busy || meeting.loadingProjects || meeting.projects.isEmpty)
                    if meeting.loadingProjects {
                        ProgressView().controlSize(.small).accessibilityLabel("プロジェクトを取得中")
                    } else {
                        Button { meeting.loadProjects() } label: {
                            Label("プロジェクトを再取得", systemImage: "arrow.clockwise")
                                .labelStyle(.iconOnly)
                        }
                        .disabled(meeting.busy)
                    }
                }
            }
            KnowledgeControls(meeting: meeting)
            if meeting.projectIssue {
                Text("Codex のプロジェクトを取得できませんでした。プロジェクトの指定なしで開始できます。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Text("選んだブラウザの再生音を取得します。別のタブの音も含まれます。Meet を退出するときは停止してください。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .firstTextBaseline) {
                Toggle("マイク", isOn: Binding(get: { meeting.microphone }, set: { meeting.setMicrophone($0) }))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(meeting.phase != .running || meeting.microphoneBusy)
                Text("Meet のミュートとは独立")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if meeting.microphoneProblem {
                Button("マイクのアクセス権を確認") {
                    openSystemSettings("Privacy_Microphone")
                }
                .buttonStyle(.link)
                .font(.caption)
            }

            HStack(spacing: 10) {
                switch meeting.phase {
                case .starting, .running:
                    Button(meeting.phase == .starting ? "キャンセル" : "停止") { meeting.stop() }
                        .buttonStyle(.bordered)
                        .keyboardShortcut(.cancelAction)
                    if meeting.phase == .running, let ask = meeting.ask { AskButton(ask: ask) }
                case .stopping:
                    Button("停止中") {}.disabled(true)
                case .idle, .stopped:
                    Button(meeting.phase == .idle ? "会議を開始" : "会議を再開") { meeting.start() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(meeting.browserID == nil || (meeting.loadingProjects && !meeting.projectID.isEmpty))
                }
                if meeting.phase == .starting || meeting.phase == .stopping {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                } else if meeting.phase == .running, !meeting.current.questions.isEmpty {
                    AudioWaveform(meter: meeting.audioMeter, height: 16, barWidth: 2, spacing: 1)
                }
                if meeting.phase != .idle {
                    Text(meeting.status)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if meeting.saveFailed {
                Text("履歴を保存できませんでした。再開や終了の前に必要な回答をコピーしてください。")
                    .font(.caption)
            }
            if let problem = meeting.problem {
                Label(problem, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.primary)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if meeting.needsScreenPermission {
                    Button("画面とシステムオーディオ収録を開く") { openSystemSettings("Privacy_ScreenCapture") }
                        .buttonStyle(.link)
                }
            }
        }
    }

    private struct ScrollTarget: Equatable {
        let id: UUID
        let finished: Bool
    }

    private var history: some View {
        Group {
            if meeting.current.questions.isEmpty {
                MeetingStandby(phase: meeting.phase, meter: meeting.audioMeter)
            } else {
                ScrollViewReader { scroll in
                    let latest = meeting.current.questions.last
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            if let name = meeting.current.projectName {
                                Label(name, systemImage: "folder")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            ForEach(meeting.current.questions) { row in
                                QuestionCard(row: row)
                                    .id(row.id)
                                    .focused($focusedRow, equals: row.id)
                            }
                        }
                        .padding(18)
                    }
                    .onChange(of: latest.map { ScrollTarget(id: $0.id, finished: $0.result != nil) }) { _, target in
                        guard let target, focusedRow == nil else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                            scroll.scrollTo(target.id, anchor: .bottom)
                        }
                    }
                }
            }
        }
        .background(.quaternary.opacity(0.20))
    }

    private func openSystemSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { openURL(url) }
    }
}

struct QuestionCard: View {
    let row: QuestionRow
    @ViewState private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .trailing, spacing: 4) {
                Text("質問").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Text(row.text)
                    .textSelection(.enabled)
                    .padding(12)
                    .background(Color.accentColor.opacity(0.14), in: .rect(cornerRadius: 14))
            }
            .padding(.leading, 32)
            .frame(maxWidth: .infinity, alignment: .trailing)

            VStack(alignment: .leading, spacing: 6) {
                Text("回答").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                AnswerContent(row: row)
                    .padding(12)
                    .background(.background, in: .rect(cornerRadius: 14))
                Button { expanded.toggle() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right")
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                        Text("処理詳細")
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? "展開中" : "折りたたみ中")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.trailing, 32)

            if expanded {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                    if let time = row.transcriptionMS { timing("発話終了から文字起こし", time) }
                    timing("質問判定", row.judgementMS)
                    ForEach(Array(row.timings.enumerated()), id: \.offset) { _, entry in
                        timing(entry.stage.label, entry.milliseconds)
                    }
                    if let time = row.totalMS { timing("合計", time) }
                    GridRow { Text("質問 ID"); Text(row.id.uuidString).textSelection(.enabled) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
        }
    }

    private func timing(_ label: String, _ time: Int) -> some View {
        GridRow { Text(label); Text("\(time) ms") }
    }
}

private struct QuestionSettings: View {
    @AppStorage(ContextAssistance.preference) private var contextEnabled = true
    @ViewState private var clarify = false
    @ViewState private var provider = QuestionProvider.saved
    @ViewState private var model = ""
    @ViewState private var credential = ""
    @ViewState private var savedCredential: String?
    @ViewState private var modelKeys: [String] = []
    @ViewState private var modelListStatus: String?
    @ViewState private var refreshingModels = false
    @ViewState private var modelListRevision = 0
    @ViewState private var result: String?

    var body: some View {
        Form {
            Picker("質問判定", selection: Binding(get: { provider }, set: select)) {
                Text("LM Studio").tag(QuestionProvider.lmStudio)
                Text("OpenAI API").tag(QuestionProvider.openAI)
            }
            .pickerStyle(.segmented)

            if provider == .lmStudio {
                studioFields
            } else {
                SecureField("OpenAI API キー", text: $credential)
                Text("質問判定のため、文字起こしした発話を OpenAI に送信します。API の利用には料金がかかります。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Toggle("確認ポイントを自動提案する", isOn: $clarify)
                .disabled(!contextEnabled)
            if !contextEnabled {
                Text("利用するには下の「直前の発言から質問の対象を補う」をオンにしてください。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(provider == .openAI
                 ? "オンにすると直近の発言と確認事項の要約を OpenAI API に追加送信し、追加の利用料金がかかります。"
                 : "Mac 内で会話を分析し、会議中に確認したい質問を提案します。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("保存", action: save)
                .buttonStyle(.borderedProminent)
                .disabled(savedCredential == nil)
            if savedCredential == nil {
                Text("キーチェーンから認証情報を読み出せませんでした。設定を開き直してください。")
                    .foregroundStyle(.secondary)
            }
            if let result { Text(result).foregroundStyle(.secondary) }
            Text("保存した設定は次の会議から使います。")
                .font(.caption).foregroundStyle(.secondary)
            Section {
                Toggle("直前の発言から質問の対象を補う・会話に質問・決定と宿題", isOn: $contextEnabled)
                Text("次の会議から、直近5分の発言を一時的に保持します。LM Studio では補完候補と決定・宿題を自動抽出し、OpenAI API では手動で選びます。会話への自由質問は LM Studio で回答し、それ以外では発言を検索します。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            AnswerPanelSettings()
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 620)
        .onAppear { select(QuestionProvider.saved) }
        .onChange(of: clarify) { result = nil }
        .onChange(of: model) { result = nil }
        .onChange(of: credential) { result = nil }
    }

    private var studioFields: some View {
        Group {
            LabeledContent("LM Studio モデル") {
                HStack {
                    TextField("モデルキー", text: $model, prompt: Text(StudioConfiguration.defaultModel))
                        .labelsHidden()
                    Menu("モデルを選択") {
                        Button("自動") { model = "" }
                        ForEach(modelKeys, id: \.self) { key in
                            Button(key) { model = key }
                        }
                        Divider()
                        Button("モデル一覧を更新") { modelListRevision += 1 }
                            .disabled(refreshingModels)
                    }
                    .fixedSize()
                }
            }
            .task(id: modelListRevision) { await loadModels() }
            if let modelListStatus {
                Text(modelListStatus).font(.caption).foregroundStyle(.secondary)
            }
            SecureField("API トークン", text: $credential)
            Text("トークンは LM Studio の API 認証を有効にしている場合に入力してください。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func select(_ provider: QuestionProvider) {
        self.provider = provider
        clarify = provider.clarificationsEnabled
        model = QuestionProvider.studioModel
        savedCredential = try? provider.readCredential()
        credential = savedCredential ?? ""
        result = nil
    }

    private func loadModels() async {
        refreshingModels = true
        modelListStatus = "モデル一覧を取得中…"
        defer { if !Task.isCancelled { refreshingModels = false } }
        do {
            let keys = try await StudioSession.installedModelKeys()
            try Task.checkCancellation()
            modelKeys = keys
            modelListStatus = keys.isEmpty ? "LM Studio にダウンロード済みのモデルがありません。" : nil
        } catch {
            guard !Task.isCancelled else { return }
            modelListStatus = "モデル一覧を取得できませんでした。LM Studio と CLI を確認して一覧を更新してください。"
        }
    }

    private func save() {
        guard let savedCredential else { return }
        let value = provider == .openAI ? credential.trimmingCharacters(in: .whitespacesAndNewlines) : credential
        do {
            if value != savedCredential { try provider.storeCredential(value) }
            self.savedCredential = value
            UserDefaults.standard.set(clarify, forKey: provider.clarificationKey)
            provider.saveSelection(studioModel: model)
            result = provider == .openAI && value.isEmpty
                ? "保存しました。会議を開始するには OpenAI API キーを入力してください。"
                : "保存しました"
        } catch {
            result = error.localizedDescription
        }
    }
}
