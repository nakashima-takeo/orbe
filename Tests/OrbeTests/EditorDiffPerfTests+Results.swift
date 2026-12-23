import AppKit
import OrbeEditorCore
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 裏の結果を受け取る計測。
extension EditorDiffPerfTests {
  /// 作業ツリー diff に 1 字打った後、裏の結果（行の比べと構文）を受け取り、面へ渡し終えるまでの main のスレッドの CPU
  /// 時間。本文は 1MB の Swift。diff は、変更が数十か所のものと、編集の数が上限に近いもの。変えた行に打てば変わった字だけが
  /// 替わり、インラインの変えていない行に打てば、打つたびに 1 行がまとまった行になって並びを置き直す。打鍵の関門はキーを
  /// 受けてから戻るまでを測るので、この仕事を含まない。記録して、基準と比べる。
  func testReceivingResultsInADiff() throws {
    let source = EditorTypingPerfTests.swiftSource(bytes: 1_000_000)
    let lines = source.components(separatedBy: "\n")
    let repo = try TempGitRepo()
    try repo.write("big.swift", source)
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "big"]).isSuccess)
    for (label, every) in [("tens of changes", 1000), ("edits near the bound", 9)] {
      let changed = lines.enumerated().map { $0 % every == 3 ? $1 + " // changed" : $1 }
        .joined(separator: "\n")
      for (mode, target) in [
        (EditorDiff.Mode.side, Target.changed), (.inline, .changed), (.inline, .unchanged),
      ] {
        try repo.write("big.swift", changed)
        let place = target == .changed ? "\(mode)" : "\(mode) in an unchanged line"
        try measureResults(repo, mode: mode, target: target, "receive 1MB \(place) \(label)")
      }
    }
  }

  private func measureResults(
    _ repo: TempGitRepo, mode: EditorDiff.Mode, target: Target, _ name: String
  ) throws {
    let (tab, window) = diffWindow(repo, width: mode == .side ? 1400 : 1200)
    defer {
      tab.group.editor.closeDiff(on: .changes)
      window.orderOut(nil)
      window.contentView = nil
    }
    let diff = try tab.group.editor.openDiff(
      EditorDiff.Key(root: repo.root, path: "big.swift", kind: .workingTree))
    settle(diff, name)
    XCTAssertEqual(diff.presented, mode, "前提: 見せ方")
    let document = try XCTUnwrap(diff.document)
    XCTAssertTrue(pumpUntilCaughtUp(document))
    let surface = document.surface
    window.makeFirstResponder(surface.placeView)
    surface.selectedRange = Self.caret(in: document, target: target)
    let times = (0..<9).map { _ -> (cpu: Double, wall: Double) in
      if target == .unchanged {
        surface.selectedRange = Self.caret(in: document, target: target)
      }
      surface.placeView.keyDown(with: .key("x", []))
      return mainTime { XCTAssertTrue(document.waitUntilCaughtUp(timeout: 60)) }
    }
    reportTimes(name, times)
  }
}
