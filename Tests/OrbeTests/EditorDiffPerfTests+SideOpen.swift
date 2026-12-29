import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffPerfTests {
  func testOpeningASideBySideDiff() throws {
    let (repo, files) = try sideDiffRepo()
    let (tab, window) = diffWindow(repo, width: 1400)
    defer {
      window.orderOut(nil)
      window.contentView = nil
    }
    for file in files {
      let (path, committed) = (file.path, file.committed)
      let key = EditorDiff.Key(root: repo.root, path: path, kind: .workingTree)
      let name = "open side \(file.label)"
      var first: [(cpu: Double, wall: Double)] = []
      for _ in 0..<3 {
        first.append(
          try mainTime { settle(try tab.group.editor.openDiff(key), name) })
        if let document = tab.group.editor.diff(on: .changes)?.document {
          XCTAssertTrue(pumpUntilCaughtUp(document))
        }
        tab.group.editor.closeDiff(on: .changes)
      }
      reportTimes("\(name) first", first)
      if path != "gone.swift" {
        reportTimes("\(name) after files", try openAfterFiles(tab, window, key, name))
      }
      var restaged: [(cpu: Double, wall: Double)] = []
      for k in 0..<3 {
        let diff = try tab.group.editor.openDiff(key)
        settle(diff, name)
        pumpMain(
          until: { diff.old?.text.utf8Length == committed.utf8.count && diff.isCaughtUp },
          timeout: 60, "\(name): 前提: 古い側は HEAD の版")
        settle(diff, name)
        restaged.append(try restage(repo, diff, path: path, text: committed + "staged \(k)\n"))
        tab.group.editor.closeDiff(on: .changes)
        XCTAssertTrue(repo.git(["reset", "-q", "--", path]).isSuccess)
      }
      reportTimes("\(name) restage", restaged)
    }
  }

  func testOpeningASideBySideDiffOverTheLimit() throws {
    let repo = try TempGitRepo()
    let sizes = [("over", 1_500_000), ("under", 1_150_000)]
    for (label, bytes) in sizes {
      try repo.write("\(label).swift", EditorTypingPerfTests.swiftSource(bytes: bytes))
    }
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "big"]).isSuccess)
    for (label, bytes) in sizes {
      let lines = EditorTypingPerfTests.swiftSource(bytes: bytes).components(separatedBy: "\n")
      try repo.write(
        "\(label).swift",
        lines.enumerated().map { $0 % 1000 == 3 ? $1 + " // changed" : $1 }
          .joined(separator: "\n"))
    }
    let (tab, window) = diffWindow(repo, width: 1400)
    defer {
      window.orderOut(nil)
      window.contentView = nil
    }
    for (label, bytes) in sizes {
      XCTAssertEqual(
        bytes * 2 > EditorStyle.wrapLimit, label == "over", "前提: 左右の合計と上限")
      let key = EditorDiff.Key(root: repo.root, path: "\(label).swift", kind: .workingTree)
      let name = "open side \(bytes / 1000)KB each \(label) the limit after files"
      reportTimes(name, try openAfterFiles(tab, window, key, name))
    }
  }

  func sideDiffRepo() throws -> (repo: TempGitRepo, files: [SideFile]) {
    let repo = try TempGitRepo()
    let source = EditorTypingPerfTests.swiftSource(bytes: 1_000_000)
    let paragraphs = Self.paragraphs(length: 5_000, bytes: 400_000)
    try repo.write("big.swift", source)
    try repo.write("big.md", paragraphs)
    try repo.write("gone.swift", source)
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "big"]).isSuccess)
    try repo.write(
      "big.swift",
      source.components(separatedBy: "\n").enumerated()
        .filter { index, _ in !(503..<506).contains(index % 1000) }
        .map { $0 % 1000 == 3 ? $1 + " // changed" : $1 }.joined(separator: "\n"))
    try repo.write(
      "big.md",
      Self.removingParagraphs(Self.changingParagraphs(paragraphs, every: 10), every: 20))
    try FileManager.default.removeItem(at: repo.url("gone.swift"))
    return (
      repo,
      [
        SideFile(label: "1MB diff tens of changes", path: "big.swift", committed: source),
        SideFile(label: "long-line markdown diff", path: "big.md", committed: paragraphs),
        SideFile(label: "1MB deleted file diff", path: "gone.swift", committed: source),
      ]
    )
  }

  struct SideFile {
    let label: String
    let path: String
    let committed: String
  }

  private func openAfterFiles(
    _ tab: WorkspaceTab, _ window: NSWindow, _ key: EditorDiff.Key, _ name: String
  ) throws -> [(cpu: Double, wall: Double)] {
    let session = tab.group.editor
    var times: [(cpu: Double, wall: Double)] = []
    for _ in 0..<3 {
      session.selectScreen(.files)
      let document = try session.open(key.url, as: .pinned)
      window.contentView?.layoutSubtreeIfNeeded()
      pumpMain(until: { document.surface.viewport.visibleLines > 0 }, "\(name): 面が大きさを持つ")
      (document.surface as? MetalTextSurface)?.flush()
      XCTAssertTrue(pumpUntilCaughtUp(document))
      times.append(
        try mainTime {
          let diff = try session.openDiff(key)
          session.selectScreen(.changes)
          settle(diff, name)
        })
      XCTAssertTrue(pumpUntilCaughtUp(document))
      session.closeDiff(on: .changes)
      session.close([document.url])
    }
    return times
  }

  private func restage(
    _ repo: TempGitRepo, _ diff: EditorDiff, path: String, text: String
  ) throws -> (cpu: Double, wall: Double) {
    let right = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    let hunks = try XCTUnwrap(diff.applied?.plan.changeHunks)
    let padded = try XCTUnwrap(
      hunks.first { $0.oldLines.count > $0.newLines.count }, "前提: 右に詰め物が在る")
    let pads = padded.oldLines.count - padded.newLines.count
    let top = RowPosition(line: padded.newLines.upperBound, offset: -(pads + 1) / 2)
    right.scroll(to: top)
    right.flush()
    XCTAssertEqual(right.viewport.top, top, "前提: \(path): 先頭は詰め物の塊の途中の段")
    let blob = try caseFile("staged-\(UUID().uuidString).txt", text)
    let object = repo.git(["hash-object", "-w", blob.path]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    weak var left = diff.oldSurface as? MetalTextSurface
    let time = try mainTime {
      XCTAssertTrue(
        repo.git(["update-index", "--cacheinfo", "100644,\(object),\(path)"]).isSuccess)
      pumpMain(
        until: {
          diff.old?.text.utf8Length == text.utf8.count && diff.oldSurface != nil
            && diff.oldSurface !== left
        }, timeout: 60, "\(path): 古い側の面が作り直される")
      settle(diff, path)
    }
    XCTAssertEqual(right.viewport.top, top, "\(path): 読んでいた段が上端に残る")
    return time
  }
}
