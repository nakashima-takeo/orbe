import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  private static let transitionSeeds: [UInt64] = [1, 2, 3]

  func testRandomTransitionsKeepTheRowsMatchingBothSides() throws {
    try runTransitions(seeds: Self.transitionSeeds.prefix(1), steps: 30)
  }

  func testRandomTransitionsKeepTheRowsMatchingBothSidesAtFullScale() throws {
    try Fuzz.skipFullScaleIfExcluded()
    try runTransitions(seeds: Self.transitionSeeds, steps: 30)
  }

  private func runTransitions(seeds: some Sequence<UInt64>, steps: Int) throws {
    var tabs: [WorkspaceTab] = []
    for seed in seeds {
      if !tabs.isEmpty { try setUpWithError() }
      let tab = tab()
      tabs.append(tab.0)
      guard try runTransitions(seed: seed, steps: steps, in: tab.0, window: tab.1) else { return }
    }
  }

  private func runTransitions(
    seed: UInt64, steps: Int, in tab: WorkspaceTab, window: NSWindow
  ) throws -> Bool {
    let session = tab.group.editor
    let pane = tab.group.view.editor
    try repo.write("other.txt", "other\n")
    let other = try session.open(repo.url("other.txt"), as: .pinned)
    try session.openDiff(id("a.txt", .workingTree))
    session.selectScreen(.changes)
    var random = SplitMix(seed: seed)
    var log: [String] = []

    for step in 0..<steps {
      let passed = Fuzz.step(self, "種 \(seed) の手順 \(log.joined(separator: " "))") {
        let shown = pane.diff
        var ops: [(String, () throws -> Void)] = [
          ("write", { try self.writeFile(self.randomText(&random)) }),
          ("write", { try self.writeFile(self.randomText(&random)) }),
          ("delete", { try self.removeEntry() }),
          ("delete", { try self.removeEntry() }),
          ("add", { self.repo.git(["add", "-A", "--", "a.txt"]) }),
          ("add", { self.repo.git(["add", "-A", "--", "a.txt"]) }),
          ("unstage", { self.repo.git(["restore", "--staged", "--", "a.txt"]) }),
          ("repository", { try self.placeRepository() }),
          ("repository", { try self.placeRepository() }),
          ("conflict", { try self.conflict() }),
          (
            shown == nil ? "show" : "hide",
            { shown == nil ? session.selectScreen(.changes) : session.show(other) }
          ),
          (
            "switch kind",
            {
              let kind = session.diff(on: .changes)?.id.kind
              try session.openDiff(
                self.id("a.txt", kind == .workingTree ? .staged : .workingTree))
              session.selectScreen(.changes)
            }
          ),
          (
            "mode",
            {
              let side = pane.fittingDiffMode == .inline
              self.resize(window, width: side ? Self.sideWidth : 900)
            }
          ),
        ]
        let (name, op) = ops[random.next(below: ops.count)]
        log.append("\(step):\(name)")
        FileHandle.standardError.write(Data("遷移 種 \(seed) \(log.joined(separator: " "))\n".utf8))
        try op()

        let truth = try readTruth()
        if let mismatch = settle(pane, truth: truth) {
          XCTFail("種 \(seed) の手順 \(log.joined(separator: " ")) の後: \(mismatch)")
        }
      }
      guard passed else { return false }
    }
    return true
  }

  private func settle(_ pane: EditorPaneView, truth: Truth) -> String? {
    var mismatch: String?
    waitUntil(10) {
      mismatch = self.mismatch(pane.diff, truth: truth, mode: pane.fittingDiffMode)
      return mismatch == nil
    }
    return mismatch
  }

  private func randomText(_ random: inout SplitMix) -> String {
    let words = ["one", "two", "three", "four", "x"]
    return (0..<random.next(below: 5)).map { _ in words[random.next(below: words.count)] + "\n" }
      .joined()
  }

  private var entry: URL { URL(fileURLWithPath: repo.root).appendingPathComponent("a.txt") }

  private func removeEntry() throws {
    if FileManager.default.fileExists(atPath: entry.path) {
      try FileManager.default.removeItem(at: entry)
    }
  }

  private func writeFile(_ text: String) throws {
    var isDirectory: ObjCBool = false
    if FileManager.default.fileExists(atPath: entry.path, isDirectory: &isDirectory),
      isDirectory.boolValue
    {
      try FileManager.default.removeItem(at: entry)
    }
    try repo.write("a.txt", text)
  }

  private func placeRepository() throws {
    let prepared = TestScratch.caseDir.appendingPathComponent("nested-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: prepared, withIntermediateDirectories: true)
    for args in [
      ["init", "-q", "-b", "main", prepared.path],
      [
        "-C", prepared.path, "-c", "user.email=t@e", "-c", "user.name=t", "commit", "-q",
        "--allow-empty", "-m", UUID().uuidString,
      ],
    ] {
      XCTAssertTrue(repo.git(args).isSuccess, "\(args)")
    }
    try removeEntry()
    try FileManager.default.moveItem(at: prepared, to: entry)
  }

  private func conflict() throws {
    let blobs = try ["base\n", "ours\n", "theirs\n"].map { text in
      let output = GitRunner.shared.runSync(
        ["hash-object", "-w", "--stdin"], cwd: repo.dir.path, stdin: Data(text.utf8))
      XCTAssertTrue(output.isSuccess)
      return try XCTUnwrap(output.stdoutText.split(separator: "\n").first.map(String.init))
    }
    let info =
      "0 \(String(repeating: "0", count: blobs[0].count))\ta.txt\n"
      + blobs.enumerated().map { "100644 \($1) \($0 + 1)\ta.txt\n" }.joined()
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["update-index", "--index-info"], cwd: repo.dir.path, stdin: Data(info.utf8)
      ).isSuccess)
  }

  private func mismatch(_ shown: EditorDiff?, truth: Truth, mode: EditorDiff.Mode) -> String? {
    guard let shown else { return nil }
    switch expectation(shown.id.kind == .workingTree ? .workingTree : .staged, truth) {
    case .unavailable(let reason):
      return shown.content == .unavailable(reason) ? nil : "中身 \(shown.content)・期待 \(reason)"
    case .sides(let old, let new):
      guard shown.content == .ready, !shown.pending else { return "中身 \(shown.content)" }
      let actualOld = shown.oldSource ?? nil
      let actualNew = shown.document.map { string($0.text) } ?? newRevisionText(shown)
      guard actualOld == old, actualNew == new else {
        return "両側 \(debug(actualOld)) → \(debug(actualNew))・期待 \(debug(old)) → \(debug(new))"
      }
      let expected = expectedLines(old: old, new: new)
      guard case .twoWay(let actual, _)? = shown.applied?.plan, actual == expected else {
        return "並び \(String(describing: shown.applied?.plan))・期待 \(expected)"
      }
      let expectedSubmodule =
        shown.id.kind == .staged
        ? truth.indexIsSubmodule : (truth.indexIsSubmodule || truth.treeIsSubmodule)
      guard shown.isSubmodule == expectedSubmodule else {
        return "サブモジュール \(shown.isSubmodule)・期待 \(expectedSubmodule)"
      }
      guard mode == .inline, let surface = shown.newSurface as? MetalTextSurface else { return nil }
      let removed = expected.remainders.flatMap(\.oldLines)
      let added = expected.remainders.flatMap(\.newLines)
      let lines = DiffRows.Side(new.map(TextRope.init)).lines
      let expectedAddedStyle =
        shown.id.kind == .staged && !expectedSubmodule
        ? DiffStyle.stagedAdded : DiffStyle.added
      let actualAdded = (0..<lines).filter { surface.rows.style(ofLine: $0) == expectedAddedStyle }
      guard removedLines(surface.rows) == removed, actualAdded == added else {
        return "面の並び 削除 \(removedLines(surface.rows))・追加 \(actualAdded)・期待 \(removed)・\(added)"
      }
      return nil
    }
  }

  private enum Expected {
    case unavailable(EditorDiff.Unavailable)
    case sides(old: String?, new: String?)
  }

  private struct Truth {
    let conflicted: Bool
    let index: String?
    let indexIsSubmodule: Bool
    let tree: String?
    let treeIsSubmodule: Bool
  }

  private struct GitReadFailure: Error, CustomStringConvertible {
    let args: [String]
    let output: GitRunner.Output
    var description: String {
      "git \(args.joined(separator: " ")) が終了コード \(output.status)・\(output.stderrText)"
    }
  }

  private func read(_ args: [String]) throws -> String {
    let output = repo.git(args)
    guard output.isSuccess else { throw GitReadFailure(args: args, output: output) }
    return output.stdoutText
  }

  private func readTruth() throws -> Truth {
    let staged = try read(["ls-files", "-s", "--", "a.txt"]).split(separator: "\n")
    let entries = staged.map { $0.split(separator: " ", maxSplits: 2).map(String.init) }
    var index: String?
    var indexIsSubmodule = false
    if let fields = entries.first, fields.count == 3 {
      indexIsSubmodule = fields[0] == "160000"
      index =
        indexIsSubmodule
        ? EditorDiff.subproject(fields[1]) : try read(["cat-file", "blob", fields[1]])
    }
    var tree: String?
    var treeIsSubmodule = false
    var isDirectory: ObjCBool = false
    if FileManager.default.fileExists(atPath: entry.path, isDirectory: &isDirectory) {
      treeIsSubmodule = isDirectory.boolValue
      tree =
        treeIsSubmodule
        ? EditorDiff.subproject(
          try read(["-C", entry.path, "rev-parse", "HEAD"]).trimmingCharacters(in: .newlines))
        : try String(contentsOf: entry, encoding: .utf8)
    }
    return Truth(
      conflicted: entries.contains { $0.count == 3 && !$0[2].hasPrefix("0") }, index: index,
      indexIsSubmodule: indexIsSubmodule, tree: tree, treeIsSubmodule: treeIsSubmodule)
  }

  private func expectation(_ kind: EditorDiff.Kind, _ truth: Truth) -> Expected {
    if truth.conflicted { return .unavailable(.conflicted) }
    if case .staged = kind { return .sides(old: "one\ntwo\nthree\nfour\n", new: truth.index) }
    if truth.index == nil, truth.tree == nil { return .unavailable(.nowhere) }
    return .sides(old: truth.index, new: truth.tree)
  }

  private func expectedLines(old: String?, new: String?) -> LineCorrespondence {
    let (oldRope, newRope) = (old.map(TextRope.init), new.map(TextRope.init))
    let isSubproject = { (text: String?) in text?.hasPrefix("Subproject commit ") == true }
    if let old, let new, isSubproject(old) != isSubproject(new) {
      return LineCorrespondence(hunks: [
        LineHunk(old: 0..<DiffRows.Side(oldRope).lines, new: 0..<DiffRows.Side(newRope).lines)
      ])
    }
    return LineCorrespondence(DiffRows.comparison(old: oldRope, new: newRope))
  }

  private func newRevisionText(_ diff: EditorDiff) -> String? {
    diff.newRevisionSide.isAbsent ? nil : diff.newRevision.map { string($0.text) }
  }

  private func string(_ text: TextRope) -> String {
    String(decoding: text.contiguousUnits(), as: UTF16.self)
  }

  private func string(_ text: TextRope?) -> String? { text.map(string) }

  private func debug(_ text: String?) -> String { text.map { "\"\($0)\"" } ?? "無し" }
}
