import AppKit
import MeetDocsCore
import Observation
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

@Observable @MainActor
final class AnswerPins {
    private let history: HistoryStore
    private(set) var ids: [UUID] = []
    private(set) var loadFailed = false

    init(history: HistoryStore = HistoryStore()) {
        self.history = history
        reload()
    }

    func reload() {
        do {
            ids = try history.pinnedQuestionIDs()
            loadFailed = false
        } catch {
            ids = []
            loadFailed = true
        }
    }

    func toggle(_ id: UUID) throws {
        if loadFailed { reload() }
        guard !loadFailed else { throw CocoaError(.fileReadUnknown) }
        let pinned = !ids.contains(id)
        try history.setPinned(pinned, for: id)
        if pinned { ids.insert(id, at: 0) }
        else { ids.removeAll { $0 == id } }
    }
}

struct AnswerContent: View {
    let row: QuestionRow
    var highlighted = false
    @Environment(AnswerPins.self) private var pins
    @ViewState private var editing = false
    @ViewState private var copied = false
    @ViewState private var pinError = false
    @ViewState private var copyError = false

    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Group { answerBody }
            .motion(row.result != nil)
            .motion(pinError || copyError)
    }

    @ViewBuilder private var answerBody: some View {
        switch row.result {
        case let .success(answer):
            VStack(alignment: .leading, spacing: 8) {
                if highlighted {
                    let parts = answer.summary.split(separator: "。", maxSplits: 1, omittingEmptySubsequences: false)
                    let lead = String(parts[0]) + (parts.count > 1 ? "。" : "")
                    let rest = String(parts.dropFirst().first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let headline = Text(lead).font(.system(size: 16, weight: .semibold))
                    let detail = Text(rest.isEmpty ? "" : "\n" + rest).font(.system(size: 14))
                    Text("\(headline)\(detail)")
                        .lineSpacing(5).textSelection(.enabled)
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .background(MeetingStyle.soft, in: .rect(cornerRadius: 12))
                } else {
                    Text(answer.summary).textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    if let source = answer.source {
                        Link(destination: source.url) {
                            Label(source.title, systemImage: "arrow.up.right")
                                .lineLimit(2)
                        }
                    } else {
                        Text("Web 検索なし").foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    pinButton
                    copyMenu(answer)
                }
                .font(.caption)
                .controlSize(.small)
                .transition(.opacity.animation(reduced ? nil : Motion.change.delay(0.06)))
                if pinError {
                    Text("ピンを更新できませんでした。履歴の保存状態を確認してください。").font(.caption)
                }
                if copyError { Text("コピーできませんでした。").font(.caption) }
            }
            .sheet(isPresented: $editing) {
                AnswerEditor(answer: answer, question: row.text) { text in
                    copy(text)
                    return copied
                }
            }
        case let .failure(reason):
            Text(reason.message).foregroundStyle(.secondary)
        case nil:
            HStack(spacing: 8) {
                SearchDots()
                Text(row.stage?.label ?? SearchStage.queued.label).contentTransition(.opacity).motion(row.stage?.label)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private var pinButton: some View {
        let pinned = pins.ids.contains(row.id)
        let title = pinned ? "ピン留めを解除" : "ピン留め"
        return Button(title, systemImage: pinned ? "pin.fill" : "pin") {
            do {
                try pins.toggle(row.id)
                pinError = false
            } catch {
                pinError = true
            }
        }
        .labelStyle(.iconOnly)
        .contentTransition(.symbolEffect(.replace))
        .symbolEffect(.bounce.down, value: !reduced && pinned)
        .motion(pinned, Motion.feedback)
        .help(title)
        .fixedSize()
    }

    private func copyMenu(_ answer: Answer) -> some View {
        let draft = AnswerCopy(answer: answer, question: row.text)
        return Menu {
            Button("回答のみ") {
                var bodyOnly = draft
                bodyOnly.includeSource = false
                copy(bodyOnly.text)
            }
            Button("出典付き") { copy(draft.text) }
                .disabled(answer.source == nil)
            Divider()
            Button("編集してコピー…") { editing = true }
        } label: {
            if copied {
                Label("コピーしました", systemImage: "checkmark").labelStyle(.iconOnly)
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
            } else {
                Text("コピー")
            }
        } primaryAction: {
            copy(draft.text)
        }
        .fixedSize()
        .frame(minWidth: 64)
        .motion(copied)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }

    static func copy(_ answer: Answer, question: String) -> Bool {
        write(AnswerCopy(answer: answer, question: question).text)
    }

    private func copy(_ text: String) {
        copied = Self.write(text)
        copyError = !copied
    }

    private static func write(_ text: String) -> Bool {
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        return clipboard.setString(text, forType: .string)
    }
}

private struct AnswerEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var draft: AnswerCopy
    @ViewState private var failed = false
    let hasSource: Bool
    let copy: (String) -> Bool

    init(answer: Answer, question: String, copy: @escaping (String) -> Bool) {
        _draft = ViewState(initialValue: AnswerCopy(answer: answer, question: question))
        hasSource = answer.source != nil
        self.copy = copy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(draft.isInferred ? "推定した質問を編集" : "編集してコピー").font(.headline)
                Spacer()
                Button("元に戻す") { draft.body = draft.original }
                    .disabled(draft.body == draft.original)
            }
            TextEditor(text: $draft.body)
                .frame(height: 90)
                .accessibilityLabel("コピーする文章")
            if hasSource { Toggle("出典を付ける", isOn: $draft.includeSource) }
            Text("プレビュー").font(.subheadline).foregroundStyle(.secondary)
            ScrollView {
                Text(draft.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 100)
            HStack {
                if failed { Text("コピーできませんでした。").font(.caption) }
                Spacer()
                Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("コピー") {
                    if copy(draft.text) { dismiss() }
                    else { failed = true }
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
