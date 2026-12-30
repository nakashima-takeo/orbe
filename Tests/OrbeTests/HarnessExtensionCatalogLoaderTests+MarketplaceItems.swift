import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessExtensionCatalogLoaderTests {
  func testMarketplaceItemDefinesOrSupplementsThePluginByItsStrictness() throws {
    let manifest = #"{"name": "kit", "version": "2.0.0", "skills": "./extra"}"#

    let itemOnly = try loadPlugin(
      item: #"{"source": "./", "version": "1.0.0", "strict": false, "skills": ["./skills/a"]}"#)
    XCTAssertEqual(itemOnly.skills, ["kit:a"], "項目がリポジトリの直下を指すときは、挙げたスキルだけを読む")
    XCTAssertEqual(itemOnly.plugin?.manifest?.version, "1.0.0")

    let supplemented = try loadPlugin(
      item: #"{"source": "./kit", "version": "1.0.0", "skills": ["./added/c"]}"#,
      manifest: manifest)
    XCTAssertEqual(supplemented.skills, ["kit:a", "kit:b", "kit:c", "kit:d"])
    XCTAssertEqual(supplemented.plugin?.manifest?.version, "2.0.0", "表示の情報はマニフェストが優先")

    let manifestOnly = try loadPlugin(
      item: #"{"source": "./", "strict": false}"#, manifest: manifest)
    XCTAssertEqual(manifestOnly.skills, ["kit:a", "kit:b", "kit:d"])

    let conflicting = try loadPlugin(
      item: #"{"source": "./", "strict": false, "skills": ["./skills/a"]}"#, manifest: manifest)
    XCTAssertEqual(conflicting.skills, [])
    XCTAssertEqual(conflicting.plugin?.diagnostics.map(\.code), [.conflictingDefinitions])
  }

  private func loadPlugin(
    item: String, manifest: String? = nil
  ) throws -> (skills: [String], plugin: HarnessExtensionPlugin?) {
    let base = TestScratch.caseDir.appendingPathComponent(UUID().uuidString)
    let folder = base.appendingPathComponent("plugin")
    for path in ["skills/a", "skills/b", "added/c", "extra/d"] {
      try Fixture.write(
        "---\ndescription: 説明\n---\n", to: folder.appendingPathComponent("\(path)/SKILL.md"))
    }
    if let manifest {
      try Fixture.write(manifest, to: folder.appendingPathComponent(".claude-plugin/plugin.json"))
    }
    let itemFile = base.appendingPathComponent("marketplace-item.json")
    try Fixture.write(#"{"format": "claude", "item": \#(item)}"#, to: itemFile)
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
