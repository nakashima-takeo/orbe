import XCTest

@testable import Orbe

final class HarnessMarketplaceTests: OrbeTestCase {
  func testItemFolderFollowsTheRulesOfItsDefinitionFormat() throws {
    let cases: [ItemCase] = [
      ItemCase(.claude, #""./""#, .folder(["market"])),
      ItemCase(.claude, #""./kits/sales""#, .folder(["market", "kits", "sales"])),
      ItemCase(.claude, #""sales""#, .otherSource("sales")),
      ItemCase(.claude, root: "./kits", #""sales""#, .folder(["market", "kits", "sales"])),
      ItemCase(.claude, root: "./kits", #""./sales""#, .folder(["market", "sales"])),
      ItemCase(.cursor, #""sales""#, .folder(["market", "sales"])),
      ItemCase(.cursor, root: "kits", #""./sales""#, .folder(["market", "kits", "sales"])),
      ItemCase(.claude, #""./../sales""#, .unresolvable),
      ItemCase(.claude, root: "../kits", #""sales""#, .unresolvable),
      ItemCase(.cursor, #""/sales""#, .unresolvable),
      ItemCase(.claude, #""./.git""#, .unresolvable),
      ItemCase(.claude, "null", .unresolvable),
      ItemCase(
        .cursor, #""https://example.com/sales.git""#,
        .otherSource("https://example.com/sales.git")),
      ItemCase(
        .claude, #"{"source": "url", "url": "https://example.com/sales.git"}"#,
        .otherSource("https://example.com/sales.git")),
      ItemCase(
        .claude,
        #"{"source": "git-subdir", "url": "acme/kits", "path": "plugins/sales", "ref": "v2"}"#,
        .otherSource("acme/kits · plugins/sales · v2")),
    ]
    for item in cases {
      let metadata = item.root.map { #"{"pluginRoot": "\#($0)"}"# } ?? "{}"
      let definition =
        #"{"metadata": \#(metadata), "plugins": [{"name": "sales", "source": \#(item.source)}]}"#
      let marketplace = try HarnessMarketplace.parse(
        [item.format: Data(definition.utf8)], at: "market")
      XCTAssertEqual(
        marketplace?.entry(named: "sales")?.placement, item.placement,
        "\(item.format) \(definition)")
    }
  }

  func testClaudeDefinitionWinsForItemsListedInBothFormats() throws {
    let claude = #"{"plugins": [{"name": "sales", "source": "./claude"}]}"#
    let cursor =
      #"{"plugins": [{"name": "sales", "source": "cursor"}, {"name": "design", "source": "design"}]}"#

    let marketplace = try HarnessMarketplace.parse(
      [.claude: Data(claude.utf8), .cursor: Data(cursor.utf8)], at: nil)

    XCTAssertEqual(marketplace?.entries.map(\.name), ["sales", "design"])
    XCTAssertEqual(
      marketplace?.entries.map(\.placement), [.folder(["claude"]), .folder(["design"])])
  }

  func testItemInTheRepositoryWinsOverTheSameItemElsewhere() throws {
    let elsewhere =
      #"{"plugins": [{"name": "sales", "source": {"source": "npm", "package": "x"}}]}"#
    let inside = #"{"plugins": [{"name": "sales", "source": "./sales"}]}"#

    for (claude, cursor) in [(elsewhere, inside), (inside, elsewhere)] {
      let marketplace = try HarnessMarketplace.parse(
        [.claude: Data(claude.utf8), .cursor: Data(cursor.utf8)], at: nil)
      XCTAssertEqual(marketplace?.entries.map(\.placement), [.folder(["sales"])])
    }
  }

  private struct ItemCase {
    let format: HarnessMarketplaceFormat
    let root: String?
    let source: String
    let placement: HarnessMarketplace.Placement

    init(
      _ format: HarnessMarketplaceFormat, root: String? = nil, _ source: String,
      _ placement: HarnessMarketplace.Placement
    ) {
      (self.format, self.root, self.source, self.placement) = (format, root, source, placement)
    }
  }
}
