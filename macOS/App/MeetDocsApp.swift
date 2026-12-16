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
    @ViewState private var showingHistory = false
    @FocusState private var focusedRow: UUID?

    var body: some View {
        VStack(spacing: 0) {
            controls
                .padding(18)
                .background(.background)
            Divider()
            history
        }
        .sheet(isPresented: $showingHistory) { HistoryView(meeting: meeting) }
        .toolbar {
            ToolbarItem {
                Button("履歴", systemImage: "clock.arrow.circlepath") { showingHistory = true }
                    .help("質問履歴を開く")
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

private struct HistoryView: View {
    let meeting: Meeting
    @Environment(\.dismiss) private var dismiss
    @ViewState private var records: [MeetingRecord] = []
    @ViewState private var selection: UUID?
    @ViewState private var problem: String?
    @ViewState private var deleting = false

    private var selected: MeetingRecord? {
        if selection == meeting.current.id { return meeting.current }
        return records.first { $0.id == selection }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("質問履歴").font(.headline)
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding()
            if let problem { Text(problem).foregroundStyle(.secondary).padding(.horizontal) }
            if let selected {
                HStack {
                    Picker("会議", selection: $selection) {
                        ForEach(records) { record in
                            Text(record.started.formatted(date: .numeric, time: .standard)
                                 + (record.projectName.map { " ・ " + $0 } ?? ""))
                                .tag(Optional(record.id))
                        }
                    }
                    .labelsHidden()
                    Button("削除", systemImage: "trash", role: .destructive) { deleting = true }
                        .labelStyle(.iconOnly)
                        .disabled(meeting.busy && selected.id == meeting.current.id)
                        .alert("この会議の履歴を削除しますか？", isPresented: $deleting) {
                            Button("キャンセル", role: .cancel) {}
                            Button("削除", role: .destructive) {
                                do {
                                    try meeting.deleteHistory(selected.id)
                                    records.removeAll { $0.id == selected.id }
                                    selection = records.first?.id
                                } catch { problem = "履歴を削除できませんでした。" }
                            }
                        }
                }
                .padding([.horizontal, .bottom])
                Divider()
                ScrollView {
                    LazyVStack(spacing: 22) {
                        ForEach(selected.questions) { QuestionCard(row: $0) }
                    }
                    .padding()
                }
                .id(selected.id)
                .background(.quaternary.opacity(0.20))
            } else {
                ContentUnavailableView("履歴はありません", systemImage: "clock")
            }
        }
        .frame(width: 500, height: 500)
        .task {
            do {
                let store = meeting.history
                let loaded = try await Task.detached { try store.load() }.value
                records = loaded.records
                selection = records.first?.id
                if loaded.unreadable > 0 { problem = "読み込めない履歴が \(loaded.unreadable) 件あります。" }
            } catch { problem = "履歴を読み込めませんでした。" }
        }
    }
}

private struct QuestionCard: View {
    let row: QuestionRow
    @ViewState private var copied = false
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
                response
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

    @ViewBuilder private var response: some View {
        switch row.result {
        case let .success(answer):
            VStack(alignment: .leading, spacing: 8) {
                Text(answer.summary).textSelection(.enabled)
                HStack {
                    if let source = answer.source {
                        Link(destination: source.url) {
                            Label(source.title, systemImage: "arrow.up.right")
                        }
                    } else {
                        Text("Web 検索なし").foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button(copied ? "コピーしました" : "コピー") {
                        let clipboard = NSPasteboard.general
                        clipboard.clearContents()
                        copied = clipboard.setString(answer.copyText, forType: .string)
                    }
                    .fixedSize()
                    .controlSize(.small)
                }
                .font(.caption)
            }
        case let .failure(reason):
            Text(reason.message).foregroundStyle(.secondary)
        case nil:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text(row.stage?.label ?? SearchStage.queued.label)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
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
