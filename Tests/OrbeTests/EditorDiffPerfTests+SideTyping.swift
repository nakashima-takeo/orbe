import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 並列の作業ツリー diff の中の打鍵 1 回の main の仕事（`testTypingInAWorkingTreeDiff` と同じ測り方。最初の 1 打鍵は参考）。
/// 窓 1400（並列）の右の面で、折り返した行の多い本文の真ん中か先頭に、字と Enter と行の削除（行頭の Backspace）を打つ。
/// 関門は p99 1ms 以下。変更区間の中の打鍵と、1,000 本のカーソルの打鍵は記録する（関門にかけない）。壊れると、並列の diff
/// の中で打った字が遅れて出る。
extension EditorDiffPerfTests {
  /// 並列の場面のキー——字と、Enter と、行の削除（行頭の Backspace で、Enter で割った行をつなぎ直す）。
  static let sideKeys =
    Array("let value = compute(offset) ok").map(String.init) + ["\r", "x", "\u{7f}", "\u{7f}"]

  /// 並列の diff の、関門にかける打鍵の場面——1 行が数千字の日本語の段落の、折り返した追加の行の途中・左右 1MB ずつの
  /// 日本語の段落と、片側の幅でどの行も 2 段になる ASCII の、変更区間に接しない文脈の行・上限に近い大きさの新しいファイルの
  /// 先頭・詰め物の塊が数千の diff の、相手が詰め物の追加の行（打って段の数を増減させる）・離れた 2 本のカーソル。
  func testTypingInASideBySideDiff() throws {
    let warm = try openEditor("warm\n")
    warm.document.surface.placeView.keyDown(with: .key("/", []))
    warm.window.orderOut(nil)
    let repo = try TempGitRepo()
    let long = Self.paragraphs(length: 5_000, bytes: 400_000)
    let wide = Self.marking(Self.paragraphs(length: 150, bytes: 1_000_000))
    let ascii = Self.asciiLines(count: 10_400, length: 96)
    let swift = EditorTypingPerfTests.swiftSource(bytes: 1_000_000).components(separatedBy: "\n")
    for (path, text) in [
      ("big.md", long), ("wide.md", wide), ("wide.swift", ascii.joined(separator: "\n")),
      ("added.swift", swift.joined(separator: "\n")),
    ] {
      try repo.write(path, text)
    }
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "big"]).isSuccess)
    try repo.write("big.md", Self.changingParagraphs(long, every: 10))
    try repo.write("wide.md", Self.changingParagraphs(wide, every: 10))
    try repo.write(
      "wide.swift",
      ascii.enumerated().map { $0 % 20 == 3 ? $1 + " changed" : $1 }.joined(separator: "\n"))
    try repo.write("added.swift", Self.adding(Self.addedLine, every: 10, to: swift))
    try repo.write("new.md", Self.paragraphs(length: 500, bytes: 2_300_000))
    for item in sideTypingCases() {
      let name = "\(item.label) side"
      // どの場面も、Enter で割った行を行頭の Backspace でつなぎ直すので、打ち終えたときの行の数は打つ前と同じ。
      var strokes = item.strokes
      strokes.lineChange = 0
      let cpu = try typeInWorkingTreeDiff(repo, file: item.file, mode: .side, strokes, name)
      reportKeystrokes(name, cpu, gated: true)
    }
  }

  /// 並列の打鍵の場面 1 つ——名前・ファイル・打つ所とキー。
  struct SideTypingCase {
    let label: String
    let file: String
    let strokes: Strokes

    init(_ label: String, _ file: String, _ strokes: Strokes) {
      self.label = label
      self.file = file
      self.strokes = strokes
    }
  }

  /// `testTypingInASideBySideDiff` の場面。
  private func sideTypingCases() -> [SideTypingCase] {
    let context = Strokes(
      place: { Self.contextCaret(in: $0, from: $0.text.lineCount / 2) }, keys: Self.sideKeys)
    var twoSegments = context
    twoSegments.check = { diff in
      for (surface, text) in [
        (diff.oldSurface, diff.old?.text), (diff.newSurface, diff.document?.text),
      ] {
        let surface = try XCTUnwrap(surface as? MetalTextSurface)
        let text = try XCTUnwrap(text)
        XCTAssertEqual(
          Set(Self.segments(of: text, rows: 0..<text.lineCount, on: surface)), [2],
          "前提: 片側の幅でどの行も 2 段")
      }
    }
    // 追加の行の終わりで 8 字打って 2 段にし、8 字消して 1 段に戻す、を 2 回。
    let toggle = "abcdefgh".map(String.init) + Array(repeating: "\u{7f}", count: 8)
    var opposite = Strokes(
      place: { Self.endOfAddedLine(in: $0) }, keys: toggle + toggle + ["\r", "\u{7f}"])
    opposite.check = { diff in
      let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
      let line = Self.addedLine(0)
      XCTAssertEqual(
        Self.segments(of: TextRope(line), rows: 0..<1, on: surface), [1], "前提: 追加の行は 1 段")
      XCTAssertEqual(
        Self.segments(of: TextRope(line + "abcdefgh"), rows: 0..<1, on: surface), [2],
        "前提: 打てば 2 段になる")
    }
    return [
      SideTypingCase(
        "long-line markdown diff in a changed line", "big.md",
        Strokes(place: { Self.caret(in: $0, target: .changed) }, keys: Self.sideKeys)),
      SideTypingCase("1MB japanese wrapped diff context line", "wide.md", context),
      SideTypingCase("1MB two-segment diff context line", "wide.swift", twoSegments),
      SideTypingCase(
        "near-limit new file diff head", "new.md",
        Strokes(
          place: { _ in NSRange(location: 0, length: 0) },
          keys: Array(repeating: ["\r", "\u{7f}"], count: 16).flatMap { $0 })),
      SideTypingCase("1MB diff with thousands of pads added line", "added.swift", opposite),
      SideTypingCase(
        "1MB japanese wrapped diff two cursors", "wide.md",
        Strokes(place: { Self.range(of: "marker", in: $0) }, cursors: 2, keys: Self.sideKeys)),
    ]
  }

  /// 変更区間の中の打鍵（記録する）——左右 1MB ずつの、1 行が 150 字級の日本語の段落の、続く行を書き換えた diff（両側に
  /// 行が在る 1 つの区間）の中で Enter。区間の長さを変えて並べる——真ん中の 20 行と 200 行の区間の 1 行目、全部の行を
  /// 書き換えた区間の先頭と真ん中。
  func testTypingInsideAChangedRegionOfASideBySideDiff() throws {
    let warm = try openEditor("warm\n")
    warm.document.surface.placeView.keyDown(with: .key("/", []))
    warm.window.orderOut(nil)
    let repo = try TempGitRepo()
    let lines = Self.paragraphs(length: 150, bytes: 1_000_000).components(separatedBy: "\n")
    let middle = lines.count / 2
    let regions = [
      (file: "rewrite-20.md", lines: middle..<(middle + 20)),
      (file: "rewrite-200.md", lines: middle..<(middle + 200)),
      (file: "rewrite.md", lines: 0..<lines.count),
    ]
    for region in regions { try repo.write(region.file, lines.joined(separator: "\n")) }
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "rewrite"]).isSuccess)
    for region in regions {
      try repo.write(
        region.file,
        lines.enumerated().map { region.lines.contains($0) ? "＞ " + $1 : $1 }
          .joined(separator: "\n"))
    }
    let inMiddle = { (document: EditorDocument) in
      NSRange(location: document.text.lineStart(middle) + 4, length: 0)
    }
    let enter = Array(repeating: "\r", count: 24)
    let atHead = { (_: EditorDocument) in NSRange(location: 0, length: 0) }
    let cases = [
      SideTypingCase(
        "20-line rewrite diff head", "rewrite-20.md", Strokes(place: inMiddle, keys: enter)),
      SideTypingCase(
        "200-line rewrite diff head", "rewrite-200.md", Strokes(place: inMiddle, keys: enter)),
      SideTypingCase("whole rewrite diff head", "rewrite.md", Strokes(place: atHead, keys: enter)),
      SideTypingCase(
        "whole rewrite diff middle", "rewrite.md", Strokes(place: inMiddle, keys: enter)),
    ]
    for item in cases {
      var strokes = item.strokes
      strokes.lineChange = enter.count
      strokes.check = { diff in
        let hunks = try XCTUnwrap(diff.document).hunks
        XCTAssertEqual(hunks.count, 1, "前提: 変更区間は 1 つ")
        XCTAssertFalse(hunks.first?.oldLines.isEmpty ?? true, "前提: 両側に行が在る")
      }
      let name = "1MB japanese \(item.label) side"
      reportKeystrokes(
        name, try typeInWorkingTreeDiff(repo, file: item.file, mode: .side, strokes, name),
        gated: false)
    }
  }

  /// 並列の右の面で、折り返した行（1 行が約 400 字の段落）に置いたカーソル 1,000 本（⌘⇧L）で打つ（記録する）。本文は
  /// `testMultiCursorKeystrokeMainTimeOnWrappedLines` の 1,000 本の場面と同じで、10 行に 1 行を書き換えた diff。打鍵の
  /// 間隔と数え方も同じ。
  func testMultiCursorTypingInASideBySideDiff() throws {
    let warm = try openEditor("warm\n")
    warm.document.surface.placeView.keyDown(with: .key("/", []))
    warm.window.orderOut(nil)
    let words = "wrapped words flow on to the next segment of the line "
    let line = words + "marker "
    let filler = String(repeating: words, count: (400 - line.count) / words.count)
    let lines = (0..<1000).map { "\($0) " + line + filler }
    let repo = try TempGitRepo()
    try repo.write(
      "cursors.md",
      lines.enumerated().map {
        $0 % 10 == 3 ? $1.replacingOccurrences(of: "flow", with: "run") : $1
      }
      .joined(separator: "\n"))
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "cursors"]).isSuccess)
    try repo.write("cursors.md", lines.joined(separator: "\n"))
    let strokes = Strokes(
      place: { Self.range(of: "marker", in: $0) }, cursors: 1000,
      keys: String(repeating: "abc ", count: 8).map(String.init), pause: 0.1)
    let cpu = try typeInWorkingTreeDiff(
      repo, file: "cursors.md", mode: .side, strokes, "side wrapped cursors 1000")
    reportPerf("side wrapped cursors 1000", "multi-cursor keystroke-main", cpu, digits: 2)
  }

  /// 文書 `document` の中の、`needle` の最初の出現。
  static func range(of needle: String, in document: EditorDocument) -> NSRange {
    (document.text.substring(NSRange(location: 0, length: document.text.length)) as NSString)
      .range(of: needle)
  }

  /// 文書 `document` の真ん中から下で、最初の追加だけの区間（反対側が詰め物）の行の終わり。
  static func endOfAddedLine(in document: EditorDocument) -> NSRange {
    let text = document.text
    let middle = text.lineCount / 2
    let row =
      document.hunks.first { $0.oldLines.isEmpty && $0.newLines.lowerBound >= middle }?.newLines
      .lowerBound ?? middle
    return NSRange(location: text.lineStart(row) + text.contentRange(ofRow: row).length, length: 0)
  }

  /// 追加の行 `k`——片側の幅に収まる、63 字の ASCII の注釈。
  static func addedLine(_ k: Int) -> String {
    String(("// added line \(k) " + String(repeating: "word ", count: 20)).prefix(63))
  }
}
