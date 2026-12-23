import MeetDocsCore
import SwiftUI

enum MeetingStyle {
    static let blue = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .init(srgbRed: 0.41, green: 0.65, blue: 1, alpha: 1)
            : .init(srgbRed: 0.137, green: 0.369, blue: 0.906, alpha: 1)
    })
    static let paper = Color(nsColor: .textBackgroundColor)
    static let rail = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .windowBackgroundColor
            : .init(srgbRed: 243.0 / 255, green: 246.0 / 255, blue: 250.0 / 255, alpha: 1)
    })
    static let wash = rail.opacity(0.6)
    static let amber = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .systemOrange
            : .init(srgbRed: 153.0 / 255, green: 85.0 / 255, blue: 11.0 / 255, alpha: 1)
    })
    static let soft = blue.opacity(0.07)
    static let title = Font.system(size: 21, weight: .bold)
}

struct MeetingActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var primary = true
    var height: CGFloat = 38

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(primary ? Color.white : Color.primary)
            .padding(.horizontal, 16).frame(height: height)
            .background(primary ? MeetingStyle.blue : MeetingStyle.paper, in: .rect(cornerRadius: 9))
            .overlay { if !primary { RoundedRectangle(cornerRadius: 9).stroke(.quaternary) } }
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.74 : 1)
            .contentShape(Rectangle())
    }
}

struct MeetingWave: View {
    var body: some View {
        Canvas { context, size in
            for index in 0..<60 {
                let x = Double(index)
                let envelope = pow(sin(x * .pi / 60), 1.3)
                let height = 3 + (size.height - 3) * envelope * (0.18 + 0.82 * abs(sin(x * 0.46) * cos(x * 0.11)))
                let bar = CGRect(x: x * size.width / 60, y: (size.height - height) / 2,
                                 width: size.width / 110, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(MeetingStyle.blue.opacity(0.34)))
            }
        }.frame(maxWidth: 300).frame(height: 60).accessibilityHidden(true)
    }
}

struct RecentMeeting: View {
    let record: MeetingRecord
    let questions: Int
    let items: Int
    let live: Bool

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: live ? "waveform" : "bubble.left")
                .foregroundStyle(live ? Color.green : .secondary)
                .frame(width: 38, height: 38)
                .background(MeetingStyle.rail, in: .rect(cornerRadius: 11))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 22) {
                    title.frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)
                    date.fixedSize().frame(minWidth: 216, alignment: .leading)
                    counts.fixedSize().frame(minWidth: 206)
                }
                VStack(alignment: .leading, spacing: 4) { title; date; counts }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").foregroundStyle(.secondary)
        }.padding(.vertical, 15).padding(.horizontal, 4).contentShape(Rectangle())
    }

    private var title: some View {
        Text(record.projectName ?? "未所属の会議").font(.system(size: 15, weight: .medium)).lineLimit(1)
    }

    private var date: some View {
        Text(record.started, format: .dateTime.month().day().weekday().hour().minute())
            .foregroundStyle(.secondary)
    }

    private var counts: some View {
        HStack(spacing: 20) {
            Text("質問  \(questions)件")
            Text("決定・宿題  \(items)件")
        }.monospacedDigit()
    }
}
