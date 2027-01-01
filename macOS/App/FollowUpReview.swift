import MeetDocsCore
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

struct FollowUpReview: View {
    let meeting: Meeting
    let list: FollowUps
    @Environment(\.dismiss) private var dismiss
    @ViewState private var discarding = false

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label("決定・宿題", systemImage: "checklist").font(.title3.bold())
                Text("未確認 \(list.pending.count)件").foregroundStyle(.secondary)
                Spacer()
                if meeting.phase == .running { Button("一時停止") { meeting.stop(as: .paused) } }
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("採用した項目だけをこの会議の履歴に保存します。")
                .font(.caption).foregroundStyle(.secondary)
            if list.missing { Text("抽出できなかった区間があります。").foregroundStyle(.secondary) }
            if list.failed && meeting.phase == .running { Text("抽出に失敗しました。自動で再試行します。") }
            if meeting.phase == .running {
                Menu(list.automatic ? "発言から手動で追加" : "発言を選んで追加") {
                    ForEach(list.turns.reversed()) { turn in
                        Button("#\(turn.id)　\(String(turn.text.prefix(50)))") { list.select(turn.id) }
                    }
                }.disabled(list.turns.isEmpty)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(list.pending) { draft in
                        FollowUpEditor(meeting: meeting, list: list, draft: draft).transition(Motion.arrival)
                    }
                    if !list.accepted.isEmpty {
                        Label("採用済み", systemImage: "checkmark.circle.fill").font(.headline)
                        ForEach(list.accepted) { item in
                            HStack(alignment: .top) {
                                Image(systemName: "checkmark").foregroundStyle(.green)
                                FollowUpSummary(item: item)
                            }.transition(Motion.arrival)
                        }
                    }
                    if list.pending.isEmpty && list.accepted.isEmpty {
                        ContentUnavailableView("候補はありません", systemImage: "checklist")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .motion(list.pending.map(\.id), Motion.layout)
            .motion(list.accepted.map(\.id))
            if !meeting.busy && !list.pending.isEmpty {
                Button("未確認分をすべて破棄", role: .destructive) { discarding = true }
                    .alert("未確認の候補を破棄しますか？", isPresented: $discarding) {
                        Button("破棄", role: .destructive) { list.discard() }
                        Button("キャンセル", role: .cancel) {}
                    }
            }
        }.padding(18).frame(width: 520, height: 550)
    }
}

struct FollowUpSummary: View {
    let item: FollowUp
    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        HStack(alignment: .top) {
            Text(item.summary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            Button("コピー", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.summary, forType: .string)
            }.labelStyle(.iconOnly)
        }
    }
}

private struct FollowUpEditor: View {
    let meeting: Meeting
    let list: FollowUps
    let draft: FollowUps.Draft
    @ViewState private var item: FollowUp
    @ViewState private var failed = false

    init(meeting: Meeting, list: FollowUps, draft: FollowUps.Draft) {
        self.meeting = meeting
        self.list = list
        self.draft = draft
        _item = ViewState(initialValue: draft.item)
    }

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let previous = draft.previous {
                Text(item.withdrawn ? "撤回の確認" : "変更案").bold()
                Text("変更前 #\(previous.turn)　\(previous.content)").foregroundStyle(.secondary)
            }
            Picker("種別", selection: $item.kind) {
                ForEach(FollowUp.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            Text("発言 #\(item.turn)「\(item.quote)」").foregroundStyle(.secondary).textSelection(.enabled)
            TextField("内容（200文字まで）", text: $item.content, axis: .vertical)
            HStack {
                Text("担当")
                TextField("未指定", text: $item.owner)
                Text("期限")
                TextField("未指定", text: $item.deadline)
            }
            if !item.deadline.isEmpty {
                Text("期限が具体的な日付か確認してください。").font(.caption).foregroundStyle(.secondary)
            }
            if !item.valid { Text("内容は1〜200文字、担当と期限は各50文字以内です。").font(.caption) }
            if failed { Text("保存できませんでした。もう一度採用してください。") }
            HStack {
                Spacer()
                Button("却下") { list.dismiss(draft.id) }
                Button(item.withdrawn ? "撤回を反映" : "採用") {
                    do {
                        try list.accept(draft.id, edited: item, meeting: meeting.current, history: meeting.history)
                    } catch { failed = true }
                }.buttonStyle(.borderedProminent).disabled(!item.valid)
            }
        }
        .motion(failed)
        .textFieldStyle(.roundedBorder)
        .padding(14).background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 12))
    }
}

struct MeetingItem: View {
    let item: FollowUp
    let pending: Bool
    var meeting: Meeting?
    @ViewState private var editing = false

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        let review = meeting?.phase == .stopped
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(item.kind.rawValue, systemImage: item.kind == .decision ? "checkmark.circle" : "checklist")
                    .font(.headline).foregroundStyle(item.kind == .decision ? Color.green : MeetingStyle.accent)
                Spacer()
                Text(pending ? (item.withdrawn ? "撤回案" : "未確認") : (item.withdrawn ? "撤回" : "採用済み"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(item.content).font(review ? .title3.bold() : .body)
                .strikethrough(item.withdrawn && !pending).textSelection(.enabled)
            if review || item.quote != item.content {
                Text("発言 #\(item.turn)  「\(item.quote)」").foregroundStyle(.secondary)
                    .lineLimit(review ? nil : 2).textSelection(.enabled)
            }
            if !item.owner.isEmpty || !item.deadline.isEmpty || item.kind == .task {
                Text("担当  \(item.owner.isEmpty ? "未指定" : item.owner)    期限  \(item.deadline.isEmpty ? "未指定" : item.deadline)")
            }
            if let meeting {
                HStack {
                    Spacer()
                    Button("コピー", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(item.summary, forType: .string)
                    }.labelStyle(.iconOnly).help("コピー")
                    if review && !item.withdrawn {
                        Button("編集", systemImage: "pencil") { editing = true }
                            .sheet(isPresented: $editing) {
                                AssignmentEditor(meeting: meeting, item: item)
                            }
                    }
                }.buttonStyle(.borderless)
            }
        }
        .padding(review ? 20 : 0)
        .background(review ? MeetingStyle.wash : Color.clear, in: .rect(cornerRadius: 14))
        .overlay { if review { RoundedRectangle(cornerRadius: 14).stroke(.quaternary) } }
    }
}

private struct AssignmentEditor: View {
    let meeting: Meeting
    let item: FollowUp
    @Environment(\.dismiss) private var dismiss
    @ViewState private var owner: String
    @ViewState private var deadline: String
    @ViewState private var failed = false

    init(meeting: Meeting, item: FollowUp) {
        self.meeting = meeting
        self.item = item
        _owner = ViewState(initialValue: item.owner)
        _deadline = ViewState(initialValue: item.deadline)
    }

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(item.content).font(.headline)
            Text("「\(item.quote)」").foregroundStyle(.secondary)
            TextField("担当", text: $owner)
            TextField("期限", text: $deadline)
            if failed { Text("保存できませんでした。").foregroundStyle(.red) }
            let invalid = owner.count > 50 || deadline.count > 50
            if invalid { Text("担当と期限は各50文字以内です。") }
            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do {
                        try meeting.updateAssignment(item, owner: owner, deadline: deadline)
                        dismiss()
                    } catch { failed = true }
                }.disabled(invalid).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 400)
    }
}
