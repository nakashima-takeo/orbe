import XCTest

@testable import Orbe

/// PR のパネルの変更ファイルの列の行の組（`PrLayout.build`）と、コミットの列の先頭注記（`CommitListLayout.build`）——
/// 先頭の「概要」の行、変更ファイルのツリーとリストの並び、フォルダの連なり、フォルダの配下のファイル、絞り込みと残すファイル、
/// 250 件超過時の先頭注記。
///
/// 壊れると何が起きるか: ツリーでフォルダとファイルが混ざって並ぶ・深いファイルがフォルダの外に出る。1 つしか子の無い
/// フォルダが 1 段ずつ並んで列が長くなる・連なりの途中の段の開閉や選択が別の行に当たる。フォルダのチェックと「確認済みの
/// 数」が孫のファイルを数えず、まとめて付けても孫が残る。絞り込みで本体のファイルの行が消える。250 件を超える PR で、
/// 見えていないコミットがあることが分からない。
final class PrLayoutTests: OrbeTestCase {
  private let paths = [
    "src/b.swift", "README.md", "src/a/x.swift", "docs/z.md", "Z.txt", "src/a/y.swift",
  ]

  private func files(_ paths: [String]) -> [GitHubPullRequestContent.File] {
    paths.map { .init(path: $0, change: .modified, isViewed: false) }
  }

  /// `paths` の行の組（並びは PR ごとの状態と同じく `PrChangedFiles` から作る）。
  private func build(
    _ paths: [String], asTree: Bool = true, closed: Set<String> = [],
    matches: @escaping (String) -> Bool = { _ in true }, keep: String? = nil
  ) -> PrLayout {
    PrLayout.build(
      PrChangedFiles(files(paths)).order(asTree: asTree).files, asTree: asTree,
      matches: { matches($0.path) }, keep: keep, isClosed: closed.contains)
  }

  /// 行を「種類 字下げ 名前」の字にする（フォルダは連なりの段と開閉も）。
  private func rows(_ layout: PrLayout) -> [String] {
    layout.items.map {
      switch $0 {
      case .overview: "overview"
      case .folder(_, let names, let depth, let isOpen, _):
        "folder \(depth) \(names.joined(separator: "/"))\(isOpen ? "" : " 畳")"
      case .file(let path, _, let depth): "file \(depth) \(path)"
      }
    }
  }

  private func descendants(of folder: String, in layout: PrLayout) -> Set<String>? {
    for item in layout.items {
      if case .folder(folder, _, _, _, let files) = item { return Set(files) }
    }
    return nil
  }

  /// 先頭は「概要」の行。ツリーはどの段でもフォルダが先・名前順で、フォルダは配下のすべてのファイル（孫を含む）を持つ。
  /// 畳んだフォルダは子の行を出さないが、配下のファイルは持ったまま。
  func testTheTreePutsFoldersFirstAndEachFolderHoldsAllItsFiles() throws {
    let open = build(paths)
    XCTAssertEqual(
      rows(open),
      [
        "overview",
        "folder 0 docs", "file 1 docs/z.md",
        "folder 0 src", "folder 1 a", "file 2 src/a/x.swift", "file 2 src/a/y.swift",
        "file 1 src/b.swift",
        "file 0 README.md", "file 0 Z.txt",
      ])
    XCTAssertEqual(
      descendants(of: "src", in: open), ["src/b.swift", "src/a/x.swift", "src/a/y.swift"])
    XCTAssertEqual(descendants(of: "src/a", in: open), ["src/a/x.swift", "src/a/y.swift"])

    let closed = build(paths, closed: ["src"])
    XCTAssertEqual(
      rows(closed),
      [
        "overview", "folder 0 docs", "file 1 docs/z.md", "folder 0 src 畳", "file 0 README.md",
        "file 0 Z.txt",
      ])
    XCTAssertEqual(
      descendants(of: "src", in: closed), ["src/b.swift", "src/a/x.swift", "src/a/y.swift"])
  }

