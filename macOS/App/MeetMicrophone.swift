import ApplicationServices
import Foundation
import MeetDocsCore

// Keep AX IPC off the audio queue and the main actor. Never operate Chrome controls.
actor MeetMicrophone {
    private let application: AXUIElement
    private var boundPath: String?
    private var cached: (page: AXUIElement, mic: AXUIElement, leave: AXUIElement)?

    init(pid: pid_t) {
        application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.12)
    }

    private func value<T>(_ element: AXUIElement, _ name: String) -> T? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result as? T
    }

    private func label(_ button: AXUIElement) -> String {
        let description: String? = value(button, "AXDescription")
        let title: String? = value(button, "AXTitle")
        return (description?.isEmpty == false ? description : title) ?? ""
    }

    private func path(_ page: AXUIElement) -> String? {
        guard let url: URL = value(page, "AXURL"), url.scheme == "https", url.host == "meet.google.com",
            url.path.range(of: "^/[a-z]{3}-[a-z]{4}-[a-z]{3}$", options: .regularExpression) != nil
        else { return nil }
        return url.path
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] {
        value(element, "AXChildren") ?? []
    }

    private func leaveButton(_ button: AXUIElement) -> Bool {
        let name = label(button)
        return ["通話から退出", "通話を終了", "退出する", "Leave call"].contains { name.hasPrefix($0) }
    }

    func read() -> Bool? {
        guard AXIsProcessTrusted() else {
            cached = nil
            return nil
        }
        let start = ContinuousClock.now
        var stack: [AXUIElement] = value(application, "AXWindows") ?? []
        var pages = [AXUIElement]()
        var budget = 1600
        while let element = stack.popLast() {
            budget -= 1
            guard budget > 0, start.duration(to: .now) < .milliseconds(400) else { return nil }
            let role: String? = value(element, "AXRole")
            if role == "AXWebArea" {
                if path(element) != nil { pages.append(element) }
            } else if role != "AXToolbar" && role != "AXTabGroup" {
                stack += children(element)
            }
        }
        guard pages.count == 1, let page = pages.first, let path = path(page),
            boundPath == nil || boundPath == path
        else {
            cached = nil
            return nil
        }
        if let cached, CFEqual(cached.page, page), leaveButton(cached.leave),
            let state = MeetMicLabel.enabled(label(cached.mic))
        {
            return state
        }
        cached = nil
        stack = children(page)
        var mic: AXUIElement?
        var leave: AXUIElement?
        while let element = stack.popLast() {
            budget -= 1
            guard budget > 0, start.duration(to: .now) < .milliseconds(600) else { return nil }
            let role: String? = value(element, "AXRole")
            if role == "AXButton" {
                if leaveButton(element) { leave = element }
                if MeetMicLabel.enabled(label(element)) != nil { mic = element }
            } else if role != "AXWebArea" {
                stack += children(element)
            }
        }
        guard let mic, let leave else { return nil }
        boundPath = path
        cached = (page, mic, leave)
        return MeetMicLabel.enabled(label(mic))
    }
}
