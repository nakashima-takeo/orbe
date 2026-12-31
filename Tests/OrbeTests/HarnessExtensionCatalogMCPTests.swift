import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessExtensionCatalogMCPTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  private var home: URL { TestScratch.caseDir.appendingPathComponent("home") }
  private var repo: URL { TestScratch.caseDir.appendingPathComponent("repo") }

  func testStdioAndHTTPServersExpandPluginRootOnlyInArgsAndEnv() throws {
    let kit = Fixture.registeredFolder("kit", for: home)
    try Fixture.executable(at: kit.appendingPathComponent("bin/server"))
    try Fixture.mcp(
      in: kit,
      #"""
      {"$schema": "x", "future": 1, "mcpServers": {
        "local": {"command": "${PLUGIN_ROOT}/bin/server", "args": ["${PLUGIN_ROOT}/a", "${CLAUDE_PLUGIN_ROOT}/b"],
                  "env": {"B": "2", "A": "${CURSOR_PLUGIN_ROOT}"}, "extensions": {"x": 1}},
        "bare": {"type": "stdio", "command": "uvx"},
        "abs": {"command": "/usr/bin/env"},
        "remote": {"type": "http", "url": "https://example.com/mcp",
                   "headers": {"X-Token": "secret"}},
        "remote2": {"type": "streamable-http", "url": "http://127.0.0.1:8080/mcp"}
      }}
      """#)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let root = Fixture.canonicalPath(kit)
    let servers = Dictionary(
      uniqueKeysWithValues: catalog.runtime.mcpServers.map { ($0.name, $0.transport) })
    XCTAssertEqual(
      servers["local"],
      .stdio(
        command: .packageRelative(
          resolvedPath: "\(root)/bin/server", raw: "${PLUGIN_ROOT}/bin/server"),
        args: ["\(root)/a", "\(root)/b"],
        env: [.init(name: "A", value: root), .init(name: "B", value: "2")]))
    XCTAssertEqual(servers["bare"], .stdio(command: .bareCommand("uvx"), args: [], env: []))
    XCTAssertEqual(
      servers["abs"], .stdio(command: .absolutePath("/usr/bin/env"), args: [], env: []))
    XCTAssertEqual(
      servers["remote"],
      .http(
        url: "https://example.com/mcp", headers: [.init(name: "X-Token", value: "secret")]))
    XCTAssertEqual(servers["remote2"], .http(url: "http://127.0.0.1:8080/mcp", headers: []))
    XCTAssertEqual(
      catalog.runtime.mcpServers.map(\.name), ["abs", "bare", "local", "remote", "remote2"])
    let package = try XCTUnwrap(catalog.plugin("kit", .user)?.plugin.package)
    XCTAssertEqual(
      package.diagnostics.map(\.diagnostic.code), [.unknownKey("future")], "トップレベルの未知キーは警告で受理")
    XCTAssertEqual(package.diagnostics.first?.section, .mcp)
    XCTAssertEqual(package.diagnostics.first?.diagnostic.severity, .warning)
  }

  func testInvalidServerDefinitionsAreExcludedIndividually() throws {
    try Fixture.mcp(
      in: home,
      #"""
      {"mcpServers": {
        "ok": {"command": "node"},
        "bad name": {"command": "node"},
        "OrbeHarness": {"command": "node"},
        "OrbeControl": {"command": "node"},
        "notype": {"args": []},
        "ambiguous": {"command": "node", "url": "https://example.com"},
        "disabledText": {"command": "node", "disabled": "true"},
        "userinfo": {"type": "http", "url": "https://u:p@example.com"},
        "fragment": {"type": "http", "url": "https://example.com/#a"},
        "ftp": {"type": "http", "url": "ftp://example.com"},
        "dupheader": {"type": "http", "url": "https://e.com", "headers": {"A": "1", "a": "2"}},
        "crlf": {"type": "http", "url": "https://e.com", "headers": {"A": "1\r\nB: 2"}},
        "badheader": {"type": "http", "url": "https://e.com", "headers": {"A B": "1"}},
        "shell": {"command": "node server.js"},
        "dotdot": {"command": "/usr/../bin/sh"},
        "trailing": {"command": "/usr/bin/"},
        "embedded": {"command": "/opt/${PLUGIN_ROOT}/x"},
        "escape": {"command": "${PLUGIN_ROOT}//etc/x"}
      }}
      """#)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertEqual(catalog.runtime.mcpServers.map(\.name), ["ok"])
    let codes = Dictionary(
      uniqueKeysWithValues: catalog.full.userStandalone.mcpServers.map {
        ($0.server.name, $0.server.diagnostics.map(\.code))
      })
    XCTAssertEqual(codes["bad name"], [.invalidMCPServerName("bad name")])
    for name in ["OrbeHarness", "OrbeControl"] {
      XCTAssertEqual(codes[name], [.reservedMCPServerName(name)], name)
    }
    XCTAssertEqual(codes["notype"], [.missingRequiredKey("command")])
    XCTAssertEqual(codes["ambiguous"], [.unsupportedMCPField("url")])
    XCTAssertEqual(codes["disabledText"], [.typeMismatch(key: "disabled")])
    for name in ["userinfo", "fragment", "ftp"] {
      XCTAssertEqual(codes[name], [.invalidMCPURL], name)
    }
    XCTAssertEqual(codes["dupheader"], [.duplicateKey("a")])
    XCTAssertEqual(codes["crlf"], [.forbiddenCharacter])
    XCTAssertEqual(codes["badheader"], [.invalidMCPHeaderName("A B")])
    for name in ["shell", "dotdot", "trailing", "embedded", "escape"] {
      XCTAssertEqual(codes[name], [.invalidMCPCommand], name)
    }
    XCTAssertEqual(
      catalog.full.userStandalone.mcpServers.filter(\.isActive).map(\.server.name), ["ok"])
  }

  func testSlashFollowedByCombiningMarkIsClassifiedByBytes() throws {
    try Fixture.mcp(
      in: home,
      #"""
      {"mcpServers": {
        "relative": {"command": "../\u0301x"},
        "absolute": {"command": "/usr/bin/../\u0301x"}
      }}
      """#)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertTrue(catalog.runtime.mcpServers.isEmpty)
    let codes = Dictionary(
      uniqueKeysWithValues: catalog.full.userStandalone.mcpServers.map {
        ($0.server.name, $0.server.diagnostics.map(\.code))
      })
    XCTAssertEqual(codes["relative"], [.symlinkEscape], "パッケージ相対として境界外への脱出を拒否する")
    XCTAssertEqual(codes["absolute"], [.invalidMCPCommand], "絶対パスの `..` 成分を拒否する")
  }

  func testRepositoryExecutableStaysConfinedAndKeepsFinalSymlinkName() throws {
    let orbe = repo.appendingPathComponent(".orbe")
    let tool = orbe.appendingPathComponent("plugins/tool")
    try Fixture.executable(at: tool.appendingPathComponent(".venv/bin/python3.12"))
    try FileManager.default.createSymbolicLink(
      atPath: tool.appendingPathComponent(".venv/bin/python").path,
      withDestinationPath: "python3.12")
    try Fixture.executable(at: repo.appendingPathComponent("outside"))
    try Fixture.write("x", to: tool.appendingPathComponent("plain"))
    try Fixture.mcp(
      in: tool,
      #"""
      {"mcpServers": {
        "venv": {"command": "${PLUGIN_ROOT}/.venv/bin/python", "args": ["-m", "srv"]},
        "relative": {"command": ".venv/bin/python3.12"},
        "escape": {"command": "${PLUGIN_ROOT}/../../outside"},
        "plain": {"command": "${PLUGIN_ROOT}/plain"},
        "missing": {"command": "${PLUGIN_ROOT}/nope"}
      }}
      """#)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))

    let root = Fixture.canonicalPath(tool)
    let commands = Dictionary(
      uniqueKeysWithValues: catalog.runtime.mcpServers.compactMap { server in
        if case .stdio(.packageRelative(let path, _), _, _) = server.transport {
          return (server.name, path)
        }
        return nil
      })
    XCTAssertEqual(commands["venv"], "\(root)/.venv/bin/python", "最終成分のシンボリックリンクを剥がさない")
    XCTAssertEqual(commands["relative"], "\(root)/.venv/bin/python3.12")
    let codes = Dictionary(
      uniqueKeysWithValues: (catalog.plugin("tool", .repository)?.mcpServers ?? []).map {
        ($0.server.name, $0.server.diagnostics.map(\.code))
      })
    XCTAssertEqual(codes["escape"], [.symlinkEscape])
    XCTAssertEqual(codes["plain"], [.notExecutable])
    XCTAssertEqual(codes["missing"], [.notFound])
  }

  func testStandaloneUserExecutableFollowsSymlinksKeepsFinalNameAndRejectsInvalidPaths() throws {
    let dotfiles = TestScratch.caseDir.appendingPathComponent("dotfiles/kit")
    try Fixture.executable(at: dotfiles.appendingPathComponent("bin/run"))
    let interpreter = TestScratch.caseDir.appendingPathComponent("python/bin/python3.12")
    try Fixture.executable(at: interpreter)
    try Fixture.symlink(dotfiles.appendingPathComponent(".venv/bin/python"), to: interpreter)
    try Fixture.write("x", to: dotfiles.appendingPathComponent("plain"))
    let elsewhere = TestScratch.caseDir.appendingPathComponent("elsewhere")
    try Fixture.executable(at: elsewhere.appendingPathComponent("bin/run"))
    try FileManager.default.createDirectory(
      at: elsewhere.appendingPathComponent("deep"), withIntermediateDirectories: true)
    try Fixture.symlink(
      dotfiles.appendingPathComponent("shared"), to: elsewhere.appendingPathComponent("deep"))
    try Fixture.symlink(home, to: dotfiles)
    try Fixture.mcp(
      in: dotfiles,
      #"""
      {"mcpServers": {
        "run": {"command": "${PLUGIN_ROOT}/bin/run"},
        "venv": {"command": "${PLUGIN_ROOT}/.venv/bin/python"},
        "linkedParent": {"command": "shared/../bin/run"},
        "plain": {"command": "${PLUGIN_ROOT}/plain"},
        "slash": {"command": "${PLUGIN_ROOT}/bin/run/"},
        "parent": {"command": "bin/.."},
        "escape": {"command": "bin/../.."}
      }}
      """#)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let entries = catalog.full.userStandalone.mcpServers
    let codes = Dictionary(
      uniqueKeysWithValues: entries.map { ($0.server.name, $0.server.diagnostics.map(\.code)) })
    let root = Fixture.canonicalPath(dotfiles)
    XCTAssertEqual(
      entries.first { $0.server.name == "run" }?.server.transport,
      .stdio(
        command: .packageRelative(
          resolvedPath: "\(root)/bin/run", raw: "${PLUGIN_ROOT}/bin/run"),
        args: [], env: []))
    XCTAssertEqual(
      entries.first { $0.server.name == "venv" }?.server.transport,
      .stdio(
        command: .packageRelative(
          resolvedPath: "\(root)/.venv/bin/python", raw: "${PLUGIN_ROOT}/.venv/bin/python"),
        args: [], env: []),
      "最終成分のシンボリックリンクを剥がさない")
    XCTAssertEqual(
      entries.first { $0.server.name == "linkedParent" }?.server.transport,
      .stdio(
        command: .packageRelative(resolvedPath: "\(root)/bin/run", raw: "shared/../bin/run"),
        args: [], env: []),
      "リンク先の親ではなく、パスの表記上の親へ戻る")
    XCTAssertEqual(codes["plain"], [.notExecutable])
    XCTAssertEqual(codes["slash"], [.notARegularFile])
    XCTAssertEqual(codes["parent"], [.notARegularFile])
    XCTAssertEqual(codes["escape"], [.symlinkEscape])
  }

  func testAgentBudgetExhaustionPreservesMCPAndHooksAndTruncatesSkills() throws {
    for index in 0...64 {
      try Fixture.sparseMaxSizeFile(at: home.appendingPathComponent("agents/r\(index).md"))
    }
    try Fixture.mcp(in: home, #"{"mcpServers": {"node": {"command": "node"}}}"#)
    try Fixture.hooks(in: home, #"{"hooks":{"Stop":[{"command":"notify"}]}}"#)
    try Fixture.skill(in: home, "review")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let standalone = catalog.full.userStandalone
    XCTAssertTrue(standalone.agentsIncomplete)
    XCTAssertFalse(standalone.mcpIncomplete)
    XCTAssertEqual(catalog.runtime.mcpServers.map(\.name), ["node"])
    XCTAssertEqual(catalog.runtime.hooks(for: .stop).count, 1)
    XCTAssertTrue(standalone.skillsIncomplete)
    XCTAssertTrue(catalog.runtime.skills.isEmpty)
    XCTAssertEqual(
      standalone.diagnostics.filter { $0.section == .agents }.map(\.diagnostic.code),
      [.layerReadLimitExceeded])
  }

  func testBudgetExhaustedMidManifestKeepsEarlierServers() throws {
    try Fixture.executable(at: home.appendingPathComponent("bin/tool"))
    let command = "${PLUGIN_ROOT}/" + Self.dotPrefixedPath("bin/tool")
    let names = (0...Self.countExhaustingBudget(componentsPerPath: Self.dotComponents + 2)).map {
      String(format: "s%03d", $0)
    }
    let servers = names.map { "\"\($0)\": {\"command\": \"\(command)\"}" }
    try Fixture.mcp(in: home, "{\"mcpServers\": {\(servers.joined(separator: ","))}}")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let standalone = catalog.full.userStandalone
    let kept = standalone.mcpServers.map(\.server.name)
    XCTAssertFalse(kept.isEmpty, "予算が尽きる前のサーバーは残す")
    XCTAssertLessThan(kept.count, names.count)
    XCTAssertEqual(kept, Array(names.prefix(kept.count)))
    XCTAssertEqual(catalog.runtime.mcpServers.map(\.name), kept, "残したサーバーはすべて有効")
    XCTAssertTrue(standalone.mcpIncomplete)
    XCTAssertTrue(catalog.runtime.userRuntimeIncomplete)
    XCTAssertEqual(standalone.diagnostics.map(\.diagnostic.code), [.layerReadLimitExceeded])
    XCTAssertEqual(standalone.diagnostics.first?.section, .mcp)
  }

  func testServersBeyondTheTotalLimitAreDroppedButLaterReplacementsStillApply() throws {
    let kit = Fixture.registeredFolder("kit", for: home)
    let names = (0...HarnessMCPManifestParser.maxServers).map { String(format: "s%04d", $0) }
    let entries = names.map { "\"\($0)\": {\"command\": \"node\"}" }
    try Fixture.write(
      "{\"mcpServers\": {\(entries.joined(separator: ","))}}",
      to: kit.appendingPathComponent(".mcp.json"))
    try Fixture.write(
      #"{"mcpServers": {"s0000": {"command": "node", "disabled": true}, "a": {"command": "node"}}}"#,
      to: kit.appendingPathComponent(".claude-plugin/plugin.json"))

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertEqual(
      catalog.runtime.mcpServers.map(\.name), Array(names.dropFirst().dropLast()),
      "上限に達した後でも、後の宣言で無効にしたサーバーは起動しない")
    XCTAssertTrue(catalog.runtime.userRuntimeIncomplete)
    let package = try XCTUnwrap(catalog.plugin("kit", .user)?.plugin.package)
    XCTAssertEqual(package.mcpServers.map(\.name), names.dropLast())
    XCTAssertTrue(package.mcpIncomplete)
    XCTAssertEqual(package.diagnostics.map(\.diagnostic.code), [.entryLimitExceeded])
  }

  private static let dotComponents = 2_000

  private static func dotPrefixedPath(_ file: String) -> String {
    String(repeating: "./", count: dotComponents) + file
  }

  private static func countExhaustingBudget(componentsPerPath: Int) -> Int {
    HarnessExtensionPackageReader.LayerBudget.maxResolutionSteps / componentsPerPath + 1
  }
}
