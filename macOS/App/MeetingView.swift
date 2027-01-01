import AppKit
import MeetDocsCore
import SwiftUI
import UniformTypeIdentifiers

private struct ProjectDrag: Codable, Transferable {
    let id: MeetingPreferences.ProjectRowID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json).visibility(.ownProcess)
    }
}

private struct ProjectDropTarget: ViewModifier {
    let move: (MeetingPreferences.ProjectRowID, Bool) -> Void
    @ViewState private var height: CGFloat = 0
    @ViewState private var insertAfter: Bool?

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .dropDestination(for: ProjectDrag.self) { items, session in
                insertAfter = nil
                if let source = items.first?.id {
                    move(source, session.location.y >= height / 2)
                }
            }
            .dropConfiguration { _ in DropConfiguration(operation: .move) }
            .onDropSessionUpdated { session in
                switch session.phase {
                case .entering, .active:
                    insertAfter = session.location.y >= height / 2
                default:
                    insertAfter = nil
                }
            }
            .overlay(alignment: insertAfter == true ? .bottom : .top) {
                if let insertAfter {
                    Capsule().fill(MeetingStyle.accent).frame(height: 2)
                        .overlay(alignment: .leading) {
                            Circle().fill(MeetingStyle.accent).frame(width: 6, height: 6)
                        }
                        .offset(y: insertAfter ? 1 : -1)
                        .allowsHitTesting(false)
                }
            }
    }
}

private struct ProjectFolderIcon: View {
    let expanded: Bool

    private struct Front: Shape {
        var opening: CGFloat

        var animatableData: CGFloat {
            get { opening }
            set { opening = newValue }
        }

        func path(in rect: CGRect) -> Path {
            let face = rect.insetBy(dx: 0, dy: opening).offsetBy(dx: 0, dy: opening)
            let tilt = 3 * opening / face.height
            return Path(roundedRect: face, cornerRadius: 1.5)
                .applying(CGAffineTransform(a: 1, b: 0, c: -tilt, d: 1, tx: face.maxY * tilt, ty: 0))
        }
    }

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Image(systemName: "folder.fill")
                .resizable().scaledToFit()
                .frame(width: 16, height: 14)
                .opacity(expanded ? 0.5 : 1)
            Front(opening: expanded ? 1 : 0)
                .frame(width: 16, height: 11)
        }
        .frame(width: 19, height: 16, alignment: .leading)
        .motion(expanded, Motion.layout)
    }
}

private struct SidebarProject: Identifiable {
    let id: MeetingPreferences.ProjectRowID
    let title: String
    let records: [MeetingRecord]
}

private typealias ViewState<Value> = SwiftUI.State<Value>

private enum Destination: Hashable {
    case home, search, pins, settings, record(UUID)
}

private enum TranscriptEntry: Hashable {
    case question(UUID), point(Int)
}

struct MeetingView: View {
    @Bindable var meeting: Meeting
    @Binding var settingsRequested: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Namespace private var selection
    @Environment(\.openURL) private var openURL
    @ViewState private var panel = AnswerPanel()
    @ViewState private var showingTerms = false
    @ViewState private var destination: Destination = .home
    @ViewState private var records = [MeetingRecord]()
    @ViewState private var resumeTarget: MeetingRecord?
    @ViewState private var loadFailed = false
    @ViewState private var sidebar = true
    @ViewState private var inspector = true
    @ViewState private var compactMenu = false
    @ViewState private var compactInfo = false
    @ViewState private var tab = 0
    @ViewState private var seen = 0
    @ViewState private var transcriptEntries: [TranscriptEntry] = []
    private typealias ProjectRowID = MeetingPreferences.ProjectRowID
    @ViewState private var hoveredProject: ProjectRowID?

