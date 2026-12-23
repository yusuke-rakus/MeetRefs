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
    #expect(try Codex.disableMCPArguments(from: data) == [
        "-c", #"mcp_servers.codex-security={enabled=false,command="/usr/bin/false"}"#,
        "-c", #"mcp_servers.remote={enabled=false,url="https://disabled.invalid/"}"#,
    ])
}

@Test(arguments: [("bad.name", "stdio"), ("unknown", "other")])
func invalidServerOverridesAreRejected(name: String, type: String) {
    let data = Data(#"[{"name":"\#(name)","transport":{"type":"\#(type)"}}]"#.utf8)
    #expect(throws: SearchFailure.self) { try Codex.disableMCPArguments(from: data) }
}
