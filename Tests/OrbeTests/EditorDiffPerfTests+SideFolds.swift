import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 畳みの数に比例する仕事を捉える、並列の作業ツリー diff の計測（記録する。関門にかけない）。本文は、10 行ごとに 1 行を
/// 足した 1MB の Swift（畳みが数千）と、20 行に 1 行を書き換えた、片側の幅でどの行も 2 段になる ASCII（畳みが数百）——
/// `testTypingInASideBySideDiff` の「詰め物の塊が数千」と「どの行も 2 段」と同じ本文。壊れると、畳みの多い diff で、行の
/// 数を変える打鍵、開く操作、幅を変える操作のたびに、畳みの数に比例して遅くなる。
extension EditorDiffPerfTests {
  /// 文脈の行で、Enter と行頭の Backspace を交互に打つ（打鍵のたびに行の数が変わる）。測り方は
  /// `testTypingInASideBySideDiff` と同じ。
  func testLineChangingTypingInASideBySideDiffWithManyFolds() throws {
    let warm = try openEditor("warm\n")
    warm.document.surface.placeView.keyDown(with: .key("/", []))
    warm.window.orderOut(nil)
    let repo = try foldedDiffRepo()
    var strokes = Strokes(
      place: { Self.unindentedContextCaret(in: $0) },
      keys: Array(repeating: ["\r", "\u{7f}"], count: 16).flatMap { $0 })
    strokes.lineChange = 0
    for (label, file) in Self.foldedFiles {
      let name = "\(label) line-changing side"
      let cpu = try typeInWorkingTreeDiff(repo, file: file, mode: .side, strokes, name)
      reportKeystrokes(name, cpu, gated: false)
    }
  }

  /// 並列で開いて配置が終わるまで（`testOpeningASideBySideDiff` の、文書を初めて開く 1 回と同じ測り方）を 3 回測り、開いた
  /// diff の窓の幅を 1 回変えて配置が終わるまでを 3 回測る（窓 1400 と 1600 を行き来する。どちらも並列）。
  func testOpeningAndResizingASideBySideDiffWithManyFolds() throws {
    let repo = try foldedDiffRepo()
    let (tab, window) = diffWindow(repo, width: 1400)
    defer {
      window.orderOut(nil)
      window.contentView = nil
    }
    let session = tab.group.editor
    for (label, file) in Self.foldedFiles {
      let key = EditorDiff.Key(root: repo.root, path: file, kind: .workingTree)
      let name = "\(label) side"
      var opened: [(cpu: Double, wall: Double)] = []
      for _ in 0..<3 {
        opened.append(try mainTime { settle(try session.openDiff(key, keeping: nil), name) })
        if let document = session.diff(on: .changes)?.document {
          XCTAssertTrue(pumpUntilCaughtUp(document))
        }
        session.closeDiff(on: .changes)
      }
      reportTimes("open \(name) first", opened)
      let diff = try session.openDiff(key, keeping: nil)
      settle(diff, name)
      var resized: [(cpu: Double, wall: Double)] = []
      for width in [1600, 1400, 1600] as [CGFloat] {
        resized.append(
          mainTime {
            window.setContentSize(NSSize(width: width, height: window.frame.height))
            window.contentView?.layoutSubtreeIfNeeded()
            settle(diff, name)
          })
        XCTAssertEqual(diff.presented, .side, "\(name): 前提: 並列のまま")
      }
      reportTimes("resize \(name)", resized)
      if let document = diff.document { XCTAssertTrue(pumpUntilCaughtUp(document)) }
      session.closeDiff(on: .changes)
      window.setContentSize(NSSize(width: 1400, height: window.frame.height))
    }
  }

  /// 文書 `document` の真ん中から下で、変更区間に接しない、字下げの無い行の打つ所（→ `contextCaret`）。字下げの無い行で
  /// 打つ Enter は字下げを足さないので、続く行頭の Backspace が割った行をつなぎ直す。
  static func unindentedContextCaret(in document: EditorDocument) -> NSRange {
    let text = document.text
    var caret = contextCaret(in: document, from: text.lineCount / 2)
    var row = text.row(containing: caret.location)
    while text.substring(NSRange(location: text.lineStart(row), length: 1)) == " " {
      caret = contextCaret(in: document, from: row + 1)
      row = text.row(containing: caret.location)
    }
    return caret
  }

  /// 畳みの多い diff の場面の名前とファイル。
  static let foldedFiles = [
    ("1MB diff with thousands of folds", "added.swift"),
    ("1MB two-segment diff with hundreds of folds", "wide.swift"),
  ]

  /// `foldedFiles` の作業ツリーの変更を持つ根——`added.swift`（1MB の Swift の 10 行ごとに 1 行を足す）と `wide.swift`
  /// （長さ 96 の ASCII 10,400 行のうち 20 行に 1 行を書き換える）。
  private func foldedDiffRepo() throws -> TempGitRepo {
    let repo = try TempGitRepo()
    let swift = EditorTypingPerfTests.swiftSource(bytes: 1_000_000).components(separatedBy: "\n")
    let ascii = Self.asciiLines(count: 10_400, length: 96)
    try repo.write("added.swift", swift.joined(separator: "\n"))
    try repo.write("wide.swift", ascii.joined(separator: "\n"))
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "big"]).isSuccess)
    try repo.write("added.swift", Self.adding(Self.addedLine, every: 10, to: swift))
    try repo.write(
      "wide.swift",
      ascii.enumerated().map { $0 % 20 == 3 ? $1 + " changed" : $1 }.joined(separator: "\n"))
    return repo
  }
}
