import XCTest

@testable import Orbe

/// 回答の本文から、どの文字列をリンクの候補にするかの規則を守る。
///
/// 壊れると何が起きるか。書かれたものと違うファイルやフォルダが開く。時刻や比率が実在確認に回る。本文のパスがリンクにならない。
@MainActor
final class HarnessMarkdownLinkTests: OrbeTestCase {
  func testPlainTextPaths() {
    let cases: [(String, [String])] = [
      ("詳細はSources/Foo.swift:42を参照", ["Sources/Foo.swift:42 → Sources/Foo.swift L42"]),
      ("範囲は a/b.swift#L3-L9 です", ["a/b.swift#L3-L9 → a/b.swift L3-L9"]),
      ("(docs/a.md)。", ["docs/a.md → docs/a.md"]),
      ("docs/、", ["docs/ → docs/"]),
      ("場所:/abs/a.swift", ["/abs/a.swift → /abs/a.swift"]),
      (
        "file:///a/b%20c.md#L7 と x/y.md",
        ["file:///a/b%20c.md#L7 → /a/b c.md L7", "x/y.md → x/y.md"]
      ),
      ("docs/設計.md", []),
      ("本番.env", []),
      ("Sources/…/Foo.swift", []),
      ("docs/<name>.md", []),
      ("docs/... と docs/*強調*.md", []),
      ("12:30 と 16:9 と 3/4", []),
      ("file://remote/a.md と file:///a.md?x=1", []),
      ("and/or", ["and/or → and/or"]),
    ]
    for (text, expected) in cases {
      XCTAssertEqual(localPaths(in: text), expected, text)
    }
  }

  func testInlineCodeAndExplicitDestinations() {
    let cases: [(String, [String])] = [
      ("`docs/設計 書.md:12`", ["docs/設計 書.md:12 → docs/設計 書.md L12"]),
      ("`file://localhost/a.md`", ["file://localhost/a.md → /a.md"]),
      ("`let x = 1`", []),
      ("`12:30`", []),
      ("[許諾](LICENSE)", ["許諾 → LICENSE"]),
      ("[設計](docs/%E8%A8%AD%E8%A8%88.md#L5)", ["設計 → docs/設計.md L5"]),
      ("[外部](vscode://file/a.md)", []),
      ("[不正](file:///a.md#heading)", []),
      ("[`a/b.md`](https://example.com)", []),
      ("[不可視](docs/a%E2%80%AEb.md)", []),
    ]
    for (text, expected) in cases {
      XCTAssertEqual(localPaths(in: text), expected, text)
    }
  }

  func testCandidateMayGrowOnlyBeforeTrailingPunctuation() {
    for following in ["", ":", ".", ")", "')."] {
      XCTAssertTrue(HarnessMarkdownLink.mayGrow(before: following), following)
    }
    for following in [" ", " (", "を", ". 次"] {
      XCTAssertFalse(HarnessMarkdownLink.mayGrow(before: following), following)
    }
  }

  /// 候補を「本文の文字列 → パス 行指定」で並べる。
  private func localPaths(in markdown: String) -> [String] {
    guard case .paragraph(let runs)? = HarnessMarkdown.blocks(markdown).first else { return [] }
    return runs.compactMap { run in
      guard case .localPath(let reference)? = run.link else { return nil }
      let lines = reference.lines.map { " \($0.fragment)" } ?? ""
      return "\(run.text) → \(reference.path)\(lines)"
    }
  }
}
