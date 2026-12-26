import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessExtensionCombiningMarksTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  private var home: URL { TestScratch.caseDir.appendingPathComponent("home") }

  func testCombiningMarksDoNotBypassPluginPlaceholdersInMCPAndHooks() throws {
    let kit = home.appendingPathComponent("plugins/kit")
    try Fixture.executable(at: kit.appendingPathComponent("bin/server"))
    try Fixture.mcp(
      in: kit,
      #"""
      {"mcpServers": {
        "expand": {
          "command": "${PLUGIN_ROOT}/bin/server",
          "args": ["${PLUGIN_ROOT}\u0301/data", "\u0600${PLUGIN_ROOT}/x"],
          "env": {"A": "${PLUGIN_ROOT}\u0308/a", "B": "\u0600${PLUGIN_ROOT}"}
        },
        "dataCmd": {"command": "${PLUGIN_DATA}\u0301/run"},
        "dataArgs": {"command": "node", "args": ["\u0600${PLUGIN_DATA}"]},
        "dataEnv": {"command": "node", "env": {"S": "${PLUGIN_DATA}\uFE0F"}},
        "nestedRoot": {"command": "${PLUGIN_ROOT}/bin/${PLUGIN_ROOT}\u0301"},
        "embeddedRoot": {"command": "/opt/${PLUGIN_ROOT}\u0301/x"}
      }}
      """#)
    try Fixture.hooks(
      in: kit,
      #"""
      {"hooks": {"Stop": [
        {"command": "ok", "args": ["${PLUGIN_ROOT}\u0301/a"]},
        {"command": "${PLUGIN_DATA}\u0301/run"},
        {"command": "ok", "args": ["${PLUGIN_DATA}\u0308/x"]}
      ]}}
      """#)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))
    let root = Fixture.canonicalPath(kit)

    XCTAssertEqual(catalog.runtime.mcpServers.map(\.name), ["expand"])
    XCTAssertEqual(
      catalog.runtime.mcpServers.first?.transport,
      .stdio(
        command: .packageRelative(
          resolvedPath: "\(root)/bin/server", raw: "${PLUGIN_ROOT}/bin/server"),
        args: ["\(root)\u{0301}/data", "\u{0600}\(root)/x"],
        env: [
          .init(name: "A", value: "\(root)\u{0308}/a"),
          .init(name: "B", value: "\u{0600}\(root)"),
        ]))

    let entries = catalog.plugin("kit", .user)?.mcpServers ?? []
    let codes = Dictionary(
      uniqueKeysWithValues: entries.map { ($0.server.name, $0.server.diagnostics.map(\.code)) })
    let unsupported = [HarnessExtensionDiagnosticCode.unsupportedPlaceholder("${PLUGIN_DATA}")]
    for name in ["dataCmd", "dataArgs", "dataEnv"] {
      XCTAssertEqual(codes[name], unsupported, name)
    }
    for name in ["nestedRoot", "embeddedRoot"] {
      XCTAssertEqual(codes[name], [.invalidMCPCommand], name)
    }

    let hooks = catalog.plugin("kit", .user)?.hookEntries.map(\.handler) ?? []
    XCTAssertEqual(catalog.runtime.hooks(for: .stop).map(\.args), [["\(root)\u{0301}/a"]])
    XCTAssertEqual(
      hooks.map { $0.diagnostics.map(\.code) },
      [[], unsupported, unsupported])
  }

  func testCombiningMarksDoNotBypassMCPEnvNameAndHTTPHeaderValidation() throws {
    try Fixture.mcp(
      in: home,
      #"""
      {"mcpServers": {
        "ok": {"command": "node", "env": {"SAFE": "1"}},
        "okHttp": {"type": "http", "url": "https://example.com/mcp", "headers": {"X-Ok": "v"}},
        "eqExtend": {"command": "node", "env": {"FOO=\u0301BAR": "1"}},
        "eqPrepend": {"command": "node", "env": {"FOO\u0600=BAR": "1"}},
        "lfExtend": {
          "type": "http", "url": "https://example.com/mcp",
          "headers": {"X-Test": "1\n\u0301X-Injected: 2"}
        },
        "lfVarSel": {
          "type": "http", "url": "https://example.com/mcp",
          "headers": {"X-Test": "1\n\uFE0FX-Injected: 2"}
        },
        "crlfExtend": {
          "type": "http", "url": "https://example.com/mcp",
          "headers": {"X-Test": "1\r\n\u0301X-Injected: 2"}
        }
      }}
      """#)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertEqual(catalog.runtime.mcpServers.map(\.name), ["ok", "okHttp"])
    let codes = Dictionary(
      uniqueKeysWithValues: catalog.full.userStandalone.mcpServers.map {
        ($0.server.name, $0.server.diagnostics.map(\.code))
      })
    XCTAssertEqual(codes["eqExtend"], [.invalidEntryName], "結合文字付き = を含む環境変数名を拒否する")
    XCTAssertEqual(codes["eqPrepend"], [.invalidEntryName], "Prepend 付き = を含む環境変数名を拒否する")
    XCTAssertEqual(codes["lfExtend"], [.forbiddenCharacter], "結合文字付き LF を含む HTTP ヘッダー値を拒否する")
    XCTAssertEqual(codes["lfVarSel"], [.forbiddenCharacter], "異体字セレクタ付き LF を含む HTTP ヘッダー値を拒否する")
    XCTAssertEqual(
      codes["crlfExtend"], [.forbiddenCharacter], "結合文字付き CRLF を含む HTTP ヘッダー値を拒否する")
  }
}
