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
    @ViewState private var settingsRequested = false
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Meet Docs", id: "meeting") {
            MeetingView(meeting: meeting, settingsRequested: $settingsRequested)
                .environment(meeting.answerPins)
                .frame(minWidth: 370, minHeight: 470)
                .onAppear {
                    delegate.meeting = meeting
                    meeting.refreshBrowsers()
                    meeting.loadProjects()
                }
                .onDisappear { meeting.stop() }
        }
        .defaultSize(width: 1160, height: 760)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("設定…") {
                    settingsRequested = true
                    openWindow(id: "meeting")
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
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
                .transition(Motion.arrival)
            }
        }.motion(expanded)
    }

    private func timing(_ label: String, _ time: Int) -> some View {
        GridRow { Text(label); Text("\(time) ms") }
    }
}

struct QuestionSettings: View {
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
    @ViewState private var saved = false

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
            Button(action: save) {
                if saved {
                    Label("保存済み", systemImage: "checkmark").transition(Motion.arrival)
                } else {
                    Text("保存")
                }
            }
                .buttonStyle(.borderedProminent)
                .disabled(savedCredential == nil)
            if savedCredential == nil {
                Text("キーチェーンから認証情報を読み出せませんでした。設定を開き直してください。")
                    .foregroundStyle(.secondary)
            }
            if let result, !saved || result != "保存しました" { Text(result).foregroundStyle(.secondary) }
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
        .motion(provider, Motion.layout)
        .motion(result)
        .motion(saved)
        .onChange(of: result) { _, message in
            if message == nil { saved = false }
        }
        .task(id: saved) {
            guard saved else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { saved = false }
        }
        .frame(maxWidth: 720, maxHeight: .infinity)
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
            saved = true
            result = provider == .openAI && value.isEmpty
                ? "保存しました。会議を開始するには OpenAI API キーを入力してください。"
                : "保存しました"
        } catch {
            saved = false
            result = error.localizedDescription
        }
    }
}
