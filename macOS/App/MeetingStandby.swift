import ImageIO
import SwiftUI

struct MeetingStandby: View {
    let phase: Meeting.Phase
    let meter: AudioMeter

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        VStack(spacing: 12) {
            if phase == .running {
                AudioWaveform(meter: meter, height: 76, barWidth: 6, spacing: 4)
                    .frame(height: 110)
                heading("質問を待っています")
                detail("質問を検知すると、ここに回答を表示します。")
            } else {
                StandbyIllustration()
                if phase == .idle {
                    heading("会議に使うブラウザを選択")
                    detail("Google Meet に参加し、「会議を開始」を押してください。")
                } else if phase == .stopped {
                    heading("検知した質問はありません")
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func heading(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
    }

    private func detail(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineSpacing(4)
            .frame(maxWidth: 245)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct StandbyIllustration: View {
    @Environment(\.colorScheme) private var colorScheme

    private static let artwork: CGImage? = {
        guard let url = Bundle.main.url(forResource: "meeting-standby", withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        // Show the illustration region of the supplied screenshot. The text is native SwiftUI.
        return image.cropping(to: CGRect(x: 103, y: 72, width: 130, height: 115))
    }()

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        Group {
            if let artwork = Self.artwork {
                Image(decorative: artwork, scale: 1)
                    .clipShape(.rect(cornerRadius: 18))
                    .blendMode(colorScheme == .light ? .darken : .normal)
            } else {
                Image(systemName: "folder")
                    .font(.system(size: 58))
                    .foregroundStyle(.tint)
                    .frame(width: 130, height: 115)
            }
        }
        .accessibilityHidden(true)
    }
}

struct AudioWaveform: View {
    let meter: AudioMeter
    let height: CGFloat
    let barWidth: CGFloat
    let spacing: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        let levels = meter.levels
        HStack(spacing: spacing) {
            ForEach(levels.indices, id: \.self) { index in
                let level = CGFloat(levels[index])
                Capsule()
                    .fill(.tint)
                    .frame(width: barWidth, height: barWidth + (height - barWidth) * level)
                    .opacity(0.28 + 0.72 * level)
            }
        }
        .frame(height: height)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: levels)
        .accessibilityHidden(true)
    }
}
