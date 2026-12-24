import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 畳みが数千ある並列の diff でのスクロールの計測（`FramePerfTests` と同じ場で、`ORBE_EDITOR_PERF=1` のときだけ走る）。本文と
/// 並びの作り方は `FramePerfTests+Side.swift` のとおりで、そこに製品の diff と同じ規則（変更に接する側の 3 行を残し、3 行
/// 以上を畳む。ファイルの端に接する側は残さない）の畳みと、帯の見え方（字とアイコンは左の面だけ）を載せる。測り方と関門は
/// `testDiffSideBySide` と同じ。壊れると、畳みの多い並列の diff でスクロールのコマが落ちる・2 面の位置がずれる。
extension FramePerfTests {
  /// 1MB の Swift ソースの、16 行ごとに 1 行を書き換え、2 行を消し、1 行を足した diff（周期の間の 10 行のうち 4 行を畳む）。
  func testFoldsSideBySide() throws {
    let lines = Self.swiftSource(bytes: 1_000_000).components(separatedBy: "\n")
    let diff = Self.periodicDiff(
      lines, period: 16, change: { $0 + " // changed" }, added: { ["let added\($0) = \($0)"] })
    let (left, right) = try attachSide(diff)
    let counts = (old: left.document.text.lineCount, new: right.document.text.lineCount)
    let rows = Self.sideRows(diff.lines, old: counts.old, new: counts.new)
    let folds = Self.sideFolds(diff.lines.hunks, old: counts.old, new: counts.new)
    for (opened, rows, folds, band) in [
      (left, rows.left, folds.old, Self.foldBand(labeled: true)),
      (right, rows.right, folds.new, Self.foldBand(labeled: false)),
    ] {
      var presentation = Self.sidePresentation()
      presentation.foldBand = band
      var folded = rows
      folded.folds = folds
      opened.surface.setPresentation(presentation, rows: folded)
    }
    right.surface.isEditable = false
    XCTAssertGreaterThan(left.surface.rows.foldCount, 1_000, "前提: 畳みが数千")
    XCTAssertEqual(left.surface.rows.foldCount, right.surface.rows.foldCount, "前提: 左右の畳みは同じ数")
    scrollSideBySide("1MB diff with thousands of folds side", left: left, right: right)
  }

  /// 行差分の区間 `hunks` と、古い側の行の数 `old`・新しい側の行の数 `new` から作る、左右で同じ数・同じ順の畳み。
  static func sideFolds(_ hunks: [LineHunk], old: Int, new: Int) -> (
    old: [Range<Int>], new: [Range<Int>]
  ) {
    var folds: (old: [Range<Int>], new: [Range<Int>]) = ([], [])
    var previous = (old: 0, new: 0)
    let end = LineHunk(old: old..<old, new: new..<new)
    for (index, hunk) in (hunks + [end]).enumerated() {
      let start = previous.old + (index == 0 ? 0 : 3)
      let stop = hunk.oldLines.lowerBound - (index == hunks.count ? 0 : 3)
      if stop - start >= 3 {
        let shift = previous.new - previous.old
        folds.old.append(start..<stop)
        folds.new.append((start + shift)..<(stop + shift))
      }
      previous = (hunk.oldLines.upperBound, hunk.newLines.upperBound)
    }
    return folds
  }

  /// 製品の diff と同じ大きさの帯（`labeled` なら字とアイコンを出す）。
  static func foldBand(labeled: Bool) -> FoldBand {
    let image = NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)
    let label = image.map {
      FoldBandLabel(
        leading: 22, imageSize: 14, image: $0, hoverImage: $0, spacing: 13,
        font: .systemFont(ofSize: 11.5), color: .secondaryLabelColor, hoverColor: .labelColor,
        text: FoldBandText { "未変更の \($0) 行を表示" })
    }
    return FoldBand(
      height: 22, background: .controlBackgroundColor, hoverBackground: .selectedControlColor,
      lineColor: .separatorColor, lineWidth: 1, label: labeled ? label : nil)
  }
}
