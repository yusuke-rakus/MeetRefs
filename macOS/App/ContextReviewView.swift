import MeetDocsCore
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

struct ContextReviewButton: View {
    let meeting: Meeting
    let context: ContextAssistance
    @ViewState private var showing = false

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        if let first = context.pending.first {
            Button { showing = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                    Text("対象を確認").fontWeight(.medium)
                    if context.pending.count > 1 { Text("（\(context.pending.count)件）") }
                    Text(first.review.question).lineLimit(1).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.accentColor.opacity(0.10))
            .onDisappear { showing = false }
            .sheet(isPresented: $showing) {
                if let item = context.pending.first {
                    ReviewEditor(meeting: meeting, context: context, id: item.id)
                        .id(item.id)
                }
            }
        }
    }
}

private struct ReviewEditor: View {
    let meeting: Meeting
    let context: ContextAssistance
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @ViewState private var draft: String?
    @ViewState private var selected: Int?

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        if let review = context.pending.first(where: { $0.id == id })?.review {
            let topic = draft ?? (review.candidates.count == 1 ? review.candidates[0].topic : "")
            let valid = ContextReview.isValidTopic(topic)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("質問の対象を確認").font(.headline)
                    Spacer()
                    Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                Text(review.question).font(.title3).textSelection(.enabled).lineLimit(4)
                if context.resolving == id {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("直前の発言から候補を探しています…").foregroundStyle(.secondary)
                    }
                }
                if !review.candidates.isEmpty {
                    ForEach(review.candidates, id: \.subject) { candidate in
                        if let turn = review.previous.first(where: { $0.id == candidate.turnID }) {
                            Button {
                                draft = candidate.topic
                                selected = turn.id
                            } label: {
                                HStack {
                                    Image(systemName: topic == candidate.topic ? "checkmark.circle.fill" : "circle")
                                    Text(candidate.subject).fontWeight(.medium)
                                    Text(Self.quote(turn.text, around: candidate.subject))
                                        .foregroundStyle(.secondary).lineLimit(2)
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if let turn = review.previous.first(where: { $0.id == selected }) ?? review.previous.last {
                    HStack {
                        Picker("直前の発言", selection: Binding(get: { turn.id }, set: { selected = $0 })) {
                            ForEach(review.previous.reversed()) { previous in
                                Text(String(previous.text.suffix(45))).lineLimit(1).tag(previous.id)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        Menu("語句を選ぶ") {
                            ForEach(Self.words(turn.text), id: \.self) { word in
                                Button(word) { draft = review.suggestedTopic(subject: word) }
                            }
                        }
                        .fixedSize()
                    }
                    ScrollView {
                        Text(turn.text).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 54)
                    .id(turn.id)
                }
                Divider()
                TextField("Codex に送る語句", text: Binding(get: { topic }, set: { draft = $0 }),
                          prompt: Text("対象と知りたいことを入力"))
                    .textFieldStyle(.roundedBorder)
                Text(!valid && !topic.isEmpty
                     ? "2〜32文字の日本語・英数字・ハイフン・下線が使えます。空白は英数字の間だけです。"
                     : "公開可能な語句だけを入力してください。検索すると、この欄の内容を Codex に送り、質問と回答を履歴に保存します。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("見送る") { context.dismiss(id) }
                    Spacer()
                    Button("確認して検索") { meeting.confirmContext(id, topic: topic) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!valid || meeting.phase != .running)
                }
            }
            .padding(20)
            .frame(width: 500)
        }
    }

    private static func quote(_ text: String, around subject: String) -> String {
        guard let range = text.range(of: subject) else { return "" }
        return "「" + text[..<range.lowerBound].suffix(10) + subject + text[range.upperBound...].prefix(16) + "」"
    }

    private static func words(_ text: String) -> [String] {
        var words: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { word, _, _, stop in
            if let word, ContextReview.isValidTopic(word), !words.contains(word) { words.append(word) }
            stop = words.count >= 30
        }
        return words
    }
}
