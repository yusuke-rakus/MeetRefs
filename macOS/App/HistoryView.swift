import MeetDocsCore
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

struct HistoryView: View {
    let meeting: Meeting
    let initial: UUID?
    let resume: (MeetingRecord) -> Void
    let deleted: (UUID) -> Void

    init(meeting: Meeting, initial: UUID?, pinned: Bool, resume: @escaping (MeetingRecord) -> Void,
         deleted: @escaping (UUID) -> Void) {
        self.meeting = meeting
        self.initial = initial
        self.resume = resume
        self.deleted = deleted
        _selection = ViewState(initialValue: initial)
        _pinsOnly = ViewState(initialValue: pinned)
    }
    @ViewState private var records: [MeetingRecord] = []
    @ViewState private var detail: MeetingRecord?
    @ViewState private var savedItems = [FollowUp]()

    private var currentItems: [FollowUp] { meeting.items }
    @ViewState private var selection: UUID?
    @ViewState private var problem: String?
    @ViewState private var deleting = false
    @ViewState private var loaded = false

    @ViewState private var query = ""
    @ViewState private var project: HistoryProject = .all
    @ViewState private var pinsOnly = false
    @ViewState private var opened: HistoryMatch?
    @ViewState private var highlighted: UUID?
    @ViewState private var matches: [HistoryMatch] = []
    @ViewState private var hasMore = false
    @ViewState private var cursor: HistoryMatch?
    @ViewState private var searching = false
    @FocusState private var listFocused: Bool

    private var sessions: [MeetingRecord] {
        let saved = records.filter { $0.id != meeting.current.id }
        return meeting.current.questions.isEmpty && currentItems.isEmpty ? saved : [meeting.current] + saved
    }

    private var filtered: [MeetingRecord] { sessions.filter { project.includes($0.projectName) } }

    private var selected: MeetingRecord? {
        guard let id = opened?.meetingID ?? selection ?? filtered.first?.id else { return nil }
        if id == meeting.current.id { return meeting.current }
        if let detail, detail.id == id { return detail }
        return filtered.first { $0.id == id }
    }

    private var showingResults: Bool {
        opened == nil && (pinsOnly || !query.allSatisfy(\.isWhitespace))
    }

    // Refresh on newly detected or completed answers, not on intermediate search stages.
    private struct SearchInput: Equatable {
        let query: String
        let project: HistoryProject
        let pins: [UUID]?
        let currentID: UUID
        let completed: [Bool]
        let sessionCount: Int
    }

    private var input: SearchInput {
        SearchInput(query: query, project: project, pins: pinsOnly ? meeting.answerPins.ids : nil,
                    currentID: meeting.current.id, completed: meeting.current.questions.map { $0.result != nil },
                    sessionCount: records.count)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if opened != nil || (initial == nil && selection != nil) {
                    Button("一覧に戻る", systemImage: "chevron.left") {
                        opened = nil
                        selection = nil
                    }
                } else {
                    Text("会議履歴").font(.headline)
                }
                Spacer()
            }
            .padding()
            if opened == nil && selection == nil { filters }
            if let problem { Text(problem).foregroundStyle(.secondary).padding(.horizontal) }
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if showingResults {
                results
            } else if selection == nil && opened == nil && !filtered.isEmpty {
                groups
            } else if let selected {
                session(selected)
            } else if problem == nil {
                ContentUnavailableView("履歴はありません", systemImage: "clock")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .motion(matches.map(\.id))
        .motion(records.map(\.id))
        .motion(opened?.id)
        .motion(selection)
        .motion(problem)
        .task {
            defer { loaded = true }
            do {
                let store = meeting.history
                records = try await Task.detached { try store.meetings() }.value
            } catch { problem = "履歴を読み込めませんでした。" }
        }
        .onChange(of: input) { old, new in
            cursor = nil
            matches = []
            hasMore = false
            if old.query != new.query || old.project != new.project || old.pins != new.pins { highlighted = nil }
            if old.project != new.project { selection = nil }
        }
    }

