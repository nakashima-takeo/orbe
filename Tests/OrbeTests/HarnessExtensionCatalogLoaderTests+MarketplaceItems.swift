import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessExtensionCatalogLoaderTests {
  func testMarketplaceItemDefinesOrSupplementsThePluginByItsStrictness() throws {
    let manifest = #"{"name": "kit", "version": "2.0.0", "skills": "./extra"}"#

    let itemOnly = try loadPlugin(
      item: """
        {"source": "./", "version": "1.0.0", "strict": false, "skills": ["./skills/a"],
         "mcpServers": {"x": {"command": "x"}}}
        """)
    XCTAssertEqual(itemOnly.skills, ["kit:a"], "項目がリポジトリの直下を指すときは、挙げたスキルだけを読む")
    XCTAssertEqual(itemOnly.plugin?.manifest?.version, "1.0.0")
    XCTAssertEqual(itemOnly.plugin?.package?.mcpServers.map(\.name), ["x"])

    let supplemented = try loadPlugin(
      item: """
        {"source": "./kit", "version": "1.0.0", "skills": ["./added/c"],
         "mcpServers": {"x": {"command": "x"}}}
        """,
      manifest: manifest)
    XCTAssertEqual(supplemented.skills, ["kit:a", "kit:b", "kit:c", "kit:d"])
    XCTAssertEqual(supplemented.plugin?.manifest?.version, "2.0.0", "表示の情報はマニフェストが優先")
    XCTAssertEqual(
      supplemented.plugin?.package?.mcpServers, [], "マニフェストがあれば、項目の MCP サーバーは使わない")

    let manifestOnly = try loadPlugin(
      item: #"{"source": "./", "strict": false}"#, manifest: manifest)
    XCTAssertEqual(manifestOnly.skills, ["kit:a", "kit:b", "kit:d"])

    let conflicting = try loadPlugin(
      item: #"{"source": "./", "strict": false, "skills": ["./skills/a"]}"#, manifest: manifest)
    XCTAssertEqual(conflicting.skills, [])
    XCTAssertEqual(conflicting.plugin?.diagnostics.map(\.code), [.conflictingDefinitions])

    let withServers = try loadPlugin(
      item: #"{"source": "./", "strict": false, "mcpServers": {"x": {"command": "x"}}}"#,
      manifest: manifest)
    XCTAssertEqual(withServers.skills, ["kit:a", "kit:b", "kit:d"], "MCP サーバーの宣言は衝突しない")
    XCTAssertEqual(withServers.plugin?.diagnostics, [])

    let otherFormat = try loadPlugin(
      item: #"{"source": "./", "strict": false, "skills": ["./skills/a"]}"#, manifest: manifest,
      at: ".cursor-plugin/plugin.json")
    XCTAssertEqual(otherFormat.skills, ["kit:a"], "Claude の形式のマニフェストが無ければ、項目だけで定義する")

    let cursor = try loadPlugin(
      item: #"{"source": "kit", "version": "1.0.0", "skills": ["./added/c"]}"#,
      manifest: manifest, format: "cursor")
    XCTAssertEqual(
      cursor.skills, ["kit:a", "kit:b", "kit:d"], "Cursor の項目は、マニフェストがあれば使わない")
  }

  private func loadPlugin(
    item: String, manifest: String? = nil, at manifestPath: String = ".claude-plugin/plugin.json",
    format: String = "claude"
  ) throws -> (skills: [String], plugin: HarnessExtensionPlugin?) {
    let base = TestScratch.caseDir.appendingPathComponent(UUID().uuidString)
    let folder = base.appendingPathComponent("plugin")
    for path in ["skills/a", "skills/b", "added/c", "extra/d"] {
      try Fixture.write(
        "---\ndescription: 説明\n---\n", to: folder.appendingPathComponent("\(path)/SKILL.md"))
    }
    if let manifest {
      try Fixture.write(manifest, to: folder.appendingPathComponent(manifestPath))
    }
    let itemFile = base.appendingPathComponent("marketplace-item.json")
    try Fixture.write(#"{"format": "\#(format)", "item": \#(item)}"#, to: itemFile)
    let catalog = loadExtensionCatalog(
      userRoot: base.appendingPathComponent("home"), repository: nil,
      policy: .available(
        isRepositoryTrusted: false,
        registeredPlugins: [
          HarnessRegisteredPluginLocation(
            id: "kit", folder: folder.path, marketplaceItemFile: itemFile.path)
        ], disabledPlugins: []))
    return (catalog.runtime.skills.map(\.name.rawValue), catalog.plugin("kit", .user)?.plugin)
  }
}
