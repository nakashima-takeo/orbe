import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class FileTreePerfTests: OrbeTestCase {
  private static let folders = 2_000
  private static let rounds = 21
  private static let allowance = 2.0

  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["ORBE_EDITOR_PERF"] == "1", "ORBE_EDITOR_PERF=1 で走る")
  }

  private var services: [RootFiles] = []

  override func tearDownWithError() throws {
    services = []
    try super.tearDownWithError()
  }

  private func bigTrees() throws -> (git: FileTree, plain: FileTree) {
    let repo = try TempGitRepo(name: "tree", initialCommit: false)
    let outside = TestScratch.caseDir.appendingPathComponent("plain-\(UUID().uuidString)")
    var trees: [FileTree] = []
    for dir in [repo.dir, outside] {
      let big = dir.appendingPathComponent("big")
      for index in 0..<Self.folders {
        var folder = big.appendingPathComponent(String(format: "f%04d", index))
        if index % 3 == 0 { folder.appendPathComponent("inner") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      }
      let root = GitWorktreeRoot.normalizedPath(dir.path)
      services.append(RootFiles.shared(for: root))
      let tree = FileTree(root: root)
      tree.isLive = true
      trees.append(tree)
    }
    let (git, plain) = (trees[0], trees[1])
    pumpMain(until: { self.services[0].repo != nil }, "前提: 片方の根は git の作業ツリー")
    XCTAssertNil(services[1].repo, "前提: もう片方の根は git の外")
    git.toggle("big")
    pumpMain(until: { self.chainRows(git) == Self.folders / 3 + 1 }, "前提: git の根では連なりの行が出る")
    git.toggle("big")
    plain.toggle("big")
    settle()
    XCTAssertEqual(chainRows(plain), 0, "前提: git の外の根では連なりの行が出ない")
    plain.toggle("big")
    settle()
    return (git, plain)
  }

  private func chainRows(_ tree: FileTree) -> Int {
    tree.rows.filter { !$0.chain.isEmpty }.count
  }

  private func settle() {
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
  }

  private func time(_ body: () -> Void) -> Double {
    let began = CACurrentMediaTime()
    body()
    return (CACurrentMediaTime() - began) * 1000
  }

  private static let names = 50_000

  private static func paths() -> [String] {
    (0..<names).map { index in
      String(format: "dir%02d/sub%d/file%05d.swift", index / 500, (index / 50) % 10, index)
    }
  }

  private func index() -> FileTreeFilter.Index {
    FileTreeFilter.index(
      root: TestScratch.caseDir, paths: Self.paths(), isTruncated: false)
  }

  func testMatchingFiftyThousandNames() throws {
    let index = index()
    for (label, text, expected) in [
      ("1-char", "e", FileTreeFilter.matchLimit), ("3-char", "123", nil), ("no-match", "zzq", 0),
    ] {
      var times: [Double] = []
      for _ in 0..<9 {
        var result: FileTreeFilter.Result?
        times.append(time { result = FileTreeFilter.result(of: index, text: text) })
        if let expected { XCTAssertEqual(result?.matchCount, expected, label) }
      }
      reportPerf("P1", label, times)
      XCTAssertLessThanOrEqual(median(times), 100, label)
    }
  }

  private func hostedExplorer() -> (FileTree, NSHostingView<AnyView>) {
    let tree = FileTree(root: GitWorktreeRoot.normalizedPath(TestScratch.caseDir.path))
    let host = NSHostingView(
      rootView: AnyView(ExplorerView(shell: EditorShellModel(), tree: tree)))
    host.frame = NSRect(x: 0, y: 0, width: 264, height: 800)
    host.layoutSubtreeIfNeeded()
    return (tree, host)
  }

  func testReceivingAResultLaysOutTheTree() throws {
    let index = index()
    for (label, texts, limit) in [
      ("10000-matches", ["e", "s"], 33.0), ("200-matches", ["1234", "2345"], 16.0),
    ] {
      let results = texts.map { FileTreeFilter.result(of: index, text: $0) }
      let (tree, host) = hostedExplorer()
      var times: [Double] = []
      for round in 0..<21 {
        let result = results[round % 2]
        tree.setFilterText(result.text)
        times.append(
          time {
            tree.filter.receive(result)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(mode: .default, before: Date())
          })
        XCTAssertEqual(tree.filter.shown?.text, result.text)
      }
      reportPerf("P2", label, times)
      let sorted = times.sorted()
      XCTAssertLessThanOrEqual(
        sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))], limit, label)
    }
  }

  func testTypingInTheFilterDoesNotWaitForTheMatch() throws {
    let (tree, host) = hostedExplorer()
    tree.filter.adopt(index())
    var times: [Double] = []
    for round in 0..<21 {
      let text = round % 2 == 0 ? "fi" : "fil"
      times.append(
        time {
          tree.setFilterText(text)
          host.layoutSubtreeIfNeeded()
          RunLoop.main.run(mode: .default, before: Date())
        })
      settle()
    }
    reportPerf("P2", "keystroke", times, digits: 2)
  }

  func testOpeningAFolderOfTwoThousandFolders() throws {
    let trees = try bigTrees()
    compare("open-2000-folders", trees) { tree in
      let elapsed = time {
        tree.toggle("big")
        _ = tree.rows
      }
      XCTAssertEqual(tree.rows.count, Self.folders + 1, "前提: 2,000 個の子が出る")
      settle()
      tree.toggle("big")
      settle()
      return elapsed
    }
  }

  func testRelistingOnShowWithTwoThousandFolders() throws {
    let trees = try bigTrees()
    trees.git.toggle("big")
    trees.plain.toggle("big")
    settle()
    compare("relist-on-show-2000-folders", trees) { tree in
      tree.isLive = false
      let elapsed = time {
        tree.isLive = true
        _ = tree.rows
      }
      settle()
      return elapsed
    }
  }

  private func compare(
    _ name: String, _ trees: (git: FileTree, plain: FileTree), _ measure: (FileTree) -> Double
  ) {
    var git: [Double] = []
    var plain: [Double] = []
    for round in 0..<Self.rounds {
      if round % 2 == 0 {
        git.append(measure(trees.git))
        plain.append(measure(trees.plain))
      } else {
        plain.append(measure(trees.plain))
        git.append(measure(trees.git))
      }
    }
    let differences = zip(git, plain).map { $0 - $1 }
    reportPerf("P3", name + "-git", git, digits: 2)
    reportPerf("P3", name + "-plain", plain, digits: 2)
    reportPerf("P3", name + "-difference", differences, digits: 2)
    XCTAssertLessThanOrEqual(median(differences), Self.allowance, name)
  }

  private func median(_ times: [Double]) -> Double {
    times.sorted()[times.count / 2]
  }
}