    private var active: Destination { .record(meeting.current.id) }
    private var unread: Int { max(0, meeting.current.questions.count - seen) }
    private var sessions: [MeetingRecord] {
        let current = meeting.current
        if !meeting.busy && records.contains(where: { $0.id == current.id }) { return records }
        if meeting.busy || !current.questions.isEmpty || !meeting.items.isEmpty || meeting.hasPending {
            return ([current] + records.filter { $0.id != current.id }).sorted { $0.started > $1.started }
        }
        return records
    }

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 740
            let narrow = geometry.size.width - (!compact && sidebar ? 241 : 0) < 720
            HStack(spacing: 0) {
                if !compact && sidebar {
                    navigation.frame(width: 240).transition(.move(edge: .leading).combined(with: .opacity))
                    Divider()
                }
                VStack(spacing: 0) {
                    if meeting.busy { liveBar(narrow: geometry.size.width - (!compact && sidebar ? 241 : 0) < 900) }
                    if !meeting.busy && resumeTarget == nil { problems }
                    if compact && compactMenu {
                        navigation.transition(.move(edge: .leading).combined(with: .opacity))
                    } else {
                        content(narrow: narrow)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .motion(destination)
                    .motion(meeting.busy)
                    .motion(meeting.problem)
                    .motion(compactMenu, Motion.layout)
            }
            .motion(sidebar, Motion.layout)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button("サイドバー", systemImage: "sidebar.left") {
                        if compact { compactMenu.toggle() } else { sidebar.toggle() }
                    }.symbolEffect(.bounce, value: !reduced && (compact ? compactMenu : sidebar))
                }
                if meeting.busy {
                    ToolbarItem { AnswerPanelButton(panel: panel, meeting: meeting) }
                    ToolbarItem {
                        Button("会議情報", systemImage: "sidebar.right") {
                            let returning = destination != active || compactMenu
                            destination = active
                            compactMenu = false
                            if narrow { compactInfo = returning || !compactInfo }
                            else { inspector = returning || !inspector }
                        }.symbolEffect(.bounce, value: !reduced && (narrow ? compactInfo : inspector))
                    }
                }
            }
        }
        .task {
            if isUITestApp && ProcessInfo.processInfo.environment["MEET_DOCS_SAMPLE"] != nil {
                meeting.loadSampleMeeting()
                go(active)
            }
        }
        .background(MeetingStyle.paper)
        .tint(MeetingStyle.accent)
        .onChange(of: settingsRequested, initial: true) { _, requested in
            guard requested else { return }
            go(.settings)
            settingsRequested = false
        }
        .symbolEffectsRemoved(reduced)
        .answerPanel(panel, meeting: meeting)
        .sheet(isPresented: $meeting.reviewingFollowUps) {
            if let list = meeting.followUps { FollowUpReview(meeting: meeting, list: list) }
        }
        .sheet(isPresented: $showingTerms) { GlossaryLibrary(glossary: meeting.glossary) }
        .sheet(item: $resumeTarget) { record in
            VStack(alignment: .leading, spacing: 16) {
                Text("会議を再開").font(.title2.bold())
                Text(name(record))
                Text("この履歴に追記し、終了時に前回分を含む議事録を作り直します。")
                problems
                setup
                Button("キャンセル") { resumeTarget = nil }.keyboardShortcut(.cancelAction)
            }.padding(24).frame(width: 400)
        }
        .task(id: meeting.historyRevision) {
            let store = meeting.history
            do {
                let saved = try await Task.detached { try store.meetings() }.value
                guard !Task.isCancelled else { return }
                records = saved
                loadFailed = false
            } catch { loadFailed = true }
        }
        .onChange(of: meeting.phase) { _, phase in
            if phase == .starting {
                go(active)
                seen = meeting.previousCount
                transcriptEntries = []
                tab = 0
            } else if phase == .stopped {
                go(active)
            } else if phase == .idle {
                go(.home)
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            meeting.refreshBrowsers()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            meeting.refreshBrowsers()
        }
    }

    private func go(_ target: Destination) {
        destination = target
        compactMenu = false
        compactInfo = false
    }

    private func name(_ record: MeetingRecord) -> String {
        [record.runState == .interrupted ? "中断" : record.runState == .paused ? "一時停止" : nil, record.projectName, record.started.formatted(date: .numeric, time: .shortened)]
            .compactMap { $0 }.joined(separator: "  ")
    }

    private func link(_ target: Destination, _ title: String, _ icon: String, sidebarRow: Bool = true) -> some View {
        Button { go(target) } label: {
            HStack {
                let live = meeting.busy && target == active
                let selected = destination == target && !reduced
                Image(systemName: live ? "waveform.circle.fill" : icon)
                    .symbolEffect(.bounce, value: (target == .home || target == .search) && selected)
                    .rotationEffect(.degrees(target == .settings && selected ? 60 : 0))
                    .foregroundStyle(live ? Color.green : destination == target ? MeetingStyle.accent : .secondary).frame(width: 18)
                Text(title).lineLimit(1).foregroundStyle(destination == target ? MeetingStyle.accent : Color.primary)
                Spacer(minLength: 0)
                if live { Text(meeting.phase == .running ? "記録中" : "処理中").font(.caption).foregroundStyle(.green) }
            }
            .padding(.horizontal, 12).frame(minHeight: 40).contentShape(Rectangle())
            .background {
                if sidebarRow && destination == target {
                    RoundedRectangle(cornerRadius: 8).fill(MeetingStyle.accent.opacity(0.11))
                        .matchedGeometryEffect(id: "selection", in: selection)
                }
            }
        }.buttonStyle(NavigationButtonStyle()).help(title)
            .transition(Motion.arrival)
    }

    private func projectRow(_ id: ProjectRowID, title: String, records: [MeetingRecord], order: [ProjectRowID]) -> some View {
        let expanded = Binding(
            get: { !meeting.preferences.collapsed.contains(id) },
            set: { meeting.preferences.setExpanded($0, for: id) }
        )
        return DisclosureGroup(isExpanded: expanded) {
            if records.isEmpty {
                Text(loadFailed ? "履歴を読み込めませんでした" : "履歴なし")
                    .font(.caption).foregroundStyle(.secondary).padding(8)
            } else {
                ForEach(records) { record in
                    link(.record(record.id), record.started.formatted(date: .numeric, time: .shortened), "bubble.left")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Button { expanded.wrappedValue.toggle() } label: {
                    Label { Text(title) } icon: { ProjectFolderIcon(expanded: expanded.wrappedValue) }
                        .fontWeight(.medium).lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(title)
                .draggable(ProjectDrag(id: id)) { Label(title, systemImage: "folder").padding(6) }
                .dragConfiguration(DragConfiguration(
                    operationsWithinApp: .init(allowCopy: false, allowMove: true),
                    operationsOutsideApp: .init(allowCopy: false)
                ))
                .contextMenu {
                    if let index = order.firstIndex(of: id) {
                        Button("上へ移動", systemImage: "arrow.up") {
                            meeting.preferences.moveProject(id, to: order[index - 1], in: order)
                        }.disabled(index == 0)
                        Button("下へ移動", systemImage: "arrow.down") {
                            meeting.preferences.moveProject(id, to: order[index + 1], in: order)
                        }.disabled(index == order.count - 1)
                    }
                }
                if case let .project(projectID) = id, hoveredProject == id, !meeting.busy {
                    Button {
                        if meeting.hasPending { meeting.reviewingFollowUps = true; return }
                        meeting.selectProject(projectID)
                        go(.home)
                        meeting.start()
                    } label: {
                        Image(systemName: "play.circle.fill").foregroundStyle(.tint)
                            .frame(width: 24, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(title)で会議を開始")
                    .help(meeting.browserID == nil ? "ブラウザを開いてください" : "\(title)で会議を開始（全文を保存し、終了時に Codex に送信）")
                    .disabled(meeting.browserID == nil || meeting.loadingProjects)
                }
            }
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { hoveredProject = id }
                else if hoveredProject == id { hoveredProject = nil }
            }
        }.padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .modifier(ProjectDropTarget { source, after in
                guard let index = order.firstIndex(of: id) else { return }
                meeting.preferences.moveProject(source, toInsertionIndex: after ? index + 1 : index, in: order)
            })
            .padding(.vertical, -1.5)
    }

    private var sidebarProjects: [SidebarProject] {
        let groups = Dictionary(grouping: sessions, by: \.projectName)
        let projects = Dictionary(grouping: meeting.projects, by: \.name)
        let names = Set(projects.keys).union(groups.keys.compactMap { $0 }).sorted()
        return names.flatMap { name in
            let matches = projects[name] ?? []
            let history = groups[name] ?? []
            var rows = matches.map { project in
                let title = matches.count > 1 ? "\(name)（\(project.id)）" : name
                return SidebarProject(id: .project(project.id), title: title, records: matches.count == 1 ? history : [])
            }
            // Saved meetings only identify a project by name.
            if matches.count != 1 && !history.isEmpty {
                let title = matches.isEmpty ? name : "\(name)（同名の履歴）"
                rows.append(SidebarProject(id: .history(name), title: title, records: history))
            }
            return rows
        }
    }

    private var navigation: some View {
        var seenIDs = Set<ProjectRowID>()
        let rows = sidebarProjects.filter { seenIDs.insert($0.id).inserted }
        let order = meeting.preferences.orderedProjects(rows.map(\.id))
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        return VStack(alignment: .leading, spacing: 4) {
            Label {
                Text("Meet Docs").font(.system(size: 18, weight: .bold))
            } icon: {
                Image(systemName: "waveform").font(.title2.bold()).foregroundStyle(.white)
                    .frame(width: 32, height: 32).background(MeetingStyle.accent, in: .rect(cornerRadius: 10))
            }.padding(.horizontal, 8).padding(.vertical, 16)
            link(.home, "ホーム", "house")
                .focusEffectDisabled()
            link(.search, "会議履歴を検索", "magnifyingglass")
            link(.pins, "ピン留め", "pin")
            Divider().padding(.vertical, 8)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    Text("プロジェクト").font(.caption.bold()).foregroundStyle(.secondary).padding(8)
                    ForEach(order, id: \.self) { id in
                        if let row = byID[id] {
                            projectRow(id, title: row.title, records: row.records, order: order)
                        }
                    }
                    if rows.isEmpty && !meeting.loadingProjects {
                        Text("プロジェクトを指定した会議がここに表示されます。")
                            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
                    }
                    let loose = sessions.filter { $0.projectName == nil }
                    if !loose.isEmpty {
                        Text("未所属の会議").font(.caption.bold()).foregroundStyle(.secondary).padding(8)
                        ForEach(loose) { record in link(.record(record.id), name(record), "bubble.left") }
                    }
                }
            }
            Divider()
            Button { showingTerms = true } label: {
                Label("用語辞書", systemImage: showingTerms ? "book.fill" : "book")
                    .contentTransition(.symbolEffect(.replace)).padding(8)
            }.buttonStyle(NavigationButtonStyle()).motion(showingTerms)
            .accessibilityIdentifier("glossary.open")
            link(.settings, "設定", "gearshape")
        }.padding(12).font(.system(size: 14)).background(MeetingStyle.rail)
            .motion(destination, Motion.layout)
            .motion(order, Motion.layout)
            .motion(meeting.preferences.collapsed, Motion.layout)
            .motion(sessions.map(\.id), Motion.layout)
    }

    @ViewBuilder private func content(narrow: Bool) -> some View {
        switch destination {
        case .settings:
            VStack(alignment: .leading, spacing: 0) {
                Text("設定").font(.largeTitle.bold()).padding([.horizontal, .top], 20)
                QuestionSettings()
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        case .home:
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("ホーム").font(.system(size: 28, weight: .bold))
                    VStack(alignment: .leading, spacing: 16) {
                        if meeting.busy {
                            link(active, name(meeting.current), "waveform", sidebarRow: false)
                        } else {
                            HStack {
                                Text("新しい会議").font(MeetingStyle.title).fixedSize()
                                Spacer()
                                if !narrow { MeetingWave() }
                            }
                            setup
                        }
                    }.padding(narrow ? 16 : 32).frame(maxWidth: .infinity, alignment: .leading)
                        .background(MeetingStyle.soft, in: .rect(cornerRadius: 20))
                    HStack {
                        Text("最近の会議").font(MeetingStyle.title)
                        Spacer()
                        Button { go(.search) } label: {
                            HStack { Text("すべて見る"); Image(systemName: "chevron.right") }
                        }.buttonStyle(.link)
                    }.padding(.top, 16)
                    if sessions.isEmpty {
                        Text("まだ会議はありません").foregroundStyle(.secondary)
                    }
                    VStack(spacing: 0) {
                        ForEach(sessions.prefix(5)) { record in
                            Divider()
                            let current = record.id == meeting.current.id
                            Button { go(.record(record.id)) } label: {
                                RecentMeeting(record: record,
                                              questions: current ? record.questions.count : record.savedQuestionCount,
                                              items: current ? meeting.items.count : record.savedFollowUpCount,
                                              live: current && meeting.busy)
                            }.buttonStyle(NavigationButtonStyle())
                        }
                    }
                }.frame(maxWidth: 870).padding(24).frame(maxWidth: .infinity)
            }
        case .record(let id) where id == meeting.current.id && meeting.phase != .idle:
            if meeting.busy {
                HStack(spacing: 0) {
                    if !narrow || !compactInfo {
                        Transcript(meeting: meeting, showPoints: narrow || !inspector || tab != 0, seen: $seen, entries: $transcriptEntries)
                    }
                    if narrow ? compactInfo : inspector {
                        Divider()
                        information.frame(width: narrow ? nil : 337)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .motion(inspector, Motion.layout)
                .motion(compactInfo, Motion.layout)
            } else {
                review
            }
        default:
            HistoryView(meeting: meeting, initial: destination.recordID, pinned: destination == .pins,
                        resume: { prepare($0) }, deleted: { id in
                records.removeAll { $0.id == id }
                if destination == .record(id) { go(.home) }
            }).id(destination)
        }
    }

    private func prepare(_ record: MeetingRecord) {
        guard !meeting.busy else { return }
        if meeting.hasPending { meeting.reviewingFollowUps = true; return }
        meeting.refreshBrowsers()
        meeting.projectID = ""
        meeting.knowledge.reset()
        resumeTarget = record
    }

    private var setup: some View {
        let projects = meeting.projects.filter { resumeTarget == nil || $0.name == resumeTarget?.projectName }
        return VStack(alignment: .leading, spacing: 16) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: 18) {
                    browserField.frame(minWidth: 220)
                    projectField(projects).frame(minWidth: 220)
                    startButton.frame(width: 200)
                }
                VStack(alignment: .leading, spacing: 14) {
                    browserField
                    projectField(projects)
                    startButton
                }
            }
            if resumeTarget == nil || !projects.isEmpty { KnowledgeControls(meeting: meeting) }
            if meeting.projectIssue {
                Text("プロジェクトを取得できませんでした。指定なしで開始できます。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Label("別タブを含むブラウザ音声と連動中のマイクを文字起こしし、Mac に保存します。会議終了時に再開前を含む全文を Codex に送信します。",
                  systemImage: "info.circle")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var browserField: some View {
        setupField("ブラウザ", icon: "globe") {
            Picker("ブラウザ", selection: Binding(get: { meeting.browserID }, set: { meeting.selectBrowser($0) })) {
                if meeting.browsers.isEmpty { Text("ブラウザを開いてください").tag(nil as pid_t?) }
                ForEach(meeting.browsers) { browser in
                    Text(browser.name).tag(browser.id as pid_t?)
                }
            }
            .labelsHidden()
            .disabled(meeting.busy || meeting.browsers.isEmpty)
        }
    }

    @ViewBuilder private func projectField(_ projects: [CodexProject]) -> some View {
        if resumeTarget == nil || !projects.isEmpty {
            setupField(resumeTarget == nil ? "プロジェクト（任意）" : "資料の参照先（任意）", icon: "folder") {
                HStack(spacing: 8) {
                    Picker("プロジェクト", selection: Binding(get: { meeting.projectID }, set: { meeting.selectProject($0) })) {
                        Text("指定なし").tag("")
                        ForEach(projects) { project in
                            let duplicate = projects.contains { $0.name == project.name && $0.id != project.id }
                            Text(duplicate ? "\(project.name)（\(project.id)）" : project.name).tag(project.id)
                        }
                    }
                    .labelsHidden()
                    .disabled(meeting.busy || meeting.loadingProjects || projects.isEmpty)
                    if meeting.loadingProjects {
                        Image(systemName: "arrow.clockwise")
                            .symbolEffect(.rotate, isActive: !reduced)
                            .accessibilityLabel("プロジェクトを取得中")
                    } else {
                        Button { meeting.loadProjects() } label: {
                            Label("プロジェクトを再取得", systemImage: "arrow.clockwise")
                                .labelStyle(.iconOnly)
                        }
                        .disabled(meeting.busy)
                    }
                }
            }
        }
    }

    private func setupField(_ title: String, icon: String, @ViewBuilder field: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).fontWeight(.medium)
            HStack {
                Image(systemName: icon).foregroundStyle(.tint)
                field().frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.borderless).padding(.horizontal, 12).frame(height: 48)
                .background(MeetingStyle.paper, in: .rect(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).stroke(.quaternary) }
        }
    }

    private var startButton: some View {
        Button {
            meeting.start(resuming: resumeTarget?.id)
            if meeting.busy { resumeTarget = nil }
        } label: {
            Label(resumeTarget == nil ? "会議を開始" : "会議を再開", systemImage: "play.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(MeetingActionStyle(height: 48))
        .disabled(meeting.busy || meeting.browserID == nil || (meeting.loadingProjects && !meeting.projectID.isEmpty))
    }

    @ViewBuilder private var problems: some View {
        if loadFailed { Text("履歴を読み込めませんでした。") }
        if meeting.saveFailed { Text("履歴を保存できませんでした。必要な回答をコピーしてください。") }
        if let error = meeting.problem {
            Text(error).foregroundStyle(.secondary).padding(8)
            if meeting.needsScreenPermission {
                Button("画面とシステムオーディオ収録を開く") { settings("Privacy_ScreenCapture") }
            }
        }
    }

    private func settings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { openURL(url) }
    }

    @ViewBuilder private func liveBar(narrow: Bool) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: narrow ? 8 : 12) {
                Button { go(active) } label: {
                    Label(meeting.phase == .running ? "記録中" : meeting.status, systemImage: "record.circle")
                        .foregroundStyle(meeting.phase == .running ? Color.green : .secondary).fontWeight(.semibold)
                        .contentTransition(.opacity).motion(meeting.status)
                }.buttonStyle(.plain).help("進行中の会議に戻る").layoutPriority(1)
                if !narrow {
                    Divider().frame(height: 24)
                    Text(meeting.current.projectName ?? "未所属の会議").font(.headline).lineLimit(1)
                    if meeting.phase == .running { elapsed }
                }
                Spacer(minLength: 0)
                if unread > 0 && (destination != active || compactInfo || compactMenu) {
                    Button("新着 \(unread)") { go(active) }
                        .contentTransition(.numericText()).motion(unread)
                }
                if !narrow && meeting.phase == .running { audioControls }
                if meeting.phase == .running {
                    Button("一時停止") { meeting.stop(as: .paused) }.fixedSize()
                }
                Button(role: .destructive) { meeting.stop(as: .ended) } label: {
                    Label(meeting.phase == .starting ? "キャンセル" : "会議を終了", systemImage: "stop.fill")
                        .foregroundStyle(.red).padding(.horizontal, narrow ? 8 : 16).frame(height: 40)
                        .background(.red.opacity(0.09), in: .rect(cornerRadius: 8))
                }.buttonStyle(.plain).fixedSize().disabled(meeting.phase == .stopping)
            }
            if meeting.phase == .running {
                if narrow { HStack(spacing: 8) { elapsed; Spacer(minLength: 0); audioControls } }
                if meeting.microphoneUnknown {
                    HStack {
                        Text("Meet のマイク状態を確認できません").font(.caption)
                        Button("アクセシビリティ") { settings("Privacy_Accessibility") }.buttonStyle(.link)
                    }
                }
                if meeting.microphoneProblem {
                    Button("マイクのアクセス権を確認") { settings("Privacy_Microphone") }
                }
                if meeting.status.contains("失敗") || meeting.status.contains("続けています") {
                    Text(meeting.status).font(.caption)
                }
            }
            problems
        }.padding(12).motion(unread > 0).motion(meeting.microphone).motion(meeting.phase)
        Divider()
    }

    @ViewBuilder private var elapsed: some View {
        if let start = meeting.recordingStart {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(start.duration(to: .now).formatted(.time(pattern: .hourMinuteSecond)))
                    .font(.callout.monospacedDigit()).fixedSize()
                    .accessibilityLabel("今回の記録時間").accessibilityIdentifier("recording.elapsed")
                    .help("今回の記録時間（会議開始 " + meeting.current.started.formatted(date: .omitted, time: .shortened) + "）")
            }
        }
    }

    @ViewBuilder private var audioControls: some View {
        Text(meeting.browsers.first { $0.id == meeting.browserID }?.name ?? "ブラウザ").lineLimit(1)
        AudioWaveform(meter: meeting.audioMeter, height: 26, barWidth: 2, spacing: 1)
        Spacer(minLength: 0)
        if destination != active || compactMenu || compactInfo, let ask = meeting.ask {
            AskButton(ask: ask).labelStyle(.iconOnly)
        }
        Group {
            if meeting.microphone {
                Label("自分と相手", systemImage: "mic.fill")
            } else if meeting.microphoneMuted {
                Label("自分はミュート", systemImage: "mic.slash")
            } else if meeting.microphoneUnknown || meeting.microphoneProblem {
                Label("相手のみ", systemImage: "exclamationmark.triangle").foregroundStyle(MeetingStyle.amber)
            } else {
                Label("マイク準備中", systemImage: "mic")
            }
        }.font(.caption.weight(.medium)).fixedSize().accessibilityIdentifier("recording.input")
    }

    private var decisions: some View {
        VStack(alignment: .leading, spacing: 18) {
            if meeting.busy, let list = meeting.clarifications {
                ClarificationStrip(list: list, compact: false)
                if let point = list.open.first {
                    Text(point.question).lineLimit(3).foregroundStyle(.secondary)
                }
                Divider()
            }
            HStack {
                Text("決定・宿題").font(meeting.busy ? .title3.bold() : MeetingStyle.title)
                if !meeting.busy { Text("\(meeting.items.count)件").foregroundStyle(.secondary) }
                Spacer()
                if meeting.busy, let list = meeting.followUps {
                    Button("未確認 \(list.pending.count)件") { meeting.reviewingFollowUps = true }
                        .buttonStyle(.link)
                }
                if !meeting.busy && !meeting.items.isEmpty {
                    Button("コピー", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(meeting.items.map(\.summary).joined(separator: "\n\n"), forType: .string)
                    }.buttonStyle(MeetingActionStyle(primary: false))
                }
            }
            if let list = meeting.followUps {
                if list.failed || list.missing { Text("抽出できなかった区間があります。").font(.caption) }
                if meeting.busy {
                    ForEach(list.pending) { draft in
                        MeetingItem(item: draft.item, pending: true)
                    }
                }
                if !meeting.busy && !list.pending.isEmpty {
                    Button { meeting.reviewingFollowUps = true } label: {
                        Text("決定・宿題を確認  (未確認 \(list.pending.count)件)").frame(maxWidth: .infinity)
                    }.buttonStyle(MeetingActionStyle(primary: false))
                }
            }
            ForEach(meeting.items) { item in
                MeetingItem(item: item, pending: false, meeting: meeting)
            }
            if meeting.items.isEmpty && !meeting.hasPending {
                Text("決定・宿題はありません").foregroundStyle(.secondary)
            }
            if meeting.busy && meeting.followUps != nil {
                Button { meeting.reviewingFollowUps = true } label: {
                    Text("決定・宿題を確認").foregroundStyle(.tint).frame(maxWidth: .infinity)
                }.buttonStyle(MeetingActionStyle(primary: false))
            }
            if !meeting.busy, let list = meeting.clarifications {
                Divider()
                ClarificationStrip(list: list, compact: false)
                Text("確認ポイントは履歴に残りません。次の開始・再開、履歴削除、アプリ終了で消えます。").font(.caption)
            }
            if let context = meeting.context { ContextReviewButton(meeting: meeting, context: context) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var information: some View {
        VStack {
            Picker("表示内容", selection: $tab) {
                Text("会議情報").tag(0)
                Text("資料").tag(1)
                Text("用語").tag(2)
            }.pickerStyle(.segmented).labelsHidden().controlSize(.large).padding(20)
            ZStack(alignment: .top) {
                ScrollView { decisions.padding(20) }.opacity(tab == 0 ? 1 : 0).allowsHitTesting(tab == 0).accessibilityHidden(tab != 0)
                KnowledgeSearch(knowledge: meeting.knowledge).opacity(tab == 1 ? 1 : 0)
                    .allowsHitTesting(tab == 1).accessibilityHidden(tab != 1)
                if tab == 2 {
                    VStack {
                        GlossaryStrip(glossary: meeting.glossary)
                        Button("用語辞書を開く") { showingTerms = true }
                    }
                }
            }
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).motion(tab).background(MeetingStyle.wash)
    }

    private var review: some View {
        VStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack { reviewTitle; Spacer(); reviewActions }
                VStack(alignment: .leading, spacing: 12) { reviewTitle; reviewActions }
            }.padding(.horizontal)
            if meeting.hasPending {
                Button("未確認の決定・宿題を確認") { meeting.reviewingFollowUps = true }
            }
            ArchiveTabs(meeting: meeting, record: meeting.current, question: nil) {
                decisions
            }
        }.padding(.top).id(meeting.current.id)
    }

    private var reviewTitle: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("会議の振り返り").font(.system(size: 27, weight: .bold))
            Text(name(meeting.current)).foregroundStyle(.secondary)
        }
    }

    private var reviewActions: some View {
        HStack(spacing: 12) {
            Button("ホームに戻る", systemImage: "house") { go(.home) }
                .buttonStyle(MeetingActionStyle(primary: false))
            if records.contains(where: { $0.id == meeting.current.id }) || !meeting.current.questions.isEmpty || !meeting.items.isEmpty {
                Button("会議を再開", systemImage: "play.fill") { prepare(meeting.current) }
                    .buttonStyle(MeetingActionStyle()).disabled(meeting.saveFailed)
            }
        }
    }

}

