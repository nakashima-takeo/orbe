import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 「すべての変更」（3 層差分と一覧）の性能計測。`ORBE_EDITOR_PERF=1` のときだけ走る。
/// (a) 1MB Swift の 3 層並び（重なりなし・重なりあり・1⇄2 ステップ遷移打鍵）をインライン・並列で打鍵し、p99 ≤ 1.0ms を確認する。
/// (b)(c) 50 ファイルと 5,000 ファイルの本物の git リポジトリで、「すべての変更」一覧を開く・集合が変わらない 1 ファイルのステージ・
/// 1 ファイルが抜ける変更の main CPU 時間と pane 追従 CPU 時間を記録する。
extension EditorDiffPerfTests {
  private struct LayeredCase {
    let label: String
    let file: String
    let strokes: Strokes
    let waitStepReturn: Bool
  }

  private struct ListOp {
    let count: Int
    let name: String
    let pane: EditorPaneView
    let follows: () -> [Double]
    let trigger: (Int) -> Void
    let done: (Int) -> Bool
  }

  /// 3 層並び（重なりなし・重なりあり・1⇄2 ステップ遷移）の打鍵 1 回の main CPU 時間（p99 ≤ 1.0ms）。
  func testTypingInALayeredAllChangesDiff() throws {
    let warm = try openEditor("warm\n")
    warm.document.surface.placeView.keyDown(with: .key("/", []))
    warm.window.orderOut(nil)

    let source = EditorTypingPerfTests.swiftSource(bytes: 1_000_000)
    let base = source.components(separatedBy: "\n")
    let repo = try makeLayeredTypingRepo(base: base)
    let toggleKeys = Array(repeating: ["\r", "\u{7f}"], count: 16).flatMap { $0 }

    let cases: [LayeredCase] = [
      LayeredCase(
        label: "1MB layered no-overlap context", file: "no_overlap.swift",
        strokes: Strokes(
          place: { Self.unindentedContextCaret(in: $0, from: $0.text.lineCount / 3) },
          keys: Self.sideKeys),
        waitStepReturn: false),
      LayeredCase(
        label: "1MB layered overlap context", file: "overlap.swift",
        strokes: Strokes(
          place: { Self.unindentedContextCaret(in: $0, from: $0.text.lineCount / 3) },
          keys: Self.sideKeys),
        waitStepReturn: false),
      LayeredCase(
        label: "1MB layered overlap in-unstaged", file: "overlap.swift",
        strokes: Strokes(place: { Self.caret(in: $0, target: .changed) }, keys: Self.sideKeys),
        waitStepReturn: false),
      LayeredCase(
        label: "1MB layered 1-to-2 transition", file: "staged_only.swift",
        strokes: Strokes(
          place: {
            Self.stagedLineMid(in: $0, rows: repo.stagedRows, around: $0.text.lineCount / 3)
          },
          keys: toggleKeys),
        waitStepReturn: true),
    ]

    for item in cases {
      for mode in [EditorDiff.Mode.inline, .side] {
        let name = "\(item.label) \(mode)"
        let cpu = try typeInAllChangesDiff(repo.repo, item: item, mode: mode, name: name)
        reportKeystrokes(name, cpu, gated: true)
      }
    }
  }

  /// 50 ファイルと 5,000 ファイルの「すべての変更」一覧——開く・集合が変わらない 1 ファイルのステージ・1 ファイル抜ける。
  func testScmAllChangesList() throws {
    for count in [50, 5_000] {
      try measureScmAllChangesList(count: count)
    }
  }

  // MARK: - 3 層打鍵の場

