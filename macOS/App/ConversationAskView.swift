import MeetDocsCore
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

struct AskButton: View {
    let ask: ConversationAsk
    @ViewState private var showing = false

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        Button("会話に質問", systemImage: "bubble.left.and.text.bubble.right") { showing = true }
            .sheet(isPresented: $showing) { ConversationAskView(ask: ask) }
    }
}

private struct ConversationAskView: View {
    @Bindable var ask: ConversationAsk
    @Environment(\.dismiss) private var dismiss
    @ViewState private var expanded: Int?

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("会話に質問").font(.title2.bold())
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Picker("直近", selection: $ask.seconds) {
                    Text("30秒").tag(30)
                    Text("1分").tag(60)
                    Text("5分").tag(300)
                }
                .pickerStyle(.segmented).frame(width: 220).disabled(ask.busy)
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(ask.available).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if ask.generating {
                HStack {
                    preset("要約", "会話を短く要約してください")
                    preset("簡単に説明", "直前の話題を簡単に説明してください")
                    preset("懸念点", "提案の懸念点を挙げてください")
                    preset("次に聞くこと", "次に聞くことを提案してください")
                }.disabled(ask.busy)
            } else {
                Text("Mac 内で発言を検索します。回答の生成には LM Studio が必要です。")
                    .foregroundStyle(.secondary)
            }
            TextField(ask.generating ? "今の提案で決まったことは？" : "キーワード", text: $ask.draft, axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.roundedBorder).disabled(ask.busy)
                .autocorrectionDisabled()
            HStack {
                if ask.busy {
                    ProgressView().controlSize(.small)
                    Text(ask.progress)
                    Spacer()
                    Button("取り消す") { ask.cancel() }
                } else {
                    Text("\(ask.draft.count) / 300").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(ask.submitted == ask.draft && !ask.submitted.isEmpty ? "再試行" :
                            (ask.generating ? "質問する" : "検索")) {
                        expanded = nil
                        ask.submit()
                    }.buttonStyle(.borderedProminent).disabled(!ask.canSubmit)
                }
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if ask.submitted.isEmpty {
                        Text("質問と回答は会議を停止すると消えます。").foregroundStyle(.secondary)
                    } else {
                        Text(ask.submitted).font(.headline)
                        Text(ask.coverage).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        if !ask.notice.isEmpty { Text(ask.notice) }
                        ForEach(ask.parts.indices, id: \.self) { index in
                            result(ask.parts[index])
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
        }
        .padding(20).frame(width: 560, height: 530)
    }

    private func preset(_ title: String, _ prompt: String) -> some View {
        Button(title) { ask.draft = prompt }
    }

    @ViewBuilder private func result(_ part: ConversationAsk.Part) -> some View {
        Text("会話で確認できたこと").font(.headline)
        ForEach(part.ids, id: \.self) { id in
            if let source = ask.source(id) {
                HStack(alignment: .top) {
                    Button(source.time) { expanded = expanded == id ? nil : id }
                        .buttonStyle(.link).monospacedDigit()
                        .popover(isPresented: Binding(get: { expanded == id }, set: { if !$0 { expanded = nil } })) {
                            ScrollView {
                                if let current = ask.source(id) {
                                    Text(current.text).textSelection(.enabled).padding()
                                } else {
                                    Text("発言の参照期限が切れました")
                                }
                            }.frame(width: 340).frame(maxHeight: 220)
                        }
                    Text(source.text).lineLimit(2)
                }
            } else {
                Text("発言の参照期限が切れました").foregroundStyle(.secondary)
            }
        }
        if !part.advice.isEmpty {
            Text("AI の提案").font(.headline)
            Text(part.advice)
        }
        Divider()
    }
}
