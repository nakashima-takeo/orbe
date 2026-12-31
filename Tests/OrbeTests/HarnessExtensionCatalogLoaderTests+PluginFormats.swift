import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessExtensionCatalogLoaderTests {
  func testFirstExistingManifestDecidesWhereThePluginIsRead() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let kit = Fixture.registeredFolder("kit", for: home)
    let formats = [
      (
        manifest: ".claude-plugin/plugin.json", skills: ["kit:added", "kit:base"], server: "dotted"
      ),
      (manifest: ".cursor-plugin/plugin.json", skills: ["kit:added"], server: "plain"),
      (manifest: "plugin.json", skills: ["kit:added"], server: "plain"),
    ]
    for format in formats {
      try Fixture.write(
        #"{"name": "\#(format.manifest)", "author": "Orbe", "skills": "./more"}"#,
        to: kit.appendingPathComponent(format.manifest))
    }
    try Fixture.skill(in: kit, "base")
    try Fixture.write(
      "---\nname: added\ndescription: 追加\n---\n",
      to: kit.appendingPathComponent("more/added/SKILL.md"))
    try Fixture.write(
      #"{"mcpServers": {"dotted": {"command": "node"}}}"#,
      to: kit.appendingPathComponent(".mcp.json"))
    try Fixture.mcp(in: kit, #"{"mcpServers": {"plain": {"command": "node"}}}"#)
    func load() -> HarnessExtensionCatalog {
      loadExtensionCatalog(userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))
    }

    for format in formats {
      let catalog = load()
      let plugin = catalog.plugin("kit", .user)?.plugin
      XCTAssertEqual(plugin?.manifest?.name, format.manifest)
      XCTAssertEqual(plugin?.manifest?.author?.name, "Orbe", format.manifest)
      XCTAssertEqual(plugin?.diagnostics, [], format.manifest)
      XCTAssertEqual(
        catalog.runtime.skills.map(\.name.rawValue), format.skills, format.manifest)
      XCTAssertEqual(
        catalog.runtime.mcpServers.map(\.name), [format.server], format.manifest)
      try FileManager.default.removeItem(at: kit.appendingPathComponent(format.manifest))
    }

    let withoutManifest = load()
    XCTAssertNil(withoutManifest.plugin("kit", .user)?.plugin.manifest)
    XCTAssertEqual(withoutManifest.runtime.skills.map(\.name.rawValue), ["kit:base"])
    XCTAssertEqual(withoutManifest.runtime.mcpServers.map(\.name), ["dotted"])
  }

  func testDeclaredPlacesAreReadOneLevelDeepAndOnlyOnce() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let kit = Fixture.registeredFolder("kit", for: home)
    try Fixture.write(
      """
      {"skills": ["./skills/", "./skills/base", "./samples", "."],
       "agents": ["./team", "./team/lead.md", "./gone"]}
      """, to: kit.appendingPathComponent(".claude-plugin/plugin.json"))
    try Fixture.skill(in: kit, "base")
    for path in ["skills/group/nested", "samples/shallow", "samples/group/deep"] {
      try Fixture.write(
        "---\ndescription: 説明\n---\n", to: kit.appendingPathComponent("\(path)/SKILL.md"))
    }
    try Fixture.agent(in: kit, "default")
    for path in ["team/lead.md", "team/group/deep.md"] {
      try Fixture.write("---\ndescription: 説明\n---\n", to: kit.appendingPathComponent(path))
    }

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertEqual(
      catalog.runtime.skills.map(\.name.rawValue), ["kit:base", "kit:nested", "kit:shallow"])
    XCTAssertEqual(catalog.runtime.agents.map(\.name.rawValue), ["kit:lead"])
    let package = try XCTUnwrap(catalog.plugin("kit", .user)?.plugin.package)
    XCTAssertEqual(
      package.diagnostics.map { "\($0.section):\($0.diagnostic.severity):\($0.diagnostic.code)" },
      ["agents:warning:notFound"])
    XCTAssertTrue(package.agentsIncomplete)
    XCTAssertFalse(package.skillsIncomplete)
  }

  func testSkillNamesFallBackToFoldersAndFoldersWithoutSkillsAreReported() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let kit = Fixture.registeredFolder("kit", for: home)
    let documents = [
      "skills/group/unnamed": "description: 説明",
      "skills/folder": "name: renamed\ndescription: 説明",
      "skills/folder/examples/sample": "description: 見本",
      "skills/guide": "name: Money Guide\ndescription: 説明",
    ]
    for (folder, frontmatter) in documents {
      try Fixture.write(
        "---\n\(frontmatter)\n---\n", to: kit.appendingPathComponent("\(folder)/SKILL.md"))
    }
    try Fixture.write("x", to: kit.appendingPathComponent("skills/empty/notes.md"))
    try Fixture.write("---\ndescription: 説明\n---\n", to: kit.appendingPathComponent("SKILL.md"))
    let checkout = TestScratch.caseDir.appendingPathComponent("dev/checkout-1")
    try Fixture.write(
      "---\ndescription: 説明\n---\n", to: checkout.appendingPathComponent("SKILL.md"))
    try Fixture.symlink(Fixture.registeredFolder("solo", for: home), to: checkout)
    for (plugin, path) in ["flat": "skills/SKILL.md", "hollow": "skills/empty/notes.md"] {
      let root = Fixture.registeredFolder(plugin, for: home)
      try Fixture.write(
        #"{"skills": "./skills"}"#, to: root.appendingPathComponent(".claude-plugin/plugin.json"))
      try Fixture.write("---\ndescription: 説明\n---\n", to: root.appendingPathComponent(path))
    }

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertEqual(
      catalog.runtime.skills.map(\.name.rawValue),
      ["kit:guide", "kit:renamed", "kit:unnamed", "solo:solo"])
    let package = try XCTUnwrap(catalog.plugin("kit", .user)?.plugin.package)
    XCTAssertEqual(
      package.skills.first { $0.name.localName == "guide" }?.diagnostics.map(\.severity), [.note])
    XCTAssertEqual(package.diagnostics.map(\.diagnostic.code), [.missingSkillFile])
    XCTAssertEqual(
      package.diagnostics.first?.path,
      Fixture.canonicalPath(kit.appendingPathComponent("skills/empty")))
    for (plugin, folder) in ["flat": "skills", "hollow": "skills/empty"] {
      XCTAssertEqual(
        catalog.plugin(plugin, .user)?.plugin.package?.diagnostics.map {
          "\($0.diagnostic.code) \($0.path)"
        },
        [
          "missingSkillFile "
            + Fixture.canonicalPath(
              Fixture.registeredFolder(plugin, for: home).appendingPathComponent("\(folder)"))
        ], plugin)
    }
  }

  func testSameNamedSkillsKeepTheShallowestAndCollideWhenItIsNotUnique() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let manifests = [
      "standard": "{}", "added": #"{"skills": ["./skills/v1"]}"#,
      "listed": #"{"skills": ["./skills/v1", "./skills"]}"#,
    ]
    let documents = [
      "skills/review": "name: review\ndescription: 現行",
      "skills/v1/review": "name: review\ndescription: 旧版",
      "skills/one": "name: same\ndescription: 説明",
      "skills/two": "name: same",
      "skills/v1/same": "name: same\ndescription: 説明",
    ]
    for (plugin, manifest) in manifests {
      let root = Fixture.registeredFolder(plugin, for: home)
      try Fixture.write(manifest, to: root.appendingPathComponent(".claude-plugin/plugin.json"))
      for (folder, frontmatter) in documents {
        try Fixture.write(
          "---\n\(frontmatter)\n---\n", to: root.appendingPathComponent("\(folder)/SKILL.md"))
      }
    }

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertEqual(
      catalog.runtime.skills.map(\.name.rawValue),
      ["added:review", "listed:review", "standard:review"])
    for plugin in manifests.keys.sorted() {
      XCTAssertEqual(
        catalog.runtime.resolveSkill(name: "\(plugin):review").value?.description, "現行", plugin)
      XCTAssertEqual(
        catalog.runtime.resolveSkill(name: "\(plugin):same").reason,
        "スキル「\(plugin):same」は同一コンテナ内で名前が衝突しているため利用できません。")
      let skills = Dictionary(
        grouping: catalog.plugin(plugin, .user)?.plugin.package?.skills ?? [],
        by: \.name.localName)
      XCTAssertEqual(skills["review"]?.map(\.relativePath), ["skills/review/SKILL.md"], plugin)
      XCTAssertEqual(
        skills["review"]?.first?.diagnostics.map { "\($0.severity):\($0.code.wireCode)" },
        ["note:shadowedSkill"], plugin)
      XCTAssertEqual(
        skills["same"]?.map(\.relativePath),
        ["skills/one/SKILL.md", "skills/two/SKILL.md", "skills/v1/same/SKILL.md"], plugin)
      for skill in skills["same"] ?? [] {
        XCTAssertTrue(
          skill.diagnostics.contains { $0.code == .skillNameCollision("same") },
          "\(plugin): \(skill.relativePath)")
      }
    }
  }

  func testUnsupportedComponentsAreNotedOnceAndTheRestStaysUsable() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let kit = Fixture.registeredFolder("kit", for: home)
    let claudeHooks =
      #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "notify"}]}]}}"#
    try Fixture.write(
      #"{"commands": "./commands", "hooks": "./hooks/hooks.json", "lspServers": {"x": {}}}"#,
      to: kit.appendingPathComponent(".claude-plugin/plugin.json"))
    for path in ["commands/run.md", "rules/style.mdc"] {
      try Fixture.write("x", to: kit.appendingPathComponent(path))
    }
    try Fixture.write(claudeHooks, to: kit.appendingPathComponent("hooks/hooks.json"))
    try Fixture.skill(in: kit, "own")
    try Fixture.agent(in: kit, "own")
    try Fixture.mcp(in: kit, #"{"mcpServers": {"own": {"command": "node"}}}"#)

    let rootHooks = [
      "Claude Code": claudeHooks,
      "Cursor": #"{"version": 1, "hooks": {"stop": [{"command": "notify"}]}}"#,
      "agy": #"{"kit": {"Stop": [{"command": "notify"}]}}"#,
      "GitHub Copilot":
        #"{"hooks": {"sessionEnd": [{"type": "command", "bash": "notify", "timeoutSec": 5}]}}"#,
    ]
    for (format, json) in rootHooks {
      try Fixture.hooks(in: kit, json)

      let catalog = loadExtensionCatalog(
        userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

      XCTAssertEqual(catalog.runtime.skills.map(\.name.rawValue), ["kit:own"], format)
      XCTAssertEqual(catalog.runtime.agents.map(\.name.rawValue), ["kit:own"], format)
      XCTAssertEqual(catalog.runtime.mcpServers.map(\.name), ["own"], format)
      XCTAssertEqual(catalog.runtime.hooks, [], format)
      XCTAssertFalse(catalog.runtime.userRuntimeIncomplete, format)
      let plugin = try XCTUnwrap(catalog.plugin("kit", .user)?.plugin)
      XCTAssertEqual(
        plugin.diagnostics.map { "\($0.severity):\($0.code)" }.sorted(),
        ["commands", "hooks", "lspServers", "rules"].map {
          "note:\(HarnessExtensionDiagnosticCode.unsupportedComponent($0))"
        }, format)
      XCTAssertEqual(plugin.package?.diagnostics, [], format)
    }
  }
}
