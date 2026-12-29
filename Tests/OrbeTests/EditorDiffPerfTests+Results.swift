import AppKit
import OrbeEditorCore
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffPerfTests {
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
