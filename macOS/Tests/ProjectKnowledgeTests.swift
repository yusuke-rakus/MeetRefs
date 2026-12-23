import Foundation
import Testing
@testable import MeetDocsCore

private struct Fixture {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    var project: CodexProject { CodexProject(id: "a", name: "同名", roots: [root]) }

    func write(_ path: String, _ text: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func clean() { try? FileManager.default.removeItem(at: root) }
}

@Test @MainActor func knowledgeIsLimitedToSelectedProjectAndMeeting() async throws {
    let f = Fixture()
    defer { f.clean() }
    let a = try f.write("A/README.md", "固有語 A")
    let b = try f.write("AB/README.md", "固有語 B")
    _ = try f.write("A/unselected.txt", "固有語 C")
    let projects = try CodexProject.parse([
        ["id": "1", "name": "同名", "roots": [["path": a.deletingLastPathComponent().path]]],
        ["id": "2", "name": "同名", "roots": [["path": b.deletingLastPathComponent().path]]]
    ])
    let k = ProjectKnowledge()
    k.add([a, b, a], project: projects[0])
    #expect(k.documents.count == 1)
    k.begin(UUID(), project: projects[0])
    k.add([b], project: projects[1])
    k.query = "固有語"
    k.search()
    await k.waitForWork()
    #expect(k.hits.map(\.excerpt) == ["固有語 A"])
    let hit = try #require(k.hits.first)
    #expect(hit.document.projectID == "1")
    k.open(hit.id)
    await k.waitForWork()
    #expect(k.source?.lines == ["固有語 A"])
    k.remove(hit.document.id)
    k.open(hit.id)
    #expect(k.source == nil && k.hits.isEmpty)
    k.reset()
    k.add([a], project: projects[0])
    k.begin(UUID(), project: projects[1])
    #expect(k.documents.isEmpty)
    k.reset()
    k.add([a], project: projects[0])
    k.begin(UUID(), project: nil)
    #expect(k.documents.isEmpty)
}

@Test @MainActor func knowledgeRanksRefreshesAndDropsLateResults() async throws {
    let f = Fixture()
    defer { f.clean() }
    let url = try f.write("docs/plan.md", "# Intro\nAPI\n\napi\n\nApi\n\n## API\nAPI 規約\n続き\n\n本文")
    let k = ProjectKnowledge()
    k.add([url], project: f.project)
    k.begin(UUID(), project: f.project)
    k.query = "api"
    k.search()
    await k.waitForWork()
    #expect(k.hits.map(\.lines) == [9...10, 2...2, 4...4])
    let hit = try #require(k.hits.first)
    #expect(hit.heading == "API" && hit.document.path == "docs/plan.md")
    _ = try f.write("docs/plan.md", "changed API")
    k.open(hit.id)
    await k.waitForWork()
    #expect(k.source == nil && k.hits.isEmpty)
    k.search()
    await k.waitForWork()
    #expect(k.hits.map(\.excerpt) == ["changed API"])
    k.query = "absent"
    k.search()
    await k.waitForWork()
    #expect(k.hits.isEmpty && k.message.contains("該当"))
    try FileManager.default.moveItem(at: url, to: f.root.appendingPathComponent("moved.md"))
    k.search()
    await k.waitForWork()
    #expect(k.hits.isEmpty && k.message.contains("読み取り不可"))
    _ = try f.write("docs/plan.md", "absent")
    k.search()
    k.reset()
    k.begin(UUID(), project: f.project)
    await Task.yield()
    #expect(k.query.isEmpty && k.hits.isEmpty && k.documents.isEmpty && !k.busy)
}

@Test @MainActor func knowledgeExcludesUnsafeDocumentsAndSwappedDirectories() async throws {
    let f = Fixture()
    defer { f.clean() }
    let project = CodexProject(id: "a", name: "例", roots: [f.root.appendingPathComponent("A")])
    let outside = try f.write("other/test.md", "outside")
    let inside = try f.write("A/docs/test.md", "inside")
    let k = ProjectKnowledge()
    for path in [".hidden/a.txt", ".test.md", "build/a.md", "a.swift", "credentials.txt", "api-key.md"] {
        k.add([try f.write("A/" + path, "unsafe")], project: project)
    }
    #expect(k.documents.isEmpty)
    let binary = try f.write("A/binary.txt", "unsafe\0")
    let keys = try f.write("A/notes.txt", "API_KEY=unsafe")
    k.add([inside, binary, keys], project: project)
    k.begin(UUID(), project: project)
    k.query = "unsafe"
    k.search()
    await k.waitForWork()
    #expect(k.hits.isEmpty && k.message.contains("読み取り不可"))
    k.query = "inside"
    k.search()
    await k.waitForWork()
    let hit = try #require(k.hits.first)
    let folder = inside.deletingLastPathComponent()
    try FileManager.default.removeItem(at: folder)
    try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: outside.deletingLastPathComponent())
    k.open(hit.id)
    await k.waitForWork()
    #expect(k.source == nil)
    k.query = "outside"
    k.search()
    await k.waitForWork()
    #expect(k.hits.isEmpty)
    #expect(KnowledgeDocument(inside, project: project) == nil)
}

@Test func emptyMCPListLeavesProjectFlagsUnchanged() throws {
    let overrides = try Codex.disabledServerOverrides(from: Data("[]".utf8))
    #expect(overrides.isEmpty)
    #expect(Codex.flags(web: false, serverOverrides: overrides) == Codex.flags(web: false))
}

@Test func projectFlagsDisableBothTransportsWithoutPrivateValues() throws {
    let servers = Data("""
    [
      {"name":"codex-security","transport":{"type":"stdio","command":"private-binary"}},
      {"name":"server_2","transport":{"type":"streamable_http","url":"https://private.example/token"}}
    ]
    """.utf8)
    let overrides = try Codex.disabledServerOverrides(from: servers)
    let arguments = Codex.flags(web: false, serverOverrides: overrides)
    #expect(arguments.suffix(8) == [
        "-c", "mcp_servers.codex-security.enabled=false",
        "-c", #"mcp_servers.codex-security.command="/usr/bin/false""#,
        "-c", "mcp_servers.server_2.enabled=false",
        "-c", #"mcp_servers.server_2.url="http://127.0.0.1:1""#,
    ])
    #expect(!arguments.contains { $0.contains("private") })
}

@Test(arguments: [("", "stdio"), ("bad\n", "stdio"), ("a=b", "stdio"), ("remote", "sse")])
func invalidMCPEntryRejectsEntireProjectConfiguration(name: String, type: String) throws {
    let data = try JSONSerialization.data(withJSONObject: [
        ["name": "valid", "transport": ["type": "stdio"]],
        ["name": name, "transport": ["type": type]],
    ])
    #expect(throws: SearchFailure.self) { try Codex.disabledServerOverrides(from: data) }
}
