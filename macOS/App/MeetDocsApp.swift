import AppKit
import MeetDocsCore
import SwiftUI

// Use the property wrapper directly so builds also work with Command Line Tools.
private typealias ViewState<Value> = SwiftUI.State<Value>

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var meeting: Meeting?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let meeting, meeting.busy else { return .terminateNow }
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
                .frame(minWidth: 370, minHeight: 470)
                .onAppear {
                    delegate.meeting = meeting
                    meeting.refreshBrowsers()
                    meeting.loadProjects()
                }
                .onDisappear { meeting.stop() }
        }
        .defaultSize(width: 500, height: 650)
        Settings { StudioSettings() }
    }
}

private struct MeetingView: View {
    @Bindable var meeting: Meeting
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedRow: UUID?

    var body: some View {
        VStack(spacing: 0) {
            controls
                .padding(18)
                .background(.background)
            Divider()
            history
        }
        .toolbar {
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
                        ForEach(meeting.projects) { project in Text(project.name).tag(project.id) }
                    }
                    .labelsHidden()
                    .disabled(meeting.busy || meeting.projects.isEmpty)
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
                case .stopping:
                    Button("停止中") {}.disabled(true)
                case .idle, .stopped:
                    Button(meeting.phase == .idle ? "会議を開始" : "会議を再開") { meeting.start() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(meeting.browserID == nil)
                }
                if meeting.phase == .starting || meeting.phase == .stopping {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                } else if meeting.phase == .running, !meeting.questions.isEmpty {
                    AudioWaveform(meter: meeting.audioMeter, height: 16, barWidth: 2, spacing: 1)
                }
                if meeting.phase != .idle {
                    Text(meeting.status)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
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

    private var history: some View {
        Group {
            if meeting.questions.isEmpty {
                MeetingStandby(phase: meeting.phase, meter: meeting.audioMeter)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if let name = meeting.projectName {
                                Label(name, systemImage: "folder")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            ForEach(meeting.questions) { row in
                                QuestionCard(row: row)
                                    .id(row.id)
                                    .focused($focusedRow, equals: row.id)
                            }
                        }
                        .padding(18)
                    }
                    .onChange(of: meeting.questions.last?.id) { _, latest in
                        guard let latest, focusedRow == nil else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                            scroll.scrollTo(latest, anchor: .bottom)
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

private struct QuestionCard: View {
    let row: QuestionRow
    @ViewState private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(row.text)
                .font(.headline)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            if let result = row.result {
                switch result {
                case let .success(answer):
                    Text(answer.summary).textSelection(.enabled)
                    HStack {
                        Link(destination: answer.url) {
                            Label(answer.source, systemImage: "arrow.up.right")
                        }
                        Spacer()
                        Button(copied ? "コピーしました" : "コピー") {
                            let clipboard = NSPasteboard.general
                            clipboard.clearContents()
                            copied = clipboard.setString(
                                "\(answer.summary)\n\(answer.source)\n\(answer.url.absoluteString)", forType: .string
                            )
                        }
                        .controlSize(.small)
                    }
                case let .failure(reason):
                    Text(reason.message).foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(row.stage?.label ?? "検索待ち")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }

            DisclosureGroup("処理詳細") {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                    if let time = row.transcriptionMS { timing("発話終了から文字起こし", time) }
                    timing("質問判定", row.judgementMS)
                    ForEach(Array(row.timings.enumerated()), id: \.offset) { _, entry in
                        timing(entry.stage.label, entry.milliseconds)
                    }
                    if let time = row.totalMS { timing("合計", time) }
                    GridRow { Text("質問 ID"); Text(row.id.uuidString).textSelection(.enabled) }
                }
                .padding(.top, 5)
                .monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary, lineWidth: 1) }
    }

    private func timing(_ label: String, _ time: Int) -> some View {
        GridRow { Text(label); Text("\(time) ms") }
    }
}

private struct StudioSettings: View {
    @AppStorage("LMStudioModel") private var savedModel = ""
    @ViewState private var model = ""
    @ViewState private var token = ""
    @ViewState private var savedToken = ""
    @ViewState private var modelKeys: [String] = []
    @ViewState private var modelListStatus: String?
    @ViewState private var refreshingModels = false
    @ViewState private var modelListRevision = 0
    @ViewState private var result: String?

    var body: some View {
        Form {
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
            if let modelListStatus {
                Text(modelListStatus).font(.caption).foregroundStyle(.secondary)
            }
            SecureField("API トークン", text: $token)
            Button("保存", action: save).buttonStyle(.borderedProminent)
            if let result { Text(result).foregroundStyle(.secondary) }
            Text("モデルとトークンは次に会議を開始するときに使います。トークンは LM Studio の API 認証を有効にしている場合に入力してください。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .onAppear {
            model = savedModel
            savedToken = StudioToken.read()
            token = savedToken
            result = nil
        }
        .onChange(of: model) { result = nil }
        .onChange(of: token) { result = nil }
        .task(id: modelListRevision) { await loadModels() }
    }

    private func loadModels() async {
        refreshingModels = true
        modelListStatus = "モデル一覧を取得中…"
        defer { refreshingModels = false }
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
        guard token == savedToken || StudioToken.store(token) else {
            result = "キーチェーンのエラーで設定を保存できませんでした。"
            return
        }
        savedToken = token
        savedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        result = "保存しました"
    }
}
