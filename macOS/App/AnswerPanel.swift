import AppKit
import Carbon.HIToolbox
import MeetDocsCore
import SwiftUI

extension View {
    func answerPanel(_ panel: AnswerPanel, meeting: Meeting) -> some View {
        modifier(PanelLifecycle(panel: panel, meeting: meeting))
    }
}

private struct PanelLifecycle: ViewModifier {
    let panel: AnswerPanel
    let meeting: Meeting
    @AppStorage(PanelShortcut.preference) private var shortcut = PanelShortcut.m

    func body(content: Content) -> some View {
        content
            .onChange(of: meeting.phase, initial: true) {
                if meeting.phase == .running {
                    panel.register(shortcut, meeting: meeting)
                } else {
                    panel.stop()
                }
            }
            .onChange(of: shortcut) {
                if meeting.phase == .running { panel.register(shortcut, meeting: meeting) }
            }
            .onDisappear { panel.stop() }
    }
}

struct AnswerPanelButton: View {
    let panel: AnswerPanel
    let meeting: Meeting
    @AppStorage(PanelShortcut.preference) private var shortcut = PanelShortcut.m
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var localShortcut: KeyboardShortcut? {
        guard meeting.phase == .running, !panel.shortcutFailed,
              let key = shortcut.rawValue.lowercased().first else { return nil }
        return KeyboardShortcut(KeyEquivalent(key), modifiers: [.control, .option, .command])
    }

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        Button("小窓", systemImage: panel.shortcutFailed ? "exclamationmark.triangle" : "pip") {
            panel.toggle(meeting)
        }
        .symbolEffect(.bounce, value: !reduced && panel.visible)
        .accessibilityIdentifier("answer.panel")
        .keyboardShortcut(localShortcut)
        .disabled(meeting.phase != .running)
        .help(panel.shortcutFailed ? "小窓のキーを登録できません。設定で変更してください。" : "回答の小窓を表示・非表示")
    }
}

@Observable @MainActor
final class AnswerPanel {
    private(set) var shortcutFailed = false
    private(set) var visible = false
    var selection = PanelSelection()
    @ObservationIgnored private var window: AnswerWindow?
    @ObservationIgnored private var hotKey: PanelHotKey?

    fileprivate func register(_ shortcut: PanelShortcut, meeting: Meeting) {
        guard !isUITestApp else { return }
        hotKey = nil
        hotKey = PanelHotKey(shortcut) { [weak self, weak meeting] in
            if let meeting { self?.toggle(meeting) }
        }
        shortcutFailed = shortcut != .off && hotKey == nil
    }

    fileprivate func stop() {
        hotKey = nil
        shortcutFailed = false
        if let sheet = window?.attachedSheet { window?.endSheet(sheet, returnCode: .cancel) }
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        visible = false
        selection = PanelSelection()
    }

    fileprivate func resize(_ height: CGFloat) {
        guard let window else { return }
        var frame = window.frame
        let top = frame.maxY
        frame.size.height = height
        frame.origin.y = max(window.screen?.visibleFrame.minY ?? -CGFloat.infinity, top - frame.height)
        window.setFrame(frame, display: true)
    }

    fileprivate func toggle(_ meeting: Meeting) {
        guard meeting.phase == .running, window?.attachedSheet == nil else { return }
        if let window, window.isVisible {
            visible = false
            window.orderOut(nil)
            return
        }
        let panel = window ?? AnswerWindow(controller: self, meeting: meeting)
        window = panel
        let cursor = NSEvent.mouseLocation
        if let frame = (NSScreen.screens.first { $0.frame.contains(cursor) } ?? NSScreen.main)?.visibleFrame {
            let x = min(cursor.x + 12, frame.maxX - panel.frame.width)
            let y = min(cursor.y - panel.frame.height + 24, frame.maxY - panel.frame.height)
            panel.setFrameOrigin(NSPoint(x: max(x, frame.minX), y: max(y, frame.minY)))
        }
        // Show without making the panel key. Clicking the panel enables its keyboard controls.
        panel.animationBehavior = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .none : .utilityWindow
        panel.orderFrontRegardless()
        visible = true
    }
}

