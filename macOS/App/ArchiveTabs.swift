import MeetDocsCore
import SwiftUI

struct ArchiveTabs<Tasks: View>: View {
    let meeting: Meeting
    let record: MeetingRecord
    let question: UUID?
    @ViewBuilder var tasks: () -> Tasks
    @SwiftUI.State private var archive = MeetingArchive()
    @SwiftUI.State private var tab = 0
    @SwiftUI.State private var loaded = false
    @SwiftUI.State private var failed = false
    @SwiftUI.State private var focus: String?
    @SwiftUI.State private var returnItem: Int?

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        VStack(spacing: 12) {
            if let run = archive.run, let state = archive.state, state != .ended {
                HStack {
                    Label(state.label, systemImage: state == .paused ? "pause.circle" :
                          state == .interrupted ? "exclamationmark.triangle" : "record.circle")
                        .font(.headline)
                        .foregroundStyle(state == .recording ? Color.green : MeetingStyle.amber)
                    Spacer()
                    if state != .recording {
                        Button("会議を終了") { meeting.end(run) }
                            .help("保存した文字起こし全文を Codex に送信します")
                    }
                }.padding(.horizontal)
            }
            Picker("会議履歴", selection: $tab) {
                Text("議事録").tag(0)
                Text("文字起こし").tag(1)
                Text("質問と回答").tag(2)
                Text("宿題").tag(3)
            }.pickerStyle(.segmented).labelsHidden().padding(.horizontal)
            if failed { Text("記録を読み込めませんでした。").foregroundStyle(.red) }
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        switch tab {
                        case 0: document
                        case 1: transcript
                        case 2:
                            if record.questions.isEmpty { Text("質問はありません").foregroundStyle(.secondary) }
                            ForEach(record.questions) { row in
                                QuestionCard(row: row)
                                    .padding(6)
                                    .background(
                                        row.id == question ? Color.accentColor.opacity(0.09) : .clear,
                                        in: .rect(cornerRadius: 12)
                                    )
                                    .id(row.id)
                            }
                        default: tasks()
                        }
                    }.frame(maxWidth: 780, alignment: .leading).padding().frame(maxWidth: .infinity)
                }
                .id(tab)
                .task(id: record.questions.count) {
                    await Task.yield()
                    if tab == 1, let focus { scroll.scrollTo(focus, anchor: .center) }
                    if tab == 0, let returnItem { scroll.scrollTo(returnItem, anchor: .center) }
                    if tab == 2, let question { scroll.scrollTo(question, anchor: .center) }
                }
            }
        }
        .task(id: meeting.historyRevision) {
            let store = meeting.history
            let id = record.id
            do {
                let value = try await Task.detached { try store.archive(id) }.value
                guard !Task.isCancelled else { return }
                archive = value
                failed = false
                if !loaded {
                    tab =
                        question != nil
                        ? 2
                        : value.run == nil
                            ? (record.savedFollowUpCount > 0 && record.savedQuestionCount == 0 ? 3 : 2) : 0
                    loaded = true
                }
            } catch { failed = true }
        }
    }

    @ViewBuilder private var gaps: some View {
        ForEach(archive.gaps.indices, id: \.self) { index in
            Label(archive.gaps[index], systemImage: "mic.slash").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var document: some View {
        if archive.job == "running" {
            ProgressView("議事録を生成中…").controlSize(.small)
        } else if archive.job == "failed", let run = archive.run {
            Text(archive.error ?? "生成できませんでした。")
            Button("再試行") { meeting.end(run) }
        }
        if archive.stale { Label("再開前の内容", systemImage: "clock").foregroundStyle(.secondary) }
        gaps
        if let minutes = archive.minutes {
            let lines = Dictionary(uniqueKeysWithValues: archive.lines.map { ($0.id, $0) })
            ForEach(minutes.items.indices, id: \.self) { i in
                let item = minutes.items[i]
                VStack(alignment: .leading, spacing: 9) {
                    if i == 0 || minutes.items[i - 1].section != item.section {
                        Text(item.section).font(.title3.bold()).padding(.top, 6)
                    }
                    if item.section != "重要な発言" { Text(item.body).lineSpacing(5).textSelection(.enabled) }
                    ForEach(Array(Set(item.sources)).compactMap { lines[$0] }.sorted { $0.time < $1.time }) { line in
                        Button {
                            returnItem = i
                            focus = line.id
                            tab = 1
                        } label: {
                            HStack(alignment: .firstTextBaseline) {
                                Text(line.time.formatted(date: .omitted, time: .standard)).monospacedDigit()
                                Text(line.speaker)
                                if item.section == "重要な発言" { Text(line.text).multilineTextAlignment(.leading) }
                                Image(systemName: "arrow.up.right")
                            }
                        }.buttonStyle(.link)
                    }
                }.id(i)
            }
        } else if loaded && archive.job == nil {
            Text(
                archive.run == nil ? "この会議に議事録はありません。" : archive.lines.isEmpty ? "記録された発言はありません。" : "会議を終了すると議事録を生成します。"
            )
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var transcript: some View {
        gaps
        if let first = archive.lines.first {
            Text("最初の発言　" + first.time.formatted(date: .abbreviated, time: .standard))
                .font(.caption).foregroundStyle(.secondary)
        }
        if archive.lines.isEmpty { Text("文字起こしはありません。").foregroundStyle(.secondary) }
        ForEach(archive.lines) { line in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(line.speaker).fontWeight(.medium)
                    Text(line.time.formatted(date: .abbreviated, time: .standard)).monospacedDigit().foregroundStyle(
                        .secondary)
                }.font(.callout)
                Text(line.text).textSelection(.enabled)
            }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(line.id == focus ? Color.accentColor.opacity(0.12) : .clear, in: .rect(cornerRadius: 10))
                .id(line.id)
        }
    }
}
