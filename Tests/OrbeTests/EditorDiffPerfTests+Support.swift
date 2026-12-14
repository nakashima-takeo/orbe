import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// diff の計測の窓・打鍵・時間の出し方。
extension EditorDiffPerfTests {
  /// diff の中で打つ所と打つキー。
  struct Strokes {
    /// 選択を置く範囲（diff の新しい側の文書から決める）。
    let place: (EditorDocument) -> NSRange
    /// 2 以上なら、置いた選択の字の並びの、文書の中の出現の全部をカーソルにする（⌘⇧L）——そのカーソルの数。
    var cursors = 1
    let keys: [String]
    /// 打鍵の間に main を回す時間（秒）。
    var pause = 0.01
    /// 打つ前に、開いた diff で場面の前提を確かめる。
    var check: (EditorDiff) throws -> Void = { _ in }
    /// 打ち終えたときの、文書の行の数の増え（nil なら確かめない）。
    var lineChange: Int?
  }

  /// 打鍵の場面のキー——字と、Enter（行の数を変える）。
  static let typingKeys =
    Array("let value = compute(offset) ok").map(String.init) + ["\r", "x", "\r"]

  /// 文書 `document` の 1/3 の位置から下で、`target` の行の、打つ所。
  static func caret(in document: EditorDocument, target: Target) -> NSRange {
    let text = document.text
    var row = text.lineCount / 3 + 1
    let changed = { (row: Int) in document.hunks.contains { $0.newLines.contains(row) } }
    let blank = { (row: Int) in text.contentRange(ofRow: row).length == 0 }
    while changed(row) != (target == .changed) || blank(row) { row += 1 }
    let caret =
      text.lineStart(row) + (target == .changed ? text.contentRange(ofRow: row).length / 2 : 4)
    return NSRange(location: caret, length: 0)
  }

