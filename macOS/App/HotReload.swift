#if DEBUG
import AppKit
import Combine

/// Let SwiftUI re-evaluate each view without changing its identity or resetting @State.
@MainActor
final class HotReload: ObservableObject {
    static let shared = HotReload()
    private var updates: AnyCancellable?
    private var started = false

    func start() {
        guard !started, let executable = Bundle.main.executableURL,
              executable.path.hasSuffix("/Build/Products/Debug/MeetDocs"),
              ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" else { return }
        started = true
        let app = URL(filePath: "/Applications/InjectionNext.app")
        guard let client = Bundle(url: app.appending(path: "Contents/Resources/macOSInjection.bundle")) else {
            print("Hot reload unavailable: install InjectionNext in /Applications.")
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        // The watcher starts after the first build log has already been written.
        let manifest = executable.deletingLastPathComponent()
            .appending(path: "../../../Logs/Build/LogStoreManifest.plist").standardizedFileURL
        configuration.arguments = ["-HotReloadingBuildLogsDir", manifest.path]
        Task {
            do {
                _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
                let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                setenv("INJECTION_PROJECT_ROOT", sources.path, 1)
                updates = NotificationCenter.default.publisher(for: .init("INJECTION_BUNDLE_NOTIFICATION"))
                    .receive(on: RunLoop.main)
                    .sink { _ in HotReload.shared.objectWillChange.send() }
                try client.loadAndReturnError()
                print("InjectionNext: watching \(sources.path)")
            } catch {
                print("InjectionNext: \(error)")
            }
        }
    }
}
#endif
