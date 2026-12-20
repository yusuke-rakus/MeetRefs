import Darwin
import Foundation

public struct KnowledgeDocument: Identifiable, Sendable {
    public let id = UUID()
    public let projectID: String
    public let path: String
    public let root: URL
    private let directoryID: (dev_t, ino_t)

    private static let excluded: Set<String> = [
        "build", "dist", "target", "out", "deriveddata", "node_modules", "vendor", "coverage",
        "generated", "artifacts", "bin", "obj", "pods", "cache", "__pycache__", "output"
    ]
    private static let sensitive = [
        "credential", "password", "passwd", "secret", "token", "privatekey", "apikey",
        "idrsa", "ided25519", "accesskey", "authkey", "認証情報", "パスワード", "秘密鍵", "アクセストークン"
    ]

    init?(_ url: URL, project: CodexProject) {
        guard url.isFileURL, printable(url.path),
              let root = project.roots.filter({
                  $0.path != "/" && url.path.hasPrefix($0.path + "/")
              }).max(by: { $0.path.count < $1.path.count }) else { return nil }
        let relative = String(url.path.dropFirst(root.path.count + 1))
        let parts = relative.lowercased().split(separator: "/").map(String.init)
        let compact = relative.lowercased().filter { !"-_. ".contains($0) }
        guard ["md", "markdown", "txt"].contains(url.pathExtension.lowercased()),
              !parts.contains(where: { $0.hasPrefix(".") || Self.excluded.contains($0) }),
              !compact.contains("generated"), !parts.contains("env"),
              !Self.sensitive.contains(where: { compact.contains($0) }),
              let directory = Self.directory(root) else { return nil }
        defer { close(directory) }
        var info = stat()
        guard fstat(directory, &info) == 0 else { return nil }
        directoryID = (info.st_dev, info.st_ino)
        projectID = project.id
        self.root = root
        path = relative
        guard let file = checkedFile() else { return nil }
        try? file.close()
    }

    private static func directory(_ url: URL) -> Int32? {
        // macOS presents the system aliases /var and /tmp in file URLs.
        let path = url.path.hasPrefix("/var/") || url.path.hasPrefix("/tmp/") ? "/private" + url.path : url.path
        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var volume = statfs()
        guard fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    // Walk from the approved directory descriptor. Never follow a replaced path component.
    private func checkedFile() -> FileHandle? {
        guard var parent = Self.directory(root) else { return nil }
        defer { if parent >= 0 { close(parent) } }
        var info = stat()
        guard fstat(parent, &info) == 0, directoryID == (info.st_dev, info.st_ino) else { return nil }
        let parts = path.split(separator: "/")
        for (index, part) in parts.enumerated() {
            let last = index == parts.count - 1
            let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
            let fd = openat(parent, String(part), last ? flags : flags | O_DIRECTORY)
            guard fd >= 0 else { return nil }
            close(parent)
            parent = fd
            guard fstat(fd, &info) == 0, info.st_dev == directoryID.0,
                  info.st_flags & UInt32(UF_HIDDEN | SF_DATALESS) == 0 else { return nil }
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size <= Self.limit else { return nil }
        let file = FileHandle(fileDescriptor: parent, closeOnDealloc: true)
        parent = -1
        return file
    }

    private static let limit = 2 * 1024 * 1024

    func read() throws -> [String] {
        guard let file = checkedFile() else { throw CocoaError(.fileReadNoPermission) }
        defer { try? file.close() }
        let data = try file.read(upToCount: Self.limit + 1) ?? Data()
        guard data.count <= Self.limit, let text = String(data: data, encoding: .utf8),
              !text.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) && !"\t\r\n".unicodeScalars.contains($0)
              }),
              !text.contains("PRIVATE KEY-----"),
              text.range(of: #"(?i)\b(?:sk-[a-z0-9_-]{20,}|gh[pousr]_[a-z0-9]{30,}|AKIA[A-Z0-9]{16}|Bearer[ \t]+[a-z0-9_.-]{16,})"#,
                         options: .regularExpression) == nil,
              text.range(of: #"(?im)^[ \t]*(?:export[ \t]+)?["']?[\w.-]*(?:password|secret|token|api[_-]?key|access[_-]?key[_-]?id)["']?[ \t]*[:=][ \t]*\S"#,
                         options: .regularExpression) == nil,
              !text.prefix(512).lowercased().contains("do not edit") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
    }
}