  /// `repo` のファイル `file` の作業ツリー diff を見せ方 `mode` で開き、`strokes` の所でキーを打って、打鍵ごとの main の
  /// スレッドの CPU 時間（ms）を返す。後の計測に裏の仕事を残さない——文書が追いついてから diff を閉じ、pane を窓から外して
  /// 根のサービス（監視と git）を放す。
  func typeInWorkingTreeDiff(
    _ repo: TempGitRepo, file: String, mode: EditorDiff.Mode, _ strokes: Strokes, _ name: String
  ) throws -> [Double] {
    // 左の列を開いた窓で、本体の幅が並列の境の値より狭い（インライン）・広い（並列）。
    let (tab, window) = diffWindow(repo, width: mode == .side ? 1400 : 1200)
    defer {
      tab.group.editor.closeDiff(on: .changes)
      window.orderOut(nil)
      window.contentView = nil
    }
    let diff = try tab.group.editor.openDiff(
      EditorDiff.Key(root: repo.root, path: file, kind: .workingTree))
    settle(diff, name)
    let document = try XCTUnwrap(diff.document)
    XCTAssertTrue(pumpUntilCaughtUp(document))
    try strokes.check(diff)
    let surface = document.surface
    window.makeFirstResponder(surface.placeView)
    let range = strokes.place(document)
    surface.selectedRange = range
    if strokes.cursors > 1 {
      surface.placeView.perform(NSSelectorFromString("selectHighlights:"), with: nil)
    }
    XCTAssertEqual(surface.cursorSelections.count, strokes.cursors, "\(name): 前提: カーソルの数")
    surface.reveal(NSRange(location: range.location, length: 0), policy: .center)
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    let lines = document.text.lineCount
    var cpu: [Double] = []
    for key in strokes.keys {
      let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
      surface.placeView.keyDown(with: .key(key, []))
      cpu.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6)
      RunLoop.main.run(until: Date().addingTimeInterval(strokes.pause))
    }
    if let change = strokes.lineChange {
      XCTAssertEqual(document.text.lineCount - lines, change, "\(name): 前提: 行の数の増え")
    }
    XCTAssertTrue(pumpUntilCaughtUp(document))
    return cpu
  }

  /// 打鍵ごとの main のスレッドの CPU 時間 `cpu`（ms）を出す。最初の 1 打鍵は参考に別に出し、残りを `diff keystroke-main`
  /// に出して、`gated` なら p99 を関門（1ms 以下）にかける。
  func reportKeystrokes(_ name: String, _ cpu: [Double], gated: Bool) {
    let steady = Array(cpu.dropFirst())
    print("PERF", name, "diff first-keystroke-main (参考)", String(format: "%.3f", cpu[0]))
    reportPerf(name, "diff keystroke-main", steady, digits: 3)
    guard gated else { return }
    let sorted = steady.sorted()
    XCTAssertLessThanOrEqual(
      sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))], 1,
      "\(name): 打鍵 1 回の main のスレッドの CPU 時間の p99")
  }

  /// 根 `repo` の連のタブを、幅 `width`・高さ 800 の、左の列を開いた窓のエディターで開く。面に描く文言の言語は日本語に
  /// 固定する（エディターの言語と同じ。OS の既定の言語を引く `Language.systemDefault` は、引くたびに重い）。
  func diffWindow(_ repo: TempGitRepo, width: CGFloat) -> (tab: WorkspaceTab, window: NSWindow) {
    let queries = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let tab = WorkspaceTab.alone(
      cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: queries, language: { .ja }))
    let window = mountEditor(tab, width: width, height: 800)
    tab.group.view.editor.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    return (tab, window)
  }

  /// diff `diff` の並びが出て初めての位置が決まり、見せている面（並列なら 2 面）が並びを出し終えるまで main を回す。
  func settle(_ diff: EditorDiff, _ name: String) {
    pumpMain(
      until: {
        diff.content == .ready && diff.placement == .placed
          && (diff.presented != .side || diff.oldSurface != nil)
      }, timeout: 60, "\(name): 並びが出る")
    for surface in [diff.oldSurface, diff.newSurface] { (surface as? MetalTextSurface)?.flush() }
  }

  /// `body` の間の main のスレッドの CPU 時間と壁時計の時間（ms）。
  func mainTime(_ body: () throws -> Void) rethrows -> (cpu: Double, wall: Double) {
    let began = (clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), CACurrentMediaTime())
    try body()
    return (
      Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began.0) / 1e6,
      (CACurrentMediaTime() - began.1) * 1000
    )
  }

  /// 1 つの場面を数回測った main の時間 `times` を、`PERF diff <name>` の行に出す（CPU 時間の中央値。壁時計は参考）。
  func reportTimes(_ name: String, _ times: [(cpu: Double, wall: Double)]) {
    let format = { (values: [Double]) in values.map { String(format: "%.1f", $0) } }
    let cpu = times.map(\.cpu)
    print(
      "PERF diff", name, "main CPU ms", format(cpu), "median",
      String(format: "%.1f", cpu.sorted()[cpu.count / 2]), "/ wall ms (参考)",
      format(times.map(\.wall)))
  }

  /// 本文 `text` の行 `rows` を、面 `surface` の今の本文の区画の幅で折り返したときの段の数（面が折り返しているかに依らない）。
  static func segments(of text: TextRope, rows: Range<Int>, on surface: MetalTextSurface) -> [Int] {
    guard let width = surface.wrapWidth(lineCount: text.lineCount) else { return [] }
    let metrics = surface.wrapMetrics(width: width, tabWidth: surface.wrapTabWidth)
    return LineWrap.wrap(rows: rows, in: text, metrics).map { $0?.segments ?? 1 }
  }

  /// 文書 `document` の行 `from` 以降で、どの変更区間にも接しない（区間の新しい側の行でも、その上下の行でもない）、最初の
  /// 5 字以上の行の頭から 4 字の所。
  static func contextCaret(in document: EditorDocument, from: Int) -> NSRange {
    let text = document.text
    var row = from
    while document.hunks.contains(where: {
      ($0.newLines.lowerBound - 1)...$0.newLines.upperBound ~= row
    }) || text.contentRange(ofRow: row).length < 5 {
      row += 1
    }
    return NSRange(location: text.lineStart(row) + 4, length: 0)
  }
}

/// 両側とも決まった版の本文を返す出どころ（git を読まない）。
@MainActor
final class ListPerfSource: EditorDiffSource {
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  private let texts: EditorDiff.SideTexts

  /// 一覧の区画の両側——60 行の本文と、その 30 行目を書き換えたもの。
  static let sample: EditorDiff.SideTexts = {
    let lines = (0..<60).map { "let value\($0) = compute(\($0))" }
    var changed = lines
    changed[30] = "let value30 = compute(30) + 1"
    return EditorDiff.SideTexts(
      old: lines.joined(separator: "\n") + "\n", new: changed.joined(separator: "\n") + "\n")
  }()

  init(_ texts: EditorDiff.SideTexts = ListPerfSource.sample) {
    self.texts = texts
  }

  func resolve() -> EditorDiff.Resolution { .revisions(texts) }

  var isCaughtUp: Bool { true }
}