private extension Destination {
    var recordID: UUID? {
        if case .record(let id) = self { return id }
        return nil
    }
}

private struct Transcript: View {
    let meeting: Meeting
    let showPoints: Bool
    @Binding var seen: Int
    @Binding var entries: [TranscriptEntry]
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ViewState private var following = true
    @ViewState private var moving = false
    @FocusState private var focusedRow: UUID?
    @ViewState private var seenPoints = Set<Int>()

    private func syncEntries() {
        let questions = meeting.current.questions.map { TranscriptEntry.question($0.id) }
        let points = (meeting.clarifications?.points ?? []).map { TranscriptEntry.point($0.id) }
        let available = Set(questions + points)
        entries.removeAll { !available.contains($0) }
        let existing = Set(entries)
        entries.append(contentsOf: (questions + points).filter { !existing.contains($0) })
    }

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        let rows = meeting.current.questions
        let points = meeting.clarifications?.points ?? []
        ScrollViewReader { reader in
            VStack(spacing: 0) {
            HStack {
                Text("質問と回答").font(MeetingStyle.title)
                Spacer()
                if let ask = meeting.ask {
                    AskButton(ask: ask).buttonStyle(MeetingActionStyle())
                }
            }.padding(.horizontal, 24).padding(.vertical, 18)
            if showPoints, let list = meeting.clarifications {
                ClarificationStrip(list: list, compact: false)
                    .padding(.horizontal, 20).padding(.vertical, 10)
                Divider()
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(entries, id: \.self) { entry in
                        switch entry {
                        case .question(let id):
                        if let row = rows.first(where: { $0.id == id }) {
                        if meeting.resumed && rows.dropFirst(meeting.previousCount).first?.id == row.id { boundary }
                        QuestionCard(row: row, latest: row.id == rows.last?.id, retry: meeting.retryAction(for: row))
                            .focused($focusedRow, equals: row.id).transition(Motion.arrival)
                        }
                        case .point(let id):
                        if let list = meeting.clarifications, let point = points.first(where: { $0.id == id }) {
                            ClarificationCard(list: list, point: point).transition(Motion.arrival)
                        }
                        }
                    }
                    if meeting.resumed && rows.count == meeting.previousCount { boundary }
                    Color.clear.frame(height: 1).id("end")
                }.frame(maxWidth: 740).padding(.horizontal, 24).padding(.vertical, 8).frame(maxWidth: .infinity)
            }
            .overlay { if rows.isEmpty && points.isEmpty { MeetingStandby(phase: meeting.phase, meter: meeting.audioMeter) } }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .motion(rows.count, Motion.layout)
            .onScrollPhaseChange { _, phase in moving = phase.isScrolling && phase != .animating }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height - geometry.visibleRect.maxY < 28
            } action: { _, bottom in
                if moving || bottom { following = bottom }
                if bottom { seen = rows.count; seenPoints = Set(points.map(\.id)) }
            }
            .onChange(of: rows.map { $0.result != nil }, initial: true) { _, _ in
                if following && focusedRow == nil {
                    withAnimation(reduced || seen == 0 ? nil : Motion.layout) {
                        reader.scrollTo("end", anchor: .bottom)
                    }
                    seen = rows.count
                }
            }
            .onChange(of: rows.map(\.id), initial: true) { _, _ in syncEntries() }
            .onChange(of: points.map(\.id), initial: true) { _, _ in
                syncEntries()
                if following && focusedRow == nil {
                    withAnimation(reduced ? nil : Motion.layout) { reader.scrollTo("end", anchor: .bottom) }
                    seenPoints = Set(points.map(\.id))
                }
            }
            .overlay(alignment: .bottom) {
                let unreadPoints = points.filter { !seenPoints.contains($0.id) }.count
                let unreadTotal = max(0, rows.count - seen) + unreadPoints
                if !following || (focusedRow != nil && unreadTotal > 0) {
                    Button(unreadTotal > 0 ? "新着 \(unreadTotal)件" : "最新へ", systemImage: "arrow.down") {
                        focusedRow = nil
                        following = true
                        seen = rows.count
                        seenPoints = Set(points.map(\.id))
                        withAnimation(reduced ? nil : Motion.layout) { reader.scrollTo("end", anchor: .bottom) }
                    }.buttonStyle(.borderedProminent).padding()
                        .contentTransition(.numericText()).motion(rows.count)
                        .transition(Motion.arrival)
                }
            }
            .motion(!following || focusedRow != nil)
            }
        }.background(MeetingStyle.paper)
    }

    private var boundary: some View {
        Text("ここから再開").font(.caption).frame(maxWidth: .infinity)
            .foregroundStyle(.secondary)
    }
}