  /// 1 つしか子の無いフォルダが続く所は 1 行にまとめ、どの段のパスからもその行を引ける。どの段を畳んでも、その行が畳まれる。
  /// 親の行は、連なりの段を飛ばした祖先の行。
  func testAChainOfSingleChildFoldersIsOneRow() {
    let paths = [
      "Sources/Orbe/App/Layout/AppShell.swift", "Sources/Orbe/Features/Editor/Bar.swift",
    ]
    let layout = build(paths)
    XCTAssertEqual(
      rows(layout),
      [
        "overview", "folder 0 Sources/Orbe", "folder 1 App/Layout",
        "file 2 Sources/Orbe/App/Layout/AppShell.swift", "folder 1 Features/Editor",
        "file 2 Sources/Orbe/Features/Editor/Bar.swift",
      ])
    XCTAssertEqual(layout.index[.folder("Sources")], layout.index[.folder("Sources/Orbe")])
    XCTAssertEqual(layout.index[.folder("Sources/Orbe/App")], 2)
    XCTAssertEqual(layout.parent(of: 2), 1)
    XCTAssertNil(layout.parent(of: 1), "いちばん上の段")

    XCTAssertEqual(rows(build(paths, closed: ["Sources"]))[1], "folder 0 Sources/Orbe 畳")
  }

  /// 連なりは置くファイルで決まる——絞り込みで子が 1 つになれば、まとまる。
  func testFilteringReshapesTheChains() {
    let layout = build(paths, matches: { $0.hasSuffix("x.swift") })
    XCTAssertEqual(rows(layout), ["overview", "folder 0 src/a", "file 1 src/a/x.swift"])
  }

  /// 絞り込みに合わないファイルは置かないが、残すファイル（本体のファイル）は合わなくても置く。「概要」の行はいつも置く。
  func testAKeptFileStaysEvenIfFilteredOut() {
    let none = build(paths, matches: { _ in false })
    XCTAssertEqual(rows(none), ["overview"])
    XCTAssertTrue(none.filesRows.isEmpty)

    let kept = build(paths, asTree: false, matches: { _ in false }, keep: "Z.txt")
    XCTAssertEqual(rows(kept), ["overview", "file 0 Z.txt"])
  }

  /// リストはフォルダの行を持たず、すべてのファイルを字下げ無しにパス順（同じ階層ではファイルが先）で並べる。
  func testTheListIsFlatInPathOrder() {
    XCTAssertEqual(
      rows(build(paths, asTree: false)),
      [
        "overview", "file 0 README.md", "file 0 Z.txt", "file 0 docs/z.md", "file 0 src/b.swift",
        "file 0 src/a/x.swift", "file 0 src/a/y.swift",
      ])
  }

  /// 総数が読めたコミットより多ければ、コミットの列の先頭に欠けの行（数は差）を置き、最初のコミットの印を付けない（前に
  /// 見えていないコミットがある）。同じなら置かず、先頭のコミットが最初のコミット。
  func testHiddenCommitsAreAnnouncedFirst() {
    let commits = { (count: Int) in
      (0..<count).map {
        CommitSummary(
          oid: "c\($0)", subject: "コミット \($0)", author: "me", authoredAt: nil, isMerge: false,
          isUnpushed: false)
      }
    }
    let sample = commits(3)
    let truncated = CommitListLayout.build(
      commits: sample, leadingNote: .olderCommits(2), hasMore: false, expanded: [], details: [:],
      activeOid: nil)
    XCTAssertEqual(truncated.items[0], .leadingNote(.olderCommits(2)))
    XCTAssertEqual(
      truncated.items[1],
      .commit(sample[0], isFirst: false, isLast: false, isExpanded: false, isActive: false))

    let whole = CommitListLayout.build(
      commits: sample, leadingNote: nil, hasMore: false, expanded: [], details: [:],
      activeOid: nil)
    XCTAssertEqual(whole.items.count, 3)
    XCTAssertEqual(
      whole.items[0],
      .commit(sample[0], isFirst: true, isLast: false, isExpanded: false, isActive: false))
  }
}
