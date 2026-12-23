import Foundation
import Testing
@testable import MeetDocsCore

@Test func disabledServersIncludeTransportWithoutExposingConfiguration() throws {
    let data = Data("""
    [
      {"name":"codex-security","transport":{"type":"stdio","command":"private-command"}},
      {"name":"remote","transport":{"type":"streamable_http","url":"https://example.org/secret"}}
    ]
    """.utf8)
    #expect(try Codex.disabledServerOverrides(from: data) == [
        "mcp_servers.codex-security.enabled=false",
        #"mcp_servers.codex-security.command="/usr/bin/false""#,
        "mcp_servers.remote.enabled=false",
        #"mcp_servers.remote.url="http://127.0.0.1:1""#,
    ])
}

@Test(arguments: [("bad.name", "stdio"), ("unknown", "other")])
func invalidServerOverridesAreRejected(name: String, type: String) {
    let data = Data(#"[{"name":"\#(name)","transport":{"type":"\#(type)"}}]"#.utf8)
    #expect(throws: SearchFailure.self) { try Codex.disabledServerOverrides(from: data) }
}
