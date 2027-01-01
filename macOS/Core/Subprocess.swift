import Darwin
import Foundation

enum CommandError: Error {
    case spawn(Int32), output, brokenPipe
}

struct ToolPaths: Sendable {
    let home: URL
    let path: String

    init() {
        home = FileManager.default.homeDirectoryForCurrentUser
        let inherited = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let candidates = inherited.split(separator: ":").map(String.init) + [
            home.appending(path: ".lmstudio/bin").path,
            home.appending(path: ".local/bin").path,
            "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin",
        ]
        path = candidates.filter { $0.hasPrefix("/") }.joined(separator: ":")
    }

    func find(_ name: String) -> String? {
        path.split(separator: ":").map { "\($0)/\(name)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    var localEnvironment: [String: String] { ["HOME": home.path, "PATH": path] }

    var codexEnvironment: [String: String] {
        let codexHome = ProcessInfo.processInfo.environment["CODEX_HOME"]
            .map { ($0 as NSString).expandingTildeInPath } ?? home.appending(path: ".codex").path
        return localEnvironment.merging(["CODEX_HOME": codexHome, "RUST_LOG": "off"]) { _, new in new }
    }
}

struct CommandResult: Sendable {
    let status: Int32
    let output: Data
}

final class ChildProcess: @unchecked Sendable {
    private let pid: pid_t
    private let input: Int32
    private let output: Int32
    private let lock = NSLock()
    private var status: Int32?
    private var inputClosed = false

    init(
        _ binary: String, _ arguments: [String], environment: [String: String], directory: URL,
        mergeDiagnostics: Bool = false
    ) throws {
        var stdinPipe: [Int32] = [-1, -1]
        var stdoutPipe: [Int32] = [-1, -1]
        defer {
            Darwin.close(stdinPipe[0])
            Darwin.close(stdoutPipe[1])
        }
        guard pipe(&stdinPipe) == 0, pipe(&stdoutPipe) == 0 else {
            Darwin.close(stdinPipe[1]); Darwin.close(stdoutPipe[0])
            throw CommandError.spawn(errno)
        }

        var started = false
        defer {
            if !started { Darwin.close(stdinPipe[1]); Darwin.close(stdoutPipe[0]) }
        }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        try Self.check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try Self.check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        try Self.check(posix_spawnattr_setflags(&attributes,
                                                Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)))
        try Self.check(posix_spawnattr_setpgroup(&attributes, 0))
        try Self.check(posix_spawn_file_actions_adddup2(&actions, stdinPipe[0], STDIN_FILENO))
        try Self.check(posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], STDOUT_FILENO))
        if mergeDiagnostics {
            try Self.check(posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], STDERR_FILENO))
        } else {
            try Self.check(posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0))
        }
        try Self.check(posix_spawn_file_actions_addchdir(&actions, directory.path))
        guard fcntl(stdinPipe[1], F_SETNOSIGPIPE, 1) != -1 else { throw CommandError.spawn(errno) }

        var argv = ([binary] + arguments).map { strdup($0) } + [nil]
        var envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var child: pid_t = 0
        try Self.check(posix_spawn(&child, binary, &actions, &attributes, &argv, &envp))
        pid = child
        input = stdinPipe[1]
        output = stdoutPipe[0]
        started = true
    }

    private static func check(_ result: Int32) throws {
        if result != 0 { throw CommandError.spawn(result) }
    }

    func write(_ data: Data) throws {
        try lock.withLock {
            guard !inputClosed else { throw CommandError.brokenPipe }
            try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                guard let start = buffer.baseAddress else { return }
                var offset = 0
                while offset < buffer.count {
                    let count = Darwin.write(input, start + offset, buffer.count - offset)
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { throw CommandError.brokenPipe }
                    offset += count
                }
            }
        }
    }

    func closeInput() {
        lock.withLock {
            if !inputClosed {
                Darwin.close(input)
                inputClosed = true
            }
        }
    }

    func cancel() {
        lock.withLock {
            if status == nil { _ = Darwin.kill(-pid, SIGKILL) }
        }
    }

    func readOutput(maxBytes: Int = 4 * 1024 * 1024) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            continuation.onTermination = { @Sendable reason in
                if case .cancelled = reason { self.cancel() }
            }
            DispatchQueue.global(qos: .utility).async {
                defer { Darwin.close(self.output) }
                var total = 0
                var buffer = [UInt8](repeating: 0, count: 16384)
                while true {
                    let count = Darwin.read(self.output, &buffer, buffer.count)
                    if count < 0, errno == EINTR { continue }
                    if count == 0 { continuation.finish(); return }
                    total += max(count, 0)
                    guard count > 0, total <= maxBytes else {
                        self.cancel()
                        continuation.finish(throwing: CommandError.output)
                        return
                    }
                    continuation.yield(Data(buffer.prefix(count)))
                }
            }
        }
    }

    func wait() async -> Int32 {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                while true {
                    let result = self.lock.withLock { () -> Int32? in
                        if let status = self.status { return status }
                        var status: Int32 = 0
                        switch waitpid(self.pid, &status, WNOHANG) {
                        case 0: return nil
                        case -1 where errno == EINTR: return nil
                        case -1: self.status = -1
                        default: self.status = status
                        }
                        return self.status
                    }
                    if let result { continuation.resume(returning: result); return }
                    usleep(15_000)
                }
            }
        }
    }
}

func runCommand(
    _ binary: String, _ arguments: [String], environment: [String: String], directory: URL,
    input: Data = Data(), maxBytes: Int = 4 * 1024 * 1024, mergeDiagnostics: Bool = false,
    onLine: (@Sendable (Data) async -> Void)? = nil
) async throws -> CommandResult {
    try Task.checkCancellation()
    let child = try ChildProcess(binary, arguments, environment: environment, directory: directory,
                                 mergeDiagnostics: mergeDiagnostics)
    let output = child.readOutput(maxBytes: maxBytes)
    return try await withTaskCancellationHandler {
        do {
            try child.write(input)
            child.closeInput()
            var data = Data()
            var lineStart = 0
            for try await chunk in output {
                let offset = data.count
                data.append(chunk)
                if let onLine {
                    for end in data[offset...].indices where data[end] == 10 {
                        await onLine(Data(data[lineStart..<end]))
                        lineStart = end + 1
                    }
                }
            }
            let status = await child.wait()
            try Task.checkCancellation()
            return CommandResult(status: status, output: data)
        } catch {
            child.cancel()
            child.closeInput()
            _ = await child.wait()
            throw error
        }
    } onCancel: { child.cancel() }
}

func inTemporaryDirectory<T: Sendable>(
    _ operation: @Sendable (URL) async throws -> T
) async throws -> T {
    let directory = FileManager.default.temporaryDirectory.appending(path: "meet-docs-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                           attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    return try await operation(directory)
}
