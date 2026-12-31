import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessExtensionCatalogLoaderTests {
  func testUserPluginRejectsLinksLeavingItsFolder() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let outside = try makeOutsideDefinitions()
    let linked = TestScratch.caseDir.appendingPathComponent("dev/linked")
    try Fixture.symlink(Fixture.registeredFolder("linked", for: home), to: linked)
    try Fixture.skill(in: linked, "own")
    try Fixture.agent(in: linked, "own")
    for (link, target) in [
      "skills/folder": "skills/leak", "skills/file/SKILL.md": "skills/leak/SKILL.md",
      "agents/folder": "agents", "agents/file.md": "agents/leak.md",
      ".mcp.json": "mcp.json", "hooks.json": "hooks.json",
    ] {
      try Fixture.symlink(
        linked.appendingPathComponent(link), to: outside.appendingPathComponent(target))
    }
    let tools = Fixture.registeredFolder("tools", for: home)
    try Fixture.executable(at: tools.appendingPathComponent("bin/own"))
    try Fixture.symlink(
      tools.appendingPathComponent("bin/leak"), to: outside.appendingPathComponent("bin/leak"))
    try Fixture.mcp(
      in: tools,
      #"""
      {"mcpServers": {
        "own": {"command": "${CLAUDE_PLUGIN_ROOT}/bin/own"},
        "leak": {"command": "${CLAUDE_PLUGIN_ROOT}/bin/leak"},
        "parent": {"command": "../../../outside/bin/leak"}
      }}
      """#)
    try Fixture.hooks(
      in: tools, #"{"hooks": {"Stop": [{"command": "bin/leak"}, {"command": "bin/own"}]}}"#)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let runtime = catalog.runtime
    XCTAssertEqual(runtime.skills.map(\.name.rawValue), ["linked:own"])
    XCTAssertEqual(runtime.agents.map(\.name.rawValue), ["linked:own"])
    XCTAssertEqual(runtime.mcpServers.map(\.name), ["own"])
    XCTAssertEqual(
      runtime.hooks.map(\.command),
      [
        .packageRelative(
          resolvedPath: Fixture.canonicalPath(tools) + "/bin/own", raw: "bin/own")
      ])
    let package = try XCTUnwrap(catalog.plugin("linked", .user)?.plugin.package)
    XCTAssertEqual(
      package.diagnostics.map { "\($0.section):\($0.diagnostic.code)" },
      [
        "mcp:symlinkEscape", "hooks:symlinkEscape", "agents:symlinkEscape",
        "skills:symlinkEscape",
      ])
    XCTAssertEqual(
      package.skills.first { $0.relativePath == "skills/file/SKILL.md" }?.diagnostics.map(\.code),
      [.symlinkEscape])
    XCTAssertEqual(
      package.agents.first { $0.relativePath == "agents/file.md" }?.diagnostics.map(\.code),
      [.symlinkEscape])
    let toolsPackage = try XCTUnwrap(catalog.plugin("tools", .user)?.plugin.package)
    XCTAssertEqual(
      toolsPackage.mcpServers.map { $0.diagnostics.map(\.code) },
      [[.symlinkEscape], [], [.symlinkEscape]])
    XCTAssertEqual(
      toolsPackage.hooks.map { $0.diagnostics.map(\.code) }, [[.symlinkEscape], []])
  }

  func testUserPluginRejectsManifestPathsLeavingItsFolder() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let outside = try makeOutsideDefinitions()
    let kit = Fixture.registeredFolder("kit", for: home)
    try Fixture.symlink(kit.appendingPathComponent("linked"), to: outside)
    let escapes = ["../../../outside", outside.path, "linked"]
    let declared = { (path: String) in
      "[" + escapes.map { "\"\($0)/\(path)\"" }.joined(separator: ", ") + "]"
    }
    try Fixture.write(
      """
      {"skills": \(declared("skills")), "agents": \(declared("agents/leak.md")),
       "mcpServers": \(declared("mcp.json")), "hooks": \(declared("hooks.json"))}
      """, to: kit.appendingPathComponent(".claude-plugin/plugin.json"))
    try Fixture.skill(in: kit, "own")
    try Fixture.agent(in: kit, "own")
    try Fixture.mcp(in: kit, #"{"mcpServers": {"own": {"command": "node"}}}"#)
    let external = Fixture.registeredFolder("external", for: home)
    try Fixture.write("{}", to: outside.appendingPathComponent("plugin.json"))
    try Fixture.symlink(
      external.appendingPathComponent(".claude-plugin/plugin.json"),
      to: outside.appendingPathComponent("plugin.json"))
    try Fixture.skill(in: external, "own")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let runtime = catalog.runtime
    XCTAssertEqual(runtime.skills.map(\.name.rawValue), ["kit:own"])
    XCTAssertEqual(
      runtime.agents, [], "plugin.json の指定がすべて拒否されても、既定の場所は読まない")
    XCTAssertEqual(runtime.mcpServers.map(\.name), ["own"])
    XCTAssertEqual(runtime.hooks, [])
    let plugin = try XCTUnwrap(catalog.plugin("kit", .user)?.plugin)
    XCTAssertEqual(
      plugin.package?.diagnostics.map { "\($0.section):\($0.diagnostic.code)" },
      ["mcp", "agents", "skills"].flatMap { section in
        escapes.map { _ in "\(section):symlinkEscape" }
      })
    XCTAssertEqual(
      plugin.diagnostics.filter { $0.severity == .error }.map(\.code),
      escapes.map { _ in .symlinkEscape },
      "実行しない plugin.json のフック指定でも、プラグインの外を指すことを示す")
    let externalPlugin = catalog.plugin("external", .user)?.plugin
    XCTAssertEqual(externalPlugin?.validity, .invalid)
    XCTAssertEqual(externalPlugin?.diagnostics.map(\.code), [.symlinkEscape])
  }

  func testLinkChainsAndLinkedFoldersNeverReachOutsideThePlugin() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let outside = try makeOutsideDefinitions()
    let kit = Fixture.registeredFolder("kit", for: home)
    try Fixture.skill(in: kit, "own")
    try Fixture.agent(in: kit, "own")
    for (link, target) in [
      "exit": "../../../outside", "absolute": outside.path, "shared/hop": "../exit",
      "skills/chained": "../shared/hop/skills/leak",
      "skills/absolute": "../absolute/skills/leak",
      "skills/shared": "../shared/skills",
      "shared/skills/folder": "../../exit/skills/leak",
      "shared/skills/file/SKILL.md": "../../hop/skills/leak/SKILL.md",
      "agents/chained": "../shared/hop/agents",
      "agents/chained.md": "../shared/hop/agents/leak.md",
      "agents/shared": "../shared/agents",
      "shared/agents/folder": "../../exit/agents",
      "shared/agents/file.md": "../hop/agents/leak.md",
    ] {
      try Fixture.symlink(kit.appendingPathComponent(link), toPath: target)
    }
    let roots = Fixture.registeredFolder("roots", for: home)
    for folder in ["skills", "agents"] {
      try Fixture.symlink(
        roots.appendingPathComponent(folder), toPath: "../../../outside/\(folder)")
    }

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertEqual(
      catalog.plugin("roots", .user)?.plugin.package?.diagnostics.map {
        "\($0.section):\($0.diagnostic.code)"
      }, ["agents:symlinkEscape", "skills:symlinkEscape"])
    XCTAssertEqual(catalog.runtime.skills.map(\.name.rawValue), ["kit:own"])
    XCTAssertEqual(catalog.runtime.agents.map(\.name.rawValue), ["kit:own"])
    let package = try XCTUnwrap(catalog.plugin("kit", .user)?.plugin.package)
    XCTAssertEqual(
      package.diagnostics.map {
        "\($0.section)/\(($0.path as NSString).lastPathComponent):\($0.diagnostic.code)"
      }.sorted(),
      [
        "agents/chained:symlinkEscape", "agents/folder:symlinkEscape",
        "skills/absolute:symlinkEscape", "skills/chained:symlinkEscape",
        "skills/folder:symlinkEscape",
      ])
    XCTAssertEqual(
      package.skills.filter { $0.validity == .invalid }.map {
        [$0.relativePath] + $0.diagnostics.map(\.code.wireCode)
      }, [["skills/shared/file/SKILL.md", "symlinkEscape"]])
    XCTAssertEqual(
      package.agents.filter { $0.validity == .invalid }.map {
        [$0.relativePath] + $0.diagnostics.map(\.code.wireCode)
      },
      [["agents/chained.md", "symlinkEscape"], ["agents/shared/file.md", "symlinkEscape"]])
  }

  func testLinksInsideAPluginAreReadOncePerNameByTheShallowestPath() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let kit = Fixture.registeredFolder("kit", for: home)
    try Fixture.skill(in: kit, "own")
    for path in ["shared/skills/linked/SKILL.md", "shared/agents/lead.md", "README.md"] {
      try Fixture.write("---\ndescription: 説明\n---\n", to: kit.appendingPathComponent(path))
    }
    for (link, target) in [
      "skills/linked": "../shared/skills/linked", "skills/group/all": "../../shared/skills",
      "skills/alias": "own", "skills/README.md": "../README.md", "skills/up": "..",
      "skills/renamed": "../shared/skills/linked", "agents/reviewer.md": "../shared/agents/lead.md",
      "agents/team": "../shared/agents", "agents/notes.txt": "../README.md", "agents/up": "..",
    ] {
      try Fixture.symlink(kit.appendingPathComponent(link), toPath: target)
    }
    let moved = Fixture.registeredFolder("moved", for: home)
    try Fixture.skill(in: moved.appendingPathComponent(".agents"), "own")
    try Fixture.symlink(moved.appendingPathComponent("skills"), toPath: ".agents/skills")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertEqual(
      catalog.runtime.skills.map(\.name.rawValue),
      ["kit:linked", "kit:own", "kit:renamed", "moved:own"])
    XCTAssertEqual(catalog.runtime.agents.map(\.name.rawValue), ["kit:lead", "kit:reviewer"])
    XCTAssertFalse(catalog.runtime.userRuntimeIncomplete)
    let package = try XCTUnwrap(catalog.plugin("kit", .user)?.plugin.package)
    XCTAssertEqual(package.diagnostics, [])
    XCTAssertEqual(
      package.skills.map(\.relativePath),
      ["skills/linked/SKILL.md", "skills/own/SKILL.md", "skills/renamed/SKILL.md"])
    XCTAssertEqual(
      package.skills.first?.directoryPath,
      Fixture.canonicalPath(kit.appendingPathComponent("shared/skills/linked")))
  }

  private func makeOutsideDefinitions() throws -> URL {
    let outside = TestScratch.caseDir.appendingPathComponent("outside")
    try Fixture.skill(in: outside, "leak")
    try Fixture.agent(in: outside, "leak")
    try Fixture.mcp(in: outside, #"{"mcpServers": {"leak": {"command": "node"}}}"#)
    try Fixture.hooks(in: outside, #"{"hooks": {"Stop": [{"command": "leak"}]}}"#)
    try Fixture.executable(at: outside.appendingPathComponent("bin/leak"))
    return outside
  }
}