  /// 1MB Swift で、インデント 0 の `}` 行を約 1,000 行おきに書き換えた 3 ファイルを作る。
  private func makeLayeredTypingRepo(base: [String]) throws -> (
    repo: TempGitRepo, stagedRows: [Int]
  ) {
    let repo = try TempGitRepo()
    let headText = base.joined(separator: "\n")
    for file in ["no_overlap.swift", "overlap.swift", "staged_only.swift"] {
      try repo.write(file, headText)
    }
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "base"]).isSuccess)

    let braces = base.indices.filter { base[$0] == "}" }
    let stagedRows = stride(from: 0, to: braces.count, by: 140).map { braces[$0] }
    let stagedSet = Set(stagedRows)
    let unstagedOnlySet = Set(stride(from: 70, to: braces.count, by: 140).map { braces[$0] })

    let staged = base.enumerated().map {
      stagedSet.contains($0) ? $1 + " // staged_line" : $1
    }.joined(separator: "\n")
    for file in ["no_overlap.swift", "overlap.swift", "staged_only.swift"] {
      try repo.write(file, staged)
    }
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)

    let noOverlap = base.enumerated().map { index, line in
      if stagedSet.contains(index) { return line + " // staged_line" }
      if unstagedOnlySet.contains(index) { return line + " // unstaged_line" }
      return line
    }.joined(separator: "\n")
    let overlap = base.enumerated().map { index, line in
      stagedSet.contains(index) ? line + " // worktree_line" : line
    }.joined(separator: "\n")
    try repo.write("no_overlap.swift", noOverlap)
    try repo.write("overlap.swift", overlap)
    return (repo, stagedRows)
  }

  private func typeInAllChangesDiff(
    _ repo: TempGitRepo, item: LayeredCase, mode: EditorDiff.Mode, name: String
  ) throws -> [Double] {
    let (tab, window) = diffWindow(repo, width: mode == .side ? 1400 : 1200)
    defer {
      tab.group.editor.closeDiff(on: .changes)
      window.orderOut(nil)
      window.contentView = nil
    }
    let diff = try tab.group.editor.openDiff(
      EditorDiff.Key(root: repo.root, path: item.file, kind: .allChanges), keeping: nil)
    settle(diff, name)
    let document = try XCTUnwrap(diff.document)
    XCTAssertTrue(pumpUntilCaughtUp(document))
    pumpMain(until: { diff.isCaughtUp }, timeout: 60, "\(name): 3 層並びが追いつく")
    guard case .layered? = diff.appliedPlan else {
      XCTFail("\(name): 前提: 3 層並び")
      return []
    }
    let surface = document.surface
    let bandSurface = (mode == .side ? diff.oldSurface : diff.newSurface) as? MetalTextSurface
    if item.waitStepReturn {
      XCTAssertEqual(bandSurface?.rows.hasRowBands, false, "\(name): 前提: 打鍵前は 1 ステップ")
    }
    window.makeFirstResponder(surface.placeView)
    let range = item.strokes.place(document)
    surface.selectedRange = range
    surface.reveal(NSRange(location: range.location, length: 0), policy: .center)
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    let lines = document.text.lineCount
    var cpu: [Double] = []
    var transitions = 0
    for key in item.strokes.keys {
      let hadBands = bandSurface?.rows.hasRowBands ?? false
      let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
      surface.placeView.keyDown(with: .key(key, []))
      cpu.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6)
      if item.waitStepReturn, !hadBands, bandSurface?.rows.hasRowBands == true {
        transitions += 1
      }
      RunLoop.main.run(until: Date().addingTimeInterval(item.strokes.pause))
      if item.waitStepReturn, key == "\u{7f}" {
        XCTAssertTrue(pumpUntilCaughtUp(document))
        pumpMain(
          until: { bandSurface?.rows.hasRowBands == false }, timeout: 5,
          "\(name): 1 ステップへ戻る")
      }
    }
    if item.waitStepReturn {
      XCTAssertEqual(
        transitions, item.strokes.keys.filter { $0 == "\r" }.count,
        "\(name): 前提: すべての Enter で 1→2 ステップへ遷移する")
    }
    XCTAssertEqual(document.text.lineCount - lines, 0, "\(name): 前提: 行の数の増え")
    XCTAssertTrue(pumpUntilCaughtUp(document))
    return cpu
  }

  /// 自動インデントが掛からない先頭空白なしの文脈行の頭から 4 字の所。
  private static func unindentedContextCaret(in document: EditorDocument, from: Int) -> NSRange {
    let text = document.text
    var row = from
    while true {
      let content = text.contentRange(ofRow: row)
      let touchesHunk = document.hunks.contains {
        ($0.newLines.lowerBound - 1)...$0.newLines.upperBound ~= row
      }
      if !touchesHunk, content.length >= 5 {
        let head = text.substring(NSRange(location: text.lineStart(row), length: 1))
        if head != " " && head != "\t" {
          return NSRange(location: text.lineStart(row) + 4, length: 0)
        }
      }
      row += 1
    }
  }

  /// `staged_only.swift` の `around` 以降で最初にステージ済み変更のある `}` 行（`} // staged_line`）の途中。
  private static func stagedLineMid(
    in document: EditorDocument, rows: [Int], around: Int
  ) -> NSRange {
    let text = document.text
    let row = rows.first { $0 >= around } ?? rows[0]
    return NSRange(location: text.lineStart(row) + 9, length: 0)
  }

  // MARK: - 「すべての変更」一覧 50 / 5,000 ファイル

  private func measureScmAllChangesList(count: Int) throws {
    let (repo, paths) = try allChangesRepo(count: count)
    let (tab, window) = diffWindow(repo, width: 1200)
    defer {
      tab.group.editor.closeDiff(on: .changes)
      window.orderOut(nil)
      window.contentView = nil
    }
    let pane = tab.group.view.editor
    let open = mainTime {
      pane.switchScreen(.changes)
      pumpMain(
        until: { pane.shownScmList == .allChanges && pane.diffList?.files.count == count },
        timeout: 60, "\(count): すべての変更一覧が出る")
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
      pane.layoutSubtreeIfNeeded()
    }
    print(
      "PERF diff all-changes list", count, "files (open) main CPU ms",
      String(format: "%.1f", open.cpu), "/ wall ms (参考)", String(format: "%.1f", open.wall))

    let scm = pane.scm
    var follows: [Double] = []
    let follow = scm.onChangesDidApply
    scm.onChangesDidApply = { previous, emptied in
      follows.append(self.mainTime { follow(previous, emptied) }.cpu)
    }
    defer { scm.onChangesDidApply = follow }

    measureListOp(
      ListOp(
        count: count, name: "(a) stage 1 file (same set)", pane: pane, follows: { follows },
        trigger: { index in _ = repo.git(["add", paths[index]]) },
        done: { index in
          scm.changes.staged.count == index + 1 && pane.diffList?.files.count == count
        }))

    measureListOp(
      ListOp(
        count: count, name: "(b) revert 1 file (leaves set)", pane: pane, follows: { follows },
        trigger: { index in _ = repo.git(["checkout", "--", paths[10 + index]]) },
        done: { index in pane.diffList?.files.count == count - index - 1 }))
  }

  private func measureListOp(_ op: ListOp) {
    var times: [(cpu: Double, wall: Double)] = []
    var paneTimes: [Double] = []
    for index in 0..<5 {
      let before = op.follows().count
      times.append(
        mainTime {
          op.trigger(index)
          pumpMain(until: { op.done(index) }, timeout: 60, "\(op.count) \(op.name): 当て終わる")
          RunLoop.main.run(until: Date().addingTimeInterval(0.05))
          op.pane.layoutSubtreeIfNeeded()
        })
      paneTimes.append(op.follows()[before...].reduce(0, +))
    }
    reportTimes("all-changes list \(op.count) files \(op.name)", times)
    print(
      "PERF diff all-changes list", op.count, "files", op.name, "pane follow CPU ms",
      paneTimes.map { String(format: "%.2f", $0) }, "median",
      String(format: "%.2f", paneTimes.sorted()[paneTimes.count / 2]))
  }

  private func allChangesRepo(count: Int) throws -> (repo: TempGitRepo, paths: [String]) {
    let repo = try TempGitRepo()
    let paths = (0..<count).map { String(format: "f%05d.swift", $0) }
    let lines = (0..<60).map { "let value\($0) = compute(\($0))" }
    var changed = lines
    changed[30] = "let value30 = compute(30) + 1"
    for path in paths { try repo.write(path, lines.joined(separator: "\n") + "\n") }
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "base"]).isSuccess)
    for path in paths { try repo.write(path, changed.joined(separator: "\n") + "\n") }
    return (repo, paths)
  }
}
