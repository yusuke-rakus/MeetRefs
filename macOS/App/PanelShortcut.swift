import Carbon.HIToolbox
import SwiftUI

enum PanelShortcut: String, CaseIterable {
    case m = "M", j = "J", k = "K", off = ""

    static let preference = "AnswerPanelShortcut"
    var label: String { self == .off ? "なし" : "⌃⌥⌘" + rawValue }

    fileprivate var keyCode: Int? {
        switch self {
        case .m: kVK_ANSI_M
        case .j: kVK_ANSI_J
        case .k: kVK_ANSI_K
        case .off: nil
        }
    }
}

struct AnswerPanelSettings: View {
    @AppStorage(PanelShortcut.preference) private var shortcut = PanelShortcut.m

    #if DEBUG
    @ObservedObject private var injection = HotReload.shared
    #endif

    var body: some View {
        Section {
            Picker("小窓の表示・非表示", selection: $shortcut) {
                ForEach(PanelShortcut.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Text("会議中はほかのアプリからも呼び出せます。変更はすぐに反映されます。画面共有中は小窓が映ることがあります。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Register a single key combination without monitoring the keyboard.
@MainActor
final class PanelHotKey {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init?(_ shortcut: PanelShortcut, action: @escaping () -> Void) {
        self.action = action
        guard let key = shortcut.keyCode else { return nil }
        let target = GetApplicationEventTarget()
        let id = EventHotKeyID(signature: 0x4D446F63, id: 1) // MDoc
        guard RegisterEventHotKey(UInt32(key), UInt32(controlKey | optionKey | cmdKey), id, target,
                                  UInt32(kEventHotKeyExclusive), &hotKey) == noErr else { return nil }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(target, { _, event, context in
            var pressed = EventHotKeyID()
            guard let context,
                  GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed) == noErr,
                  pressed.signature == 0x4D446F63, pressed.id == 1 else { return OSStatus(eventNotHandledErr) }
            let registration = Unmanaged<PanelHotKey>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { registration.action() }
            return noErr
        }, 1, &spec, context, &handler)
        guard status == noErr else { return nil }
    }

    isolated deinit {
        if let handler { RemoveEventHandler(handler) }
        if let hotKey { UnregisterEventHotKey(hotKey) }
    }
}
