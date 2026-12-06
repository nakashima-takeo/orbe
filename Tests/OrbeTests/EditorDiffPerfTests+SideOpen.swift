import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 並列の作業ツリー diff を開く 1 回の計測（`testOpeningAWorkingTreeDiff` と同じ測り方）。窓 1400（並列）で、開いてから
/// 最初の変更区間が見える位置に決まり、2 面が並びを出し終えるまでの main のスレッドの CPU 時間（壁時計は参考）を、3 回ずつ
/// 記録する。本文は、1MB の Swift の変更が数十か所の diff・1 行が数千字の日本語の段落の diff（どちらも、行を消した区間の
/// 右に詰め物が在る）・消した 1MB の Swift の 3 つ。開き方は、文書を初めて開く・同じ文書を先に Files で見せてから開く
/// （既に大きさを持つ面）・並列を見たまま、古い側の版だけを替える（index の版を替える。先頭は詰め物の塊の途中の段に置いて
/// おき、その段が上端に残る）。左右の合計だけが上限を超える diff を、先に Files で見せてから開く 1 回も記録する。基準と比べる。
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
          try mainTime { settle(try tab.group.editor.openDiff(key, keeping: nil), name) })
        if let document = tab.group.editor.diff(on: .changes)?.document {
          XCTAssertTrue(pumpUntilCaughtUp(document))
        }
        tab.group.editor.closeDiff(on: .changes)
      }
      reportTimes("\(name) first", first)
      // 消したファイルは Files で開けない。
      if path != "gone.swift" {
        reportTimes("\(name) after files", try openAfterFiles(tab, window, key, name))
      }
      var restaged: [(cpu: Double, wall: Double)] = []
      for k in 0..<3 {
        let diff = try tab.group.editor.openDiff(key, keeping: nil)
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

  /// 左右の合計だけが上限を超える diff（1.5MB の Swift の変更が数十か所）と、合計が上限より小さい同じ形の diff（1.15MB）を、
  /// 先に Files で見せてから並列で開く。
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

  /// 並列の diff の場面の根——`big.swift`（1MB の Swift。1,000 行ごとに 1 行を書き換え、3 行を消す）・`big.md`（1 行が数千字の
  /// 日本語の段落。10 段落に 1 個を書き換え、20 段落に 2 個を消す）・`gone.swift`（消した 1MB の Swift）の作業ツリーの変更を
  /// 持つ根と、場面の名前・パス・HEAD の本文。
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

  /// 並列の diff の場面のファイル——場面の名前・パス・HEAD の本文。
  struct SideFile {
    let label: String
    let path: String
    let committed: String
  }

  /// 作業ツリー diff `key` の新しい側の文書を Files の画面で見せて、面が大きさを持って追いついてから、diff を開いて Changes
  /// の画面へ替え、並びを出し終えるまでの main の時間を 3 回測る（回ごとに、diff と文書を閉じる）。
  private func openAfterFiles(
    _ tab: TerminalTab, _ window: NSWindow, _ key: EditorDiff.Key, _ name: String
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
          let diff = try session.openDiff(key, keeping: nil)
          session.selectScreen(.changes)
          settle(diff, name)
        })
      XCTAssertTrue(pumpUntilCaughtUp(document))
      session.closeDiff(on: .changes)
      session.close(document.url)
    }
    return times
  }

  /// 並列で見せている diff `diff` の先頭を、右の面の詰め物の塊の途中の段に置き、index の `path` の版を `text` に替えて
  /// （作業ツリーは変えない）、古い側の面を作り直して並びを出し終えるまでの main の時間を返す。先頭の段は替わらない。
  private func restage(
    _ repo: TempGitRepo, _ diff: EditorDiff, path: String, text: String
  ) throws -> (cpu: Double, wall: Double) {
    let right = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    let hunks = try XCTUnwrap(diff.appliedPlan?.changeHunks)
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
    // 前の左の面を生かしておくと閉じず、右の面の相手のままになるので、弱く持つ。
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