private final class AnswerWindow: NSPanel, NSWindowDelegate {
    private weak var controller: AnswerPanel?
    private weak var meeting: Meeting?
    override var canBecomeKey: Bool { true }

    init(controller: AnswerPanel, meeting: Meeting) {
        self.controller = controller
        self.meeting = meeting
        super.init(contentRect: NSRect(x: 0, y: 0, width: 380, height: 235),
                   styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = "Meet Docs"
        delegate = self
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let content = PanelContent(controller: controller, meeting: meeting)
            .environment(meeting.answerPins)
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        contentView = host
    }

    // Keep the editor's presenting row alive when a question arrives during editing.
    func windowWillBeginSheet(_ notification: Notification) {
        guard let controller, let meeting else { return }
        controller.selection.beginEditing(in: meeting.current.questions)
    }

    func windowDidEndSheet(_ notification: Notification) {
        controller?.selection.endEditing()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleKey(event) || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if !handleKey(event) { super.sendEvent(event) }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, isKeyWindow, attachedSheet == nil,
              let controller, let meeting else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.isEmpty, event.keyCode == kVK_Escape {
            controller.toggle(meeting)
            return true
        }
        if let text = firstResponder as? NSTextView, text.isEditable || text.selectedRange().length > 0 {
            return false
        }
        let rows = meeting.current.questions
        if modifiers.isEmpty, event.specialKey == .leftArrow || event.specialKey == .rightArrow {
            controller.selection.move(by: event.specialKey == .leftArrow ? -1 : 1, in: rows)
            return true
        }
        if modifiers == .command, event.charactersIgnoringModifiers == "c",
           let index = controller.selection.index(in: rows), case .success(let answer) = rows[index].result {
            return AnswerContent.copy(answer, question: rows[index].text)
        }
        return false
    }
}

private struct PanelContent: View {
    let controller: AnswerPanel
    let meeting: Meeting
    @AppStorage("answerPanelMini") private var mini = false

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        let rows = meeting.current.questions
        let index = controller.selection.index(in: rows)
        let priority = meeting.clarifications?.open.first?.priority
        let height: CGFloat = mini ? 144 : 268 + (priority == .high ? 148 : (priority == nil ? 0 : 36))
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button("小窓を閉じる", systemImage: "xmark.circle.fill") { controller.toggle(meeting) }
                    .labelStyle(.iconOnly).foregroundStyle(.secondary)
                Text("Meet Docs").font(.headline)
                Button(mini ? "標準" : "ミニ") { mini.toggle() }
                    .foregroundStyle(MeetingStyle.accent)
                    .accessibilityIdentifier("answer.mode")
                Spacer()
                if let index {
                    if !controller.selection.followsLatest {
                        Button("最新へ") { controller.selection.followLatest() }
                            .foregroundStyle(Color.accentColor)
                    }
                    Button("前の質問", systemImage: "chevron.left") {
                        controller.selection.move(by: -1, in: rows)
                    }
                    .labelStyle(.iconOnly).disabled(index == 0)
                    Text("\(index + 1) / \(rows.count)").font(.caption.monospacedDigit())
                    Button("次の質問", systemImage: "chevron.right") {
                        controller.selection.move(by: 1, in: rows)
                    }
                    .labelStyle(.iconOnly).disabled(index == rows.count - 1)
                }
            }
            .buttonStyle(.plain)
            Divider()
            if !mini {
                if meeting.phase == .running, let ask = meeting.ask { AskButton(ask: ask) }
                if let context = meeting.context { ContextReviewButton(meeting: meeting, context: context) }
                if let list = meeting.clarifications { ClarificationStrip(list: list, compact: true) }
            }
            if let index {
                let row = rows[index]
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if !mini { Text(row.text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
                        AnswerContent(row: row, mini: mini, retry: meeting.retryAction(for: row))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(row.id)
                .scrollBounceBehavior(.basedOnSize)
            } else {
                Label("質問を待っています", systemImage: "waveform")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(12)
        .onChange(of: height, initial: true) { controller.resize(height) }
        .scaleEffect(controller.visible ? 1 : 0.97)
        .motion(controller.visible, Motion.feedback)
        .motion(index)
    }
}
