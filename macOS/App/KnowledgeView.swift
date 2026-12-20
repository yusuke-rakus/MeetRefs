import AppKit
import MeetDocsCore
import SwiftUI
import UniformTypeIdentifiers

private typealias ViewState<Value> = SwiftUI.State<Value>

struct KnowledgeControls: View {
    let meeting: Meeting
    @ViewState private var showing = false
    private var knowledge: ProjectKnowledge { meeting.knowledge }

    var body: some View {
        if meeting.phase == .running {
            Button("資料を検索", systemImage: "doc.text.magnifyingglass") { showing = true }
                .sheet(isPresented: $showing) { KnowledgeSearch(knowledge: knowledge) }
        } else if !meeting.busy, let project = meeting.selectedProject {
            HStack {
                Button("参照資料を追加", systemImage: "doc.badge.plus") {
                    let panel = NSOpenPanel()
                    panel.directoryURL = project.roots.first
                    panel.allowedContentTypes = ["md", "markdown", "txt"].compactMap { UTType(filenameExtension: $0) }
                    panel.allowsMultipleSelection = true
                    panel.resolvesAliases = false
                    panel.message = "プロジェクト内の Markdown またはテキストを選択してください。"
                    if panel.runModal() == .OK, meeting.selectedProject?.id == project.id {
                        knowledge.add(panel.urls, project: project)
                    }
                }.disabled(meeting.loadingProjects)
                Text("\(knowledge.documents.count) 件").foregroundStyle(.secondary)
            }
            DocumentList(knowledge: knowledge)
            if !knowledge.message.isEmpty { Text(knowledge.message).font(.caption) }
        }
    }
}

private struct DocumentList: View {
    let knowledge: ProjectKnowledge

    var body: some View {
        if !knowledge.documents.isEmpty {
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(knowledge.documents) { document in
                        HStack {
                            Text(verbatim: document.path).lineLimit(1).truncationMode(.middle)
                                .help(document.root.path + "/" + document.path)
                            Spacer()
                            Button("資料を外す", systemImage: "xmark.circle") { knowledge.remove(document.id) }
                                .labelStyle(.iconOnly).buttonStyle(.borderless)
                                .help("資料を外す")
                        }.frame(height: 20)
                    }
                }
            }
            .font(.callout)
            .frame(height: CGFloat(min(3, knowledge.documents.count) * 24))
        }
    }
}

private struct KnowledgeSearch: View {
    @Bindable var knowledge: ProjectKnowledge
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if knowledge.source != nil {
                    Button("検索結果に戻る") { knowledge.closeSource() }
                }
                Text("資料を検索").font(.title2.bold())
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let source = knowledge.source {
                Text(location(source.hit)).font(.headline)
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(source.lines.indices, id: \.self) { index in
                                HStack(alignment: .top) {
                                    Text(String(index + 1)).foregroundStyle(.secondary).frame(width: 56, alignment: .trailing)
                                    Text(verbatim: source.lines[index]).textSelection(.enabled)
                                }
                                .font(.system(.callout, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(source.hit.lines.contains(index + 1) ? Color.accentColor.opacity(0.16) : .clear)
                                .id(index)
                            }
                        }
                    }
                    .onAppear { reader.scrollTo(source.hit.lines.lowerBound - 1, anchor: .top) }
                }
            } else if knowledge.documents.isEmpty {
                ContentUnavailableView("参照資料が未指定です", systemImage: "doc",
                    description: Text("会議を開始する前にプロジェクトを選び、資料を追加してください。"))
            } else {
                DocumentList(knowledge: knowledge)
                HStack {
                    TextField("選択した資料内の語句", text: $knowledge.query)
                        .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                        .onSubmit { knowledge.search() }
                    if knowledge.busy { ProgressView().controlSize(.small) }
                    Button("検索") { knowledge.search() }.buttonStyle(.borderedProminent)
                        .disabled(knowledge.busy || knowledge.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if !knowledge.message.isEmpty { Text(knowledge.message).foregroundStyle(.secondary) }
                        ForEach(knowledge.hits) { hit in
                            Button { knowledge.open(hit.id) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: hit.heading.isEmpty ? hit.document.path : hit.heading).font(.headline)
                                    if !hit.excerpt.isEmpty { Text(verbatim: hit.excerpt).lineLimit(3) }
                                    Label(location(hit), systemImage: "doc.text").font(.caption).foregroundStyle(.tint)
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(knowledge.busy)
                            Divider()
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(20).frame(width: 520, height: 500, alignment: .topLeading)
        .onDisappear { knowledge.closeSource() }
    }

    private func location(_ hit: KnowledgeHit) -> String {
        "\(hit.document.path)　\(hit.lines.lowerBound)〜\(hit.lines.upperBound) 行"
    }
}
