import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 単発・プラグイン同梱の `mcp.json` の読込（閉じたスキーマ・`${PLUGIN_ROOT}` 展開・2 層境界の実行ファイル解決）を守る。
///
/// 壊れると何が起きるか: `sse` や `cwd` 指定・未知キーを黙って無視して意図しないサーバーを起動する、
/// `${PLUGIN_ROOT}/../..` で `.orbe/` の外を実行する、venv の `python` がシンボリックリンクを剥がされて
/// 自身の環境を見失う、秘匿ヘッダーに改行を混ぜたインジェクションを通す、Orbe 自身のサーバーと同名の定義も送ってしまう
/// （会話を始められないか、Orbe のサーバーが利用者の定義に置き換わる）。
final class HarnessExtensionCatalogMCPTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  private var home: URL { TestScratch.caseDir.appendingPathComponent("home") }
  private var repo: URL { TestScratch.caseDir.appendingPathComponent("repo") }

  func testStdioAndHTTPServersExpandPluginRootOnlyInArgsAndEnv() throws {
    let kit = home.appendingPathComponent("plugins/kit")
    try Fixture.executable(at: kit.appendingPathComponent("bin/server"))
    try Fixture.mcp(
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
    try Fixture.mcp(
      in: home,
      #"""
      {"mcpServers": {
        "ok": {"command": "node"},
        "bad name": {"command": "node"},
        "OrbeHarness": {"command": "node"},
        "OrbeControl": {"command": "node"},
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
    for name in ["OrbeHarness", "OrbeControl"] {
      XCTAssertEqual(codes[name], [.reservedMCPServerName(name)], name)
    }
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

  /// `/` の直後に結合文字が続いても `/` として分類し、裸コマンド扱いや `..` 成分の見落としを起こさない。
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

  /// リポジトリ層は境界外へ出る `..` を拒否し、境界内のシンボリックリンクは最終成分の名前を保ったまま起動パスにする。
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

  /// ユーザー層は dotfiles と venv のシンボリックリンクを境界外まで追従しつつ最終成分の名前を起動パスに残し、
  /// 論理ルート外への `..`・ディレクトリを指すパス・実行権の無いファイルを拒否する。
  func testUserExecutableFollowsSymlinksKeepsFinalNameAndRejectsInvalidPaths() throws {
    let dotfiles = TestScratch.caseDir.appendingPathComponent("dotfiles/kit")
    try Fixture.executable(at: dotfiles.appendingPathComponent("bin/run"))
    let interpreter = TestScratch.caseDir.appendingPathComponent("python/bin/python3.12")
    try Fixture.executable(at: interpreter)
    try Fixture.symlink(dotfiles.appendingPathComponent(".venv/bin/python"), to: interpreter)
    try Fixture.write("x", to: dotfiles.appendingPathComponent("plain"))
    try Fixture.symlink(home.appendingPathComponent("plugins/kit"), to: dotfiles)
    try Fixture.mcp(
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

  /// `roles.json` で層予算が尽きた後の `mcp.json` は本文を読まず、セクションを読込不完全として打ち切る。
  func testManifestAfterRolesExhaustBudgetIsIncomplete() throws {
    try Fixture.write("指示", to: home.appendingPathComponent("r.md"))
    let instructionsFile = Self.dotPrefixedPath("r.md")
    let roles = (0..<Self.countExhaustingBudget(componentsPerPath: Self.dotComponents + 1)).map {
      String(
        format: #""r%03d": {"description": "d", "instructionsFile": "%@"}"#, $0, instructionsFile)
    }
    try Fixture.roles(in: home, "{" + roles.joined(separator: ",") + "}")
    try Fixture.mcp(in: home, #"{"mcpServers": {"node": {"command": "node"}}}"#)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let standalone = catalog.full.userStandalone
    XCTAssertTrue(standalone.rolesIncomplete, "前提: roles.json で予算を使い切る")
    XCTAssertTrue(standalone.mcpIncomplete)
    XCTAssertTrue(standalone.mcpServers.isEmpty)
    XCTAssertTrue(catalog.runtime.mcpServers.isEmpty)
    XCTAssertEqual(
      standalone.diagnostics.filter { $0.section == .mcp }.map(\.diagnostic.code),
      [.layerReadLimitExceeded])
  }

  /// サーバーのコマンド解決の途中で層予算が尽きたら、手前の有効なサーバーを残して以降を打ち切る。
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

  func testOversizedServerListIsTruncatedAsIncomplete() throws {
    let entries = (0...HarnessMCPManifestParser.maxServers).map {
      "\"s\(String(format: "%04d", $0))\": {\"command\": \"node\"}"
    }
    try Fixture.mcp(in: home, "{\"mcpServers\": {\(entries.joined(separator: ","))}}")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertEqual(catalog.runtime.mcpServers.count, HarnessMCPManifestParser.maxServers)
    XCTAssertTrue(catalog.full.userStandalone.mcpIncomplete)
    XCTAssertTrue(catalog.runtime.userRuntimeIncomplete)
    XCTAssertEqual(
      catalog.full.userStandalone.diagnostics.map(\.diagnostic.code), [.entryLimitExceeded])
  }

  /// ユーザー層は相対パスの成分数で解決成分予算を消費する（`.` 成分も数える）。
  private static let dotComponents = 2_000

  private static func dotPrefixedPath(_ file: String) -> String {
    String(repeating: "./", count: dotComponents) + file
  }

  /// 1 件あたり `componentsPerPath` 成分を消費するとき、解決成分予算を必ず使い切る件数。
  private static func countExhaustingBudget(componentsPerPath: Int) -> Int {
    HarnessExtensionPackageReader.LayerBudget.maxResolutionSteps / componentsPerPath + 1
  }
}
