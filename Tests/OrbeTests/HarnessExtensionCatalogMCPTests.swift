import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 単発・プラグイン同梱の `mcp.json` の読込（閉じたスキーマ・`${PLUGIN_ROOT}` 展開・2 層境界の実行ファイル解決）を守る。
///
/// 壊れると何が起きるか: `sse` や `cwd` 指定・未知キーを黙って無視して意図しないサーバーを起動する、
/// `${PLUGIN_ROOT}/../..` で `.orbe/` の外を実行する、venv の `python` がシンボリックリンクを剥がされて
/// 自身の環境を見失う、秘匿ヘッダーに改行を混ぜたインジェクションを通す。
final class HarnessExtensionCatalogMCPTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  private var home: URL { TestScratch.caseDir.appendingPathComponent("home") }
  private var repo: URL { TestScratch.caseDir.appendingPathComponent("repo") }

  func testStdioAndHTTPServersExpandPluginRootOnlyInArgsAndEnv() throws {
    let kit = home.appendingPathComponent("plugins/kit")
    try Self.executable(at: kit.appendingPathComponent("bin/server"))
    try Self.mcp(
      in: kit,
      #"""
      {"$schema": "x", "future": 1, "mcpServers": {
        "local": {"command": "${PLUGIN_ROOT}/bin/server", "args": ["--root", "${PLUGIN_ROOT}/data"],
                  "env": {"B": "2", "A": "${PLUGIN_ROOT}"}, "extensions": {"x": 1}},
        "bare": {"type": "stdio", "command": "uvx"},
        "abs": {"command": "/usr/bin/env"},
        "remote": {"type": "http", "url": "https://example.com/mcp?k=${PLUGIN_ROOT}",
                   "headers": {"X-Token": "${PLUGIN_ROOT}"}},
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
        args: ["--root", "\(root)/data"],
        env: [.init(name: "A", value: root), .init(name: "B", value: "2")]))
    XCTAssertEqual(servers["bare"], .stdio(command: .bareCommand("uvx"), args: [], env: []))
    XCTAssertEqual(
      servers["abs"], .stdio(command: .absolutePath("/usr/bin/env"), args: [], env: []))
    XCTAssertEqual(
      servers["remote"],
      .http(
        url: "https://example.com/mcp?k=${PLUGIN_ROOT}",
        headers: [.init(name: "X-Token", value: "${PLUGIN_ROOT}")]),
      "url・headers は展開しない")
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
    try Self.mcp(
      in: home,
      #"""
      {"mcpServers": {
        "ok": {"command": "node"},
        "bad name": {"command": "node"},
        "OrbeHarness": {"command": "node"},
        "sse": {"type": "sse", "url": "https://example.com"},
        "cwd": {"command": "node", "cwd": "${PLUGIN_ROOT}"},
        "disabled": {"command": "node", "disabled": true},
        "mixed": {"type": "http", "url": "https://example.com", "command": "node"},
        "notype": {"url": "https://example.com"},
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
    XCTAssertEqual(codes["OrbeHarness"], [.reservedMCPServerName("OrbeHarness")])
    XCTAssertEqual(codes["sse"], [.unsupportedMCPTransport("sse")])
    XCTAssertEqual(codes["cwd"], [.unsupportedMCPField("cwd")])
    XCTAssertEqual(codes["disabled"], [.unknownKey("disabled")])
    XCTAssertEqual(codes["mixed"], [.unknownKey("command")])
    XCTAssertEqual(codes["notype"], [.missingRequiredKey("type")])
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

  /// リポジトリ層は境界外へ出る `..` を拒否し、境界内のシンボリックリンクは最終成分の名前を保ったまま起動パスにする。
  func testRepositoryExecutableStaysConfinedAndKeepsFinalSymlinkName() throws {
    let orbe = repo.appendingPathComponent(".orbe")
    let tool = orbe.appendingPathComponent("plugins/tool")
    try Self.executable(at: tool.appendingPathComponent(".venv/bin/python3.12"))
    try FileManager.default.createSymbolicLink(
      atPath: tool.appendingPathComponent(".venv/bin/python").path,
      withDestinationPath: "python3.12")
    try Self.executable(at: repo.appendingPathComponent("outside"))
    try Fixture.write("x", to: tool.appendingPathComponent("plain"))
    try Self.mcp(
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

  /// ユーザー層は dotfiles と venv のシンボリックリンクを境界外まで追従しつつ最終成分の名前を起動パスに残し、
  /// 論理ルート外への `..`・ディレクトリを指すパス・実行権の無いファイルを拒否する。
  func testUserExecutableFollowsSymlinksKeepsFinalNameAndRejectsInvalidPaths() throws {
    let dotfiles = TestScratch.caseDir.appendingPathComponent("dotfiles/kit")
    try Self.executable(at: dotfiles.appendingPathComponent("bin/run"))
    let interpreter = TestScratch.caseDir.appendingPathComponent("python/bin/python3.12")
    try Self.executable(at: interpreter)
    try Fixture.symlink(dotfiles.appendingPathComponent(".venv/bin/python"), to: interpreter)
    try Fixture.write("x", to: dotfiles.appendingPathComponent("plain"))
    try Fixture.symlink(home.appendingPathComponent("plugins/kit"), to: dotfiles)
    try Self.mcp(
      in: dotfiles,
      #"""
      {"mcpServers": {
        "run": {"command": "${PLUGIN_ROOT}/bin/run"},
        "venv": {"command": "${PLUGIN_ROOT}/.venv/bin/python"},
        "plain": {"command": "${PLUGIN_ROOT}/plain"},
        "slash": {"command": "${PLUGIN_ROOT}/bin/run/"},
        "parent": {"command": "bin/.."},
        "escape": {"command": "bin/../.."}
      }}
      """#)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let entries = catalog.plugin("kit", .user)?.mcpServers ?? []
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
    XCTAssertEqual(codes["plain"], [.notExecutable])
    XCTAssertEqual(codes["slash"], [.notARegularFile])
    XCTAssertEqual(codes["parent"], [.notARegularFile])
    XCTAssertEqual(codes["escape"], [.symlinkEscape])
  }

  /// 予算が尽きていても `mcp.json` が無いパッケージには打切り診断を出さず、ある場合だけ不完全として打ち切る。
  func testExhaustedBudgetTruncatesOnlyPackagesWithManifest() throws {
    try Fixture.budgetExhaustingSkills(in: home)
    try Self.mcp(in: home.appendingPathComponent("plugins/with"), #"{"mcpServers": {}}"#)
    try Fixture.skill(in: home.appendingPathComponent("plugins/without"), "s")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let with = try XCTUnwrap(catalog.plugin("with", .user))
    XCTAssertEqual(with.plugin.validity, .invalid, "予算が尽きたプラグインは本文を読まない")
    let without = try XCTUnwrap(catalog.plugin("without", .user))
    XCTAssertFalse(
      (without.plugin.package?.diagnostics ?? []).contains { $0.section == .mcp },
      "mcp.json の無いパッケージへ打切り診断を足さない")
  }

  func testOversizedServerListIsTruncatedAsIncomplete() throws {
    let entries = (0...HarnessMCPManifestParser.maxServers).map {
      "\"s\(String(format: "%04d", $0))\": {\"command\": \"node\"}"
    }
    try Self.mcp(in: home, "{\"mcpServers\": {\(entries.joined(separator: ","))}}")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertEqual(catalog.runtime.mcpServers.count, HarnessMCPManifestParser.maxServers)
    XCTAssertTrue(catalog.full.userStandalone.mcpIncomplete)
    XCTAssertTrue(catalog.runtime.userRuntimeIncomplete)
    XCTAssertEqual(
      catalog.full.userStandalone.diagnostics.map(\.diagnostic.code), [.entryLimitExceeded])
  }

  static func mcp(in packageRoot: URL, _ json: String) throws {
    try ExtensionCatalogFixture.write(json, to: packageRoot.appendingPathComponent("mcp.json"))
  }

  static func executable(at url: URL) throws {
    try ExtensionCatalogFixture.write("#!/bin/sh\n", to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
  }
}
