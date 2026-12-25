import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffPerfTests {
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
        opened.append(try mainTime { settle(try session.openDiff(key), name) })
        if let document = session.diff(on: .changes)?.document {
          XCTAssertTrue(pumpUntilCaughtUp(document))
        }
        session.closeDiff(on: .changes)
      }
      reportTimes("open \(name) first", opened)
      let diff = try session.openDiff(key)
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

  static let foldedFiles = [
    ("1MB diff with thousands of folds", "added.swift"),
    ("1MB two-segment diff with hundreds of folds", "wide.swift"),
  ]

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
