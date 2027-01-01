import AppKit
import MeetDocsCore
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

struct ClarificationStrip: View {
    let list: Clarifications
    let compact: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ViewState private var showing = false

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        let open = list.open
        let important = open.filter { $0.priority == .high }
        VStack(alignment: .leading, spacing: 6) {
            if !compact || !open.isEmpty {
                Button {
                    showing = true
                } label: {
                    HStack {
                        Label("確認ポイント", systemImage: "questionmark.bubble")
                            .symbolEffect(.bounce, value: reduced ? nil : open.last?.id)
                        Spacer()
                        if list.missing || list.problem != nil { Image(systemName: "exclamationmark.triangle") }
                        if !important.isEmpty { Text("重要 \(important.count)件").foregroundStyle(.red) }
                        Text("未解決 \(open.count)件").foregroundStyle(MeetingStyle.amber)
                        Image(systemName: "chevron.right")
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if compact, let point = important.first {
                Text("\(point.kind.rawValue)  ·  \(point.question)").font(.headline).lineLimit(2)
                Text("「\(point.evidence.quote)」").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                HStack {
                    Button("詳細") { showing = true }
                    Spacer()
                    PointActions(list: list, point: point)
                }.controlSize(.small)
                Divider()
            }
        }
        .motion(open.map(\.id))
        .sheet(isPresented: $showing) { ClarificationReview(list: list) }
    }
}

struct PointActions: View {
    let list: Clarifications
    let point: ClarificationPoint

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        if point.state == .open {
            Button("解決済み") { list.mark(point.id, as: .manual) }
            Button("不要") { list.mark(point.id, as: .dismissed) }
        } else {
            Button("未解決に戻す") { list.mark(point.id, as: .open) }
        }
    }
}

struct ClarificationCard: View {
    let list: Clarifications
    let point: ClarificationPoint
    @ViewState private var details = false

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("確認ポイント · AI の提案", systemImage: "questionmark.bubble.fill")
                    .font(.caption.weight(.semibold)).foregroundStyle(MeetingStyle.amber)
                Spacer()
                Text(point.evidence.time, style: .time).font(.caption).foregroundStyle(.secondary)
                Text(point.state == .open ? point.kind.rawValue : point.state.rawValue)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(point.question).font(.system(size: 16, weight: .semibold)).textSelection(.enabled)
            if details { Text(point.reason).foregroundStyle(.secondary).textSelection(.enabled) }
            Text("発言  「\(point.evidence.quote)」")
                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            HStack {
                Button(details ? "詳細を閉じる" : "詳細を見る") { details.toggle() }.buttonStyle(.link)
                Button("質問をコピー", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(point.question, forType: .string)
                }.labelStyle(.iconOnly).help("質問をコピー")
                Spacer()
                PointActions(list: list, point: point)
            }.controlSize(.small)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.07), in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).stroke(.orange.opacity(0.32)) }
    }
}

private struct ClarificationReview: View {
    let list: Clarifications
    @Environment(\.dismiss) private var dismiss
    @ViewState private var tab = 0

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        let resolved = list.points.filter { $0.state == .automatic || $0.state == .manual }
        let ignored = list.points.filter { $0.state == .dismissed }
        let rows = [list.open, resolved, ignored][tab]
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("確認ポイント").font(.title2.bold())
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("状態", selection: $tab) {
                Text("未解決 \(list.open.count)").tag(0)
                Label("解決済み \(resolved.count)", systemImage: "checkmark.circle").tag(1)
                Text("不要 \(ignored.count)").tag(2)
            }.pickerStyle(.segmented).labelsHidden()
            if let problem = list.problem { Label(problem, systemImage: "exclamationmark.triangle") }
            if list.missing { Label("分析できなかった発言があります。", systemImage: "exclamationmark.triangle") }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(rows) { point in card(point).transition(Motion.arrival) }
                }.padding(2)
            }
            .overlay {
                if rows.isEmpty { Text("該当する確認ポイントはありません").foregroundStyle(.secondary) }
            }
            .id(tab)
            .motion(rows.map(\.id), Motion.layout)
        }.padding(18).frame(width: 480, height: 490)
    }

    private func card(_ point: ClarificationPoint) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("重要度 \(point.priority.rawValue)")
                        .foregroundStyle(point.priority == .high ? Color.red : point.priority == .medium ? .orange : .secondary)
                    Text(point.kind.rawValue)
                    Spacer()
                    if point.state == .manual || point.state == .automatic {
                        Label(point.state.rawValue, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else if point.state != .open { Text(point.state.rawValue) }
                }.font(.caption.bold())
                Text(point.question).font(.headline)
                Text(point.reason)
                evidence("発言", point.evidence)
                if let answer = point.answer { evidence("解決の根拠", answer) }
                HStack {
                    Button("質問をコピー") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(point.question, forType: .string)
                    }
                    Spacer()
                    PointActions(list: list, point: point)
                }
            }.textSelection(.enabled).padding(6)
        }
    }

    private func evidence(_ label: String, _ source: ClarificationPoint.Evidence) -> some View {
        Text("\(label)  \(source.time.formatted(date: .omitted, time: .standard))  「\(source.quote)」")
            .font(.callout).foregroundStyle(.secondary)
    }
}
