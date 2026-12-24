import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 並列の diff のスクロールの計測（`FramePerfTests` と同じ場で、`ORBE_EDITOR_PERF=1` のときだけ走る）。本文・並び・構成の
/// 作り方は `FramePerfTests+Side.swift` のとおり（窓 1400 の並列の片側の大きさ、製品の並列と同じ構成と並び）。並びの
/// 左右の面の区画に載せた 2 面の左右それぞれに指を流し、関門は `testDiffSideBySide` と同じ（1 コマの CPU の p99 2ms 未満・
/// 描画スレッド自身が落とすコマ 0・2 面が同じ位置）。左右の合計が上限を超える diff は、折り返さず、横にも流す。
/// 壊れると、長い行や詰め物の多い並列の diff でスクロールのコマが落ちる・2 面の位置がずれる。
extension FramePerfTests {
  /// 1 行が 2,000 字級の日本語の段落の diff——文脈の行・変えた行・詰め物の反対側の行のどれも長い段落。
  func testLongParagraphsSideBySide() throws {
    let lines = Self.paragraphs(length: 2_000, bytes: 200_000).components(separatedBy: "\n")
    let diff = Self.periodicDiff(
      lines, period: 8, change: Self.changingMiddle,
      added: { [Self.changingMiddle(lines[($0 * 8 + 6) % lines.count]), ""] })
    try scrollSideBySide("long-paragraphs diff side", diff)
  }

  /// 消した 1MB の Swift の diff（右の面は全部が詰め物）。
  func testDeletedFileSideBySide() throws {
    let text = Self.swiftSource(bytes: 1_000_000)
    let lines = TextRope(text).lineCount
    try scrollSideBySide(
      "1MB deleted file diff side",
      SideDiff(
        old: text, new: nil,
        lines: LineCorrespondence(hunks: [LineHunk(old: 0..<lines, new: 0..<0)])))
  }

  /// 新しい 1MB の Swift の diff（左の面は全部が詰め物）。
  func testNewFileSideBySide() throws {
    let text = Self.swiftSource(bytes: 1_000_000)
    let lines = TextRope(text).lineCount
    try scrollSideBySide(
      "1MB new file diff side",
      SideDiff(
        old: nil, new: text,
        lines: LineCorrespondence(hunks: [LineHunk(old: 0..<0, new: 0..<lines)])))
  }

  /// 空きの段が画面いっぱいに並ぶ diff——3,000 行を書き換えた 1 つの区間で、左の行はどれも 1 段、右の行はどれも 4 段以上。
  func testGapRowsSideBySide() throws {
    let count = 3_000
    let short = (0..<count).map { "let row\($0) = \($0 * 7)" }
    let long = Self.asciiLines(count: count, length: 300)
    let diff = SideDiff(
      old: short.joined(separator: "\n") + "\n", new: long.joined(separator: "\n") + "\n",
      lines: LineCorrespondence(hunks: [LineHunk(old: 0..<count, new: 0..<count)]))
    try scrollSideBySide("gap-rows diff side", diff) { left, right in
      let segments = { (opened: Opened) in
        Self.segments(of: opened.document.text, rows: 0..<count, on: opened.surface)
      }
      XCTAssertEqual(Set(segments(left)), [1], "前提: 左の行はどれも 1 段")
      XCTAssertGreaterThanOrEqual(segments(right).min() ?? 0, 4, "前提: 右の行はどれも 4 段以上")
    }
  }

  /// 対と詰め物が交互に並ぶ 1 つの区間（→ `alternatingDiff`）——左右のどちらかが詰め物になる段が、画面の半分を占める。
  func testAlternatingPairsAndPadsSideBySide() throws {
    try scrollSideBySide("alternating pairs and pads diff side", Self.alternatingDiff())
  }

  /// 左右の合計が上限を超える diff（1.5MB の Swift が左右に。12 行ごとに、右で 1 行を長い注釈つきに書き換え、2 行を消し、
  /// 2 行を足す）。折り返さないので、縦に続けて横にも流す。
  func testSideBySideOverTheLimit() throws {
    let lines = Self.swiftSource(bytes: 1_500_000).components(separatedBy: "\n")
    let comment = " // " + String(repeating: "a long trailing comment ", count: 20)
    let diff = Self.periodicDiff(
      lines, period: 12, change: { $0 + comment },
      added: { ["let added\($0) = \($0)", ""] })
    let total = (diff.old?.utf8.count ?? 0) + (diff.new?.utf8.count ?? 0)
    XCTAssertGreaterThan(total, Self.wrapLimit, "前提: 左右の合計が上限を超える")
    try scrollSideBySide("over-limit diff side", diff, sideways: true)
  }

  /// 並列の diff `diff` を開き（→ `attachSide`。左右とも読むだけ）、`check` に前提を確かめさせてから、2 面をスクロールする
  /// （→ `scrollSideBySide(_:left:right:sideways:)`）。
  func scrollSideBySide(
    _ label: String, _ diff: SideDiff, sideways: Bool = false,
    check: (Opened, Opened) -> Void = { _, _ in }
  ) throws {
    let (left, right) = try attachSide(diff)
    right.surface.isEditable = false
    check(left, right)
    scrollSideBySide(label, left: left, right: right, sideways: sideways)
  }

  /// 並びの左右の面の区画の 2 面を、main への負荷の有り無しで、左右それぞれに指を流してスクロールし（`sideways` なら、
  /// 続けて横にも流す）、並びのコマを関門にかける。流した後、2 面は同じ位置。
  func scrollSideBySide(_ label: String, left: Opened, right: Opened, sideways: Bool = false) {
    waitUntilIdle(left.surface)
    waitUntilIdle(right.surface)
    print("PERF-FRAMES \(label) lines", right.document.text.lineCount)
    for loaded in [false, true] {
      let name = loaded ? "main-load" : "no-load"
      if loaded { startLoad() }
      for driven in [left, right] {
        reset(right.surface)
        runDrag([driven.surface], seconds: 3, speed: 2400)
        runFlick(driven.surface, peak: 6000)
        if sideways {
          let moved = runSideways(driven.surface, seconds: 1, speed: 1200)
          XCTAssertGreaterThan(moved, 0, "前提: 横にスクロールした")
        }
        waitUntilIdle(left.surface)
        waitUntilIdle(right.surface)
        let side = driven.surface === left.surface ? "driven-left" : "driven-right"
        report(label, "\(name) \(side)", totals(right.surface))
        XCTAssertEqual(left.surface.scrollPosition, right.surface.scrollPosition, "2 面は同じ位置")
      }
      load?.invalidate()
      load = nil
    }
  }

  /// 指を横へ動かし続ける——`seconds` の半分ずつ、右へ・左へ、`speed`（pt/秒）で。右へ動かし終えたときの横の位置（pt）を
  /// 返す。
  func runSideways(_ surface: MetalTextSurface, seconds: Double, speed: Double) -> Double {
    let step = 0.0057
    var moved = 0.0
    for direction in [-1.0, 1.0] {
      var inputs = [Planned(at: 0, phase: .began)]
      for k in 1...Int(seconds / 2 / step) {
        inputs.append(Planned(at: Double(k) * step, phase: .changed, dx: direction * speed * step))
      }
      inputs.append(Planned(at: seconds / 2 + step, phase: .ended))
      feed([surface], inputs)
      if direction < 0 { moved = surface.scrollPosition.x }
    }
    return moved
  }
}
