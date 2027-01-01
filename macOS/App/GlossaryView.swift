import MeetDocsCore
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

struct GlossaryStrip: View {
    let glossary: Glossary
    @ViewState private var selection: GlossaryTerm?

    private var headings: [GlossaryTerm] {
        var names = Set<String>()
        return glossary.recent.filter { names.insert($0.name.precomposedStringWithCompatibilityMapping.lowercased()).inserted }
    }

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        HStack(spacing: 10) {
            Text("用語").font(.caption).foregroundStyle(.secondary)
            if glossary.recent.isEmpty {
                Text("登録語が登場するとここに表示します")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(headings) { term in
                            Button(term.name) { selection = term }.transition(Motion.arrival)
                                .controlSize(.small).help(term.meaning)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 36)
        .motion(headings.map(\.id))
        .background(.background)
        .popover(item: $selection) { selected in
            VStack(alignment: .leading, spacing: 12) {
                ForEach(glossary.recent.filter { $0.name.compare(selected.name, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }) { term in
                    TermDescription(term: term)
                    VisibilityActions(glossary: glossary, term: term) { selection = nil }
                }
            }
            .padding().frame(width: 340)
        }
    }
}

private struct TermDescription: View {
    let term: GlossaryTerm

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(term.name).font(.headline).textSelection(.enabled)
                Text(term.personal ? "個人辞書" : "組み込み").font(.caption).foregroundStyle(.secondary)
            }
            if !term.fullName.isEmpty {
                Text(term.fullName).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Text(term.meaning).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}

private struct VisibilityActions: View {
    let glossary: Glossary
    let term: GlossaryTerm
    var close: () -> Void = {}

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        HStack {
            if glossary.hidden(term.id) || glossary.mutedForMeeting(term.id) {
                Button("表示を再開") { glossary.restore(term.id); close() }
            } else {
                if glossary.active {
                    Button("今回は隠す") { glossary.setHidden(term.id, permanently: false); close() }
                }
                Button("今後表示しない") { glossary.setHidden(term.id, permanently: true); close() }
            }
        }
        .controlSize(.small)
    }
}

struct GlossaryLibrary: View {
    @Bindable var glossary: Glossary
    @Environment(\.dismiss) private var dismiss
    private enum Scope { case recent, all, personal, hidden }
    @ViewState private var scope: Scope
    @ViewState private var editing: GlossaryTerm?
    @ViewState private var deleting: GlossaryTerm?
    @ViewState private var filter = ""

    init(glossary: Glossary) {
        self.glossary = glossary
        _scope = ViewState(initialValue: glossary.recent.isEmpty ? .all : .recent)
    }

    private var results: [GlossaryTerm] {
        let items: [GlossaryTerm]
        switch scope {
        case .recent: items = glossary.recent
        case .all: items = glossary.terms
        case .personal: items = glossary.terms.filter(\.personal)
        case .hidden: items = glossary.terms.filter { glossary.hidden($0.id) || glossary.mutedForMeeting($0.id) }
        }
        return filter.isEmpty ? items : items.filter { term in
            term.spellings.contains { $0.localizedStandardContains(filter) }
        }
    }

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("用語").font(.headline)
                Toggle("リアルタイム解説", isOn: $glossary.enabled).toggleStyle(.switch).controlSize(.small)
                Spacer()
                Button("用語を追加", systemImage: "plus") { editing = GlossaryTerm("", "", "") }
                    .accessibilityIdentifier("glossary.add")
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("表示", selection: $scope) {
                Text("今回の会議").tag(Scope.recent)
                Text("すべて").tag(Scope.all)
                Text("個人辞書").tag(Scope.personal)
                Text("非表示").tag(Scope.hidden)
            }.pickerStyle(.segmented).labelsHidden()
            TextField("用語・正式名称・別表記を検索", text: $filter).textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("glossary.search")
            List(results) { term in
                VStack(alignment: .leading, spacing: 8) {
                    TermDescription(term: term)
                    if !term.aliases.isEmpty {
                        Text(term.aliases.joined(separator: "、")).font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        VisibilityActions(glossary: glossary, term: term)
                        Spacer()
                        if term.personal {
                            Button("編集") { editing = term }
                            Button("削除", role: .destructive) { deleting = term }
                        }
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }.padding(.vertical, 6)
            }
            .listStyle(.plain)
            .overlay {
                if results.isEmpty { ContentUnavailableView("該当する用語はありません", systemImage: "book") }
            }
        }
        .padding(18)
        .frame(width: 540, height: 520)
        .sheet(item: $editing) { term in
            TermEditor(term: term) { glossary.save($0); scope = .personal; filter = "" }
        }
        .alert("個人辞書から削除しますか？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { term in
            Button("キャンセル", role: .cancel) {}
            Button("削除", role: .destructive) { glossary.delete(term.id) }
        } message: { term in Text(term.name) }
    }
}

private struct TermEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var term: GlossaryTerm
    @ViewState private var aliases: String
    let save: (GlossaryTerm) -> Void

    init(term: GlossaryTerm, save: @escaping (GlossaryTerm) -> Void) {
        _term = ViewState(initialValue: term)
        _aliases = ViewState(initialValue: term.aliases.joined(separator: "、"))
        self.save = save
    }

    private func clean(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("個人辞書").font(.headline)
            Form {
                TextField("用語", text: $term.name)
                    .accessibilityIdentifier("glossary.name")
                TextField("正式名称", text: $term.fullName, prompt: Text("任意"))
                TextField("別表記", text: $aliases, prompt: Text("読み方や別名を「、」で区切る"))
                TextField("意味", text: $term.meaning, axis: .vertical).lineLimit(3...6)
                    .accessibilityIdentifier("glossary.meaning")
            }
            Text("この Mac に保存します。会議を削除しても個人辞書には残ります。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    term.name = clean(term.name)
                    term.fullName = clean(term.fullName)
                    term.meaning = clean(term.meaning)
                    term.aliases = aliases.components(separatedBy: CharacterSet(charactersIn: "、,，")).map(clean).filter { !$0.isEmpty }
                    save(term)
                    dismiss()
                }
                .disabled(clean(term.name).isEmpty || clean(term.meaning).isEmpty)
                .accessibilityIdentifier("glossary.save")
                .keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 450)
    }
}
