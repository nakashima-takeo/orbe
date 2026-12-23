import AppKit
import OrbeEditorCore
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 裏の結果を受け取る計測。
extension EditorDiffPerfTests {
  /// 並列の作業ツリー diff の変えた行に 1 字打った後、裏の結果（行の比べと構文）を受け取り、面へ渡し終えるまでの main の
  /// スレッドの CPU 時間。本文は 1MB の Swift で、変更が数十か所の diff と、編集の数が上限に近い diff。打つ字は区間を変え
  /// ない。打鍵の関門はキーを受けてから戻るまでを測るので、この仕事を含まない。記録して、基準と比べる。
  func testReceivingResultsInASideBySideDiff() throws {
    let source = EditorTypingPerfTests.swiftSource(bytes: 1_000_000)
    let lines = source.components(separatedBy: "\n")
    let repo = try TempGitRepo()
    try repo.write("big.swift", source)
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "big"]).isSuccess)
    for (label, every) in [("tens of changes", 1000), ("edits near the bound", 9)] {
      let name = "receive 1MB side \(label)"
      try repo.write(
        "big.swift",
        lines.enumerated().map { $0 % every == 3 ? $1 + " // changed" : $1 }
          .joined(separator: "\n"))
      let (tab, window) = diffWindow(repo, width: 1400)
      defer {
        tab.group.editor.closeDiff(on: .changes)
        window.orderOut(nil)
        window.contentView = nil
      }
      let diff = try tab.group.editor.openDiff(
        EditorDiff.Key(root: repo.root, path: "big.swift", kind: .workingTree))
      settle(diff, name)
      XCTAssertEqual(diff.presented, .side, "前提: 並列")
      let document = try XCTUnwrap(diff.document)
      XCTAssertTrue(pumpUntilCaughtUp(document))
      let surface = document.surface
      window.makeFirstResponder(surface.placeView)
      surface.selectedRange = Self.caret(in: document, target: .changed)
      let times = (0..<9).map { _ -> (cpu: Double, wall: Double) in
        surface.placeView.keyDown(with: .key("x", []))
        return mainTime { XCTAssertTrue(document.waitUntilCaughtUp(timeout: 60)) }
      }
      reportTimes(name, times)
    }
  }
}