    private var groups: some View {
        let grouped = Dictionary(grouping: filtered, by: \.projectName)
        let names = grouped.keys.compactMap { $0 }.sorted().map { Optional($0) } + [nil]
        return List {
            ForEach(names, id: \.self) { name in
                if let rows = grouped[name] {
                    Section(name ?? "未所属の会議") {
                        ForEach(rows) { record in
                            Button {
                                selection = record.id
                            } label: {
                                HStack {
                                    Text(record.started.formatted(date: .abbreviated, time: .standard))
                                    if meeting.busy && record.id == meeting.current.id {
                                        Label("会議中", systemImage: "waveform.circle.fill").foregroundStyle(.green)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                }.padding(.vertical, 8).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("質問・回答・出典を検索", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        if showingResults, let first = matches.first {
                            highlighted = first.id
                            listFocused = true
                        }
                    }
                if !query.isEmpty {
                    Button("検索をクリア", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                }
                Toggle("ピン留め", systemImage: "pin.fill", isOn: $pinsOnly).toggleStyle(.button)
            }
            Picker("プロジェクト", selection: $project) {
                Text("すべて").tag(HistoryProject.all)
                Text("指定なし").tag(HistoryProject.unassigned)
                ForEach(Set(sessions.compactMap(\.projectName)).sorted(), id: \.self) { name in
                    Text(name).tag(HistoryProject.named(name))
                }
            }
            if case .named = project {
                Text("同名のプロジェクトはまとめて表示します。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding([.horizontal, .bottom])
    }

    private struct Request: Equatable {
        let input: SearchInput
        let cursor: HistoryMatch?
    }

    @ViewBuilder private var results: some View {
        if pinsOnly && meeting.answerPins.loadFailed {
            ContentUnavailableView {
                Label("ピン留めを読み込めませんでした", systemImage: "pin.slash")
            } actions: {
                Button("再読み込み") { meeting.answerPins.reload() }
            }
        } else {
            let request = Request(input: input, cursor: cursor)
            VStack(spacing: 0) {
                Divider()
                if !matches.isEmpty {
                    resultList
                } else if !searching && problem == nil {
                    ContentUnavailableView(pinsOnly && meeting.answerPins.ids.isEmpty
                                           ? "ピン留めはありません" : "一致する履歴はありません",
                                           systemImage: pinsOnly ? "pin" : "magnifyingglass")
                }
                if searching {
                    ProgressView().controlSize(.small).padding()
                } else if hasMore {
                    Button("さらに表示") { cursor = matches.last }.padding(8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: request) { await search(request) }
        }
    }

    private func search(_ request: Request) async {
        let filter = request.input
        let store = meeting.history
        let current = meeting.current
        searching = true
        problem = nil
        do {
            if request.cursor == nil { try await Task.sleep(for: .milliseconds(150)) }
            let task = Task.detached {
                try store.search(filter.query, project: filter.project, current: current, pinned: filter.pins,
                                 after: request.cursor)
            }
            let page = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled, input == filter, cursor == request.cursor else { return }
            if request.cursor == nil { matches = page.matches }
            else if matches.last == request.cursor { matches += page.matches }
            hasMore = page.hasMore
        } catch {
            guard !Task.isCancelled, input == filter, cursor == request.cursor else { return }
            problem = "履歴を検索できませんでした。"
        }
        searching = false
    }

    private var resultList: some View {
        ScrollViewReader { scroll in
            List(matches, selection: $highlighted) { hit in
                VStack(alignment: .leading, spacing: 4) {
                    Text(title(hit.started, hit.projectName)).font(.caption).foregroundStyle(.secondary)
                    Text(hit.question).fontWeight(.medium).lineLimit(2)
                    if !hit.excerpt.isEmpty { Text(hit.excerpt).lineLimit(2) }
                }
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { highlighted = hit.id; opened = hit }
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { highlighted = hit.id; opened = hit }
            }
            .listStyle(.plain)
            .focused($listFocused)
            .onKeyPress(.return) {
                guard let hit = matches.first(where: { $0.id == highlighted }) else { return .ignored }
                opened = hit
                return .handled
            }
            .onAppear {
                if let highlighted {
                    scroll.scrollTo(highlighted, anchor: .center)
                    listFocused = true
                }
            }
        }
    }

    private func title(_ started: Date, _ project: String?) -> String {
        started.formatted(date: .numeric, time: .standard) + (project.map { " ・ " + $0 } ?? "")
    }

    @ViewBuilder private func session(_ record: MeetingRecord) -> some View {
        HStack {
            Text(title(record.started, record.projectName)).lineLimit(2)
            Spacer()
            Button("会議を再開") { resume(record) }
                .disabled(meeting.busy || (record.id == meeting.current.id && meeting.saveFailed))
            Button("削除", systemImage: "trash", role: .destructive) { deleting = true }
                .labelStyle(.iconOnly)
                .disabled((meeting.busy || meeting.hasPending) && record.id == meeting.current.id)
                .alert("この会議の履歴を削除しますか？", isPresented: $deleting) {
                    Button("キャンセル", role: .cancel) {}
                    Button("削除", role: .destructive) {
                        do {
                            try meeting.deleteHistory(record.id)
                            records.removeAll { $0.id == record.id }
                            deleted(record.id)
                            if filtered.isEmpty { project = .all }
                            opened = nil
                            selection = nil
                            detail = nil
                        } catch { problem = "履歴を削除できませんでした。" }
                    }
                } message: { Text("この会議の決定・宿題とピン留めも削除されます。") }
        }
        .padding([.horizontal, .bottom])
        Divider()
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 22) {
                    let items = record.id == meeting.current.id ? currentItems : (detail?.id == record.id ? savedItems : [])
                    if !items.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            Label("決定・宿題", systemImage: "checklist").font(.headline)
                            ForEach(items) { item in FollowUpSummary(item: item) }
                        }.padding(12).background(.background, in: .rect(cornerRadius: 12))
                    }
                    ForEach(record.questions) { row in
                        QuestionCard(row: row)
                            .padding(6)
                            .background(row.id == opened?.id ? Color.accentColor.opacity(0.09) : .clear,
                                        in: .rect(cornerRadius: 12))
                            .id(row.id)
                    }
                }.frame(maxWidth: 740).padding().frame(maxWidth: .infinity)
            }
            .id(record.id)
            .background(.quaternary.opacity(0.20))
            .onChange(of: record.questions.isEmpty, initial: true) { _, empty in
                if !empty, let opened { scroll.scrollTo(opened.id, anchor: .top) }
            }
        }
        .task(id: record.id) {
            problem = nil
            guard record.id != meeting.current.id else { return }
            var saved = record
            let store = meeting.history
            let id = record.id
            do {
                let (questions, items) = try await Task.detached {
                    try (store.questions(for: id), store.followUps(for: id))
                }.value
                saved.questions = questions
                guard !Task.isCancelled else { return }
                guard !questions.isEmpty || !items.isEmpty else {
                    records.removeAll { $0.id == id }
                    selection = nil
                    opened = nil
                    return
                }
                savedItems = items
                detail = saved
            } catch {
                if !Task.isCancelled { problem = "この会議の履歴を読み込めませんでした。" }
            }
        }
    }
}
