import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessExtensionCatalogMCPTests {
  func testServersWithUnsupportedSettingsAreNeverLaunched() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let kit = home.appendingPathComponent("plugins/kit")
    let launched: KeyValuePairs<String, String> = [
      "hosted": #"{"url": "https://example.com/mcp", "placement": "server"}"#,
      "metadata": #"{"command": "node", "description": "x", "timeout": 5, "alwaysAllow": ["a"]}"#,
      "on": #"{"command": "node", "disabled": false, "enabled": true}"#,
    ]
    let skipped = [
      "note:unsupportedMCPField": [
        "disabled": #"{"command": "node", "disabled": true}"#,
        "notEnabled": #"{"command": "node", "enabled": false}"#,
      ],
      "warning:unsupportedMCPField": [
        "cwd": #"{"command": "node", "cwd": "/tmp"}"#,
        "placement": #"{"url": "https://example.com", "placement": "client"}"#,
      ],
      "warning:unsupportedMCPTransport": [
        "sse": #"{"type": "sse", "url": "https://example.com"}"#
      ],
      "warning:unknownKey": [
        "unknown": #"{"command": "node", "sandbox": true}"#,
        "mixed": #"{"type": "http", "url": "https://example.com", "command": "node"}"#,
      ],
      "warning:unsupportedPlaceholder": [
        "inCommand": #"{"command": "${HOME}/bin/x"}"#,
        "inArgs": #"{"command": "node", "args": ["${PLUGIN_ROOT}/${KEY}"]}"#,
        "inEnv": #"{"command": "node", "env": {"A": "${KEY:-x}"}}"#,
        "inURL": #"{"url": "https://example.com/${CLAUDE_PLUGIN_ROOT}"}"#,
        "inHeaders": #"{"url": "https://example.com", "headers": {"A": "Bearer ${KEY}"}}"#,
      ],
    ]
    let entries =
      launched.map { "\"\($0.key)\": \($0.value)" }
      + skipped.values.flatMap { $0.map { "\"\($0.key)\": \($0.value)" } }
    try Fixture.write(
      "{\(entries.joined(separator: ",\n"))}", to: kit.appendingPathComponent(".mcp.json"))
    try Fixture.skill(in: kit, "own")
    try Fixture.agent(in: kit, "own")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertEqual(catalog.runtime.mcpServers.map(\.name), launched.map(\.key))
    XCTAssertEqual(catalog.runtime.skills.map(\.name.rawValue), ["kit:own"])
    XCTAssertEqual(catalog.runtime.agents.map(\.name.rawValue), ["kit:own"])
    XCTAssertFalse(catalog.runtime.userRuntimeIncomplete)
    let servers = Dictionary(
      uniqueKeysWithValues: (catalog.plugin("kit", .user)?.plugin.package?.mcpServers ?? []).map {
        ($0.name, $0)
      })
    for (name, _) in launched {
      XCTAssertEqual(servers[name]?.validity, .valid, name)
      XCTAssertEqual(servers[name]?.diagnostics.contains { $0.severity != .note }, false, name)
    }
    for (reason, definitions) in skipped {
      for name in definitions.keys {
        XCTAssertEqual(servers[name]?.validity, .skipped, name)
        XCTAssertEqual(
          servers[name]?.diagnostics.map { "\($0.severity):\($0.code.wireCode)" }, [reason], name)
      }
    }
  }

  func testLaterDeclarationReplacesTheServerEvenWhenItIsNotLaunched() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let kit = home.appendingPathComponent("plugins/kit")
    try Fixture.write(
      #"""
      {"mcpServers": {
        "kept": {"command": "default"}, "replaced": {"command": "default"},
        "stopped": {"command": "default"}
      }}
      """#, to: kit.appendingPathComponent(".mcp.json"))
    try Fixture.write(
      #"{"replaced": {"command": "file"}, "added": {"command": "file"}}"#,
      to: kit.appendingPathComponent("servers/more.json"))
    try Fixture.write(
      #"""
      {"mcpServers": [
        "./servers/more.json",
        {"replaced": {"command": "inline"}, "stopped": {"command": "inline", "disabled": true}}
      ]}
      """#, to: kit.appendingPathComponent(".claude-plugin/plugin.json"))

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertEqual(
      catalog.runtime.mcpServers.map { [$0.name: $0.transport] },
      [("added", "file"), ("kept", "default"), ("replaced", "inline")].map { name, command in
        [name: .stdio(command: .bareCommand(command), args: [], env: [])]
      })
    XCTAssertEqual(
      catalog.plugin("kit", .user)?.mcpServers.map { "\($0.server.name):\($0.server.validity)" },
      ["added:valid", "kept:valid", "replaced:valid", "stopped:skipped"])
  }
}
