import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 落とされたファイルのパスの整形。
///
/// 壊れると何が起きるか。エージェントが作業フォルダから辿れないパスが入る。空白入りのパスが 2 つに割れて読まれる。
final class HarnessDroppedPathsTests: OrbeTestCase {
  func testPathsAreRelativeToCwdInsideWorktreeAndAbsoluteOutside() throws {
    let base = TestScratch.caseDir
    let repo = base.appendingPathComponent("repo")
    for dir in ["repo/.git", "repo/app", "repo/docs", "repo-2", "work"] {
      try FileManager.default.createDirectory(
        at: base.appendingPathComponent(dir), withIntermediateDirectories: true)
    }
    try FileManager.default.createSymbolicLink(
      at: repo.appendingPathComponent("link"),
      withDestinationURL: base.appendingPathComponent("repo-2"))
    try FileManager.default.createDirectory(
      at: base.appendingPathComponent("links/deep"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: base.appendingPathComponent("links/deep/alias"), withDestinationURL: repo)
    let sibling = base.appendingPathComponent("repo-2/a.md")
    let cases: [String: [(dropped: URL, expected: String)]] = [
      "repo": [
        (repo.appendingPathComponent("docs/a.md"), "docs/a.md"),
        (repo.appendingPathComponent("docs", isDirectory: true), "docs"),
        (repo.appendingPathComponent("link"), "link"),
        (repo, repo.path),
        (sibling, sibling.path),
      ],
      "repo/app": [
        (repo.appendingPathComponent("docs/a.md"), "../docs/a.md"),
        (repo, repo.path),
      ],
      "links/deep/alias": [
        (repo.appendingPathComponent("docs/a.md"), "docs/a.md"),
        (base.appendingPathComponent("links/deep/alias/docs/a.md"), "docs/a.md"),
      ],
      "work": [
        (base.appendingPathComponent("work/x.txt"), "x.txt"),
        (sibling, sibling.path),
      ],
    ]
    for (cwd, drops) in cases {
      for (dropped, expected) in drops {
        XCTAssertEqual(
          HarnessDroppedPaths.text(for: [dropped], cwd: base.appendingPathComponent(cwd).path),
          expected, "cwd: \(cwd)")
      }
    }
  }

  func testQuotesOnlyWhenNeededAndDropsControlCharacters() {
    let cases: [(names: [String], expected: String)] = [
      (["設計 メモ.md", "b.md"], "\"設計 メモ.md\" b.md"),
      (["全角\u{3000}空白.md"], "\"全角\u{3000}空白.md\""),
      (["a\"b\\c.md"], "\"a\\\"b\\\\c.md\""),
      (["a\\b(c).md"], "a\\b(c).md"),
      (["a\nb\tc.md"], "abc.md"),
      (["a\u{200D}b.md"], "a\u{200D}b.md"),
    ]
    for (names, expected) in cases {
      let urls = names.map { URL(fileURLWithPath: "/orbe-none/work").appendingPathComponent($0) }
      XCTAssertEqual(HarnessDroppedPaths.text(for: urls, cwd: "/orbe-none/work"), expected)
    }
  }
}
