import XCTest

@testable import Orbe

final class PrLayoutTests: OrbeTestCase {
  private let paths = [
    "src/b.swift", "README.md", "src/a/x.swift", "docs/z.md", "Z.txt", "src/a/y.swift",
  ]

  private func files(_ paths: [String]) -> [GitHubPullRequestContent.File] {
    paths.map { .init(path: $0, change: .modified, isViewed: false) }
  }

  private func build(
    _ paths: [String], asTree: Bool = true, closed: Set<String> = [],
    matches: @escaping (String) -> Bool = { _ in true }, keep: String? = nil
  ) -> PrLayout {
    PrLayout.build(
      PrChangedFiles(files(paths)).order(asTree: asTree).files, asTree: asTree,
      matches: { matches($0.path) }, keep: keep, isClosed: closed.contains)
  }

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

  func testFilteringReshapesTheChains() {
    let layout = build(paths, matches: { $0.hasSuffix("x.swift") })
    XCTAssertEqual(rows(layout), ["overview", "folder 0 src/a", "file 1 src/a/x.swift"])
  }

  func testAKeptFileStaysEvenIfFilteredOut() {
    let none = build(paths, matches: { _ in false })
    XCTAssertEqual(rows(none), ["overview"])
    XCTAssertTrue(none.filesRows.isEmpty)

    let kept = build(paths, asTree: false, matches: { _ in false }, keep: "Z.txt")
    XCTAssertEqual(rows(kept), ["overview", "file 0 Z.txt"])
  }

  func testTheListIsFlatInPathOrder() {
    XCTAssertEqual(
      rows(build(paths, asTree: false)),
      [
        "overview", "file 0 README.md", "file 0 Z.txt", "file 0 docs/z.md", "file 0 src/b.swift",
        "file 0 src/a/x.swift", "file 0 src/a/y.swift",
      ])
  }
}
