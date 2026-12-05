import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// 折り返す並列の 2 面に、打鍵・行の増減・並びの置き直し・行の増減と 2 面の並びの置き直しを 1 つの取引で当てる手（並列の
/// 差分で行の数を変える打鍵）・幅の変更・絵の差し込みの高さの変化を乱数の順で当てても、どの確定の後も、対の項目の高さは
/// 2 面とも段の多い方で、変わった範囲だけを揃えた並びは、全部を揃え直しても変わらない。
/// 壊れると「ある順の操作でだけ」左右の行がずれたまま残る・打つたびにずれが下へ溜まっていく。
extension SurfacePairTests {
  private static let seeds: [UInt64] = [0x14d, 0x9, 0x2f]

  func testRandomOperationsKeepThePairsAligned() throws {
    try run(seeds: Self.seeds.prefix(1), steps: 250)
  }

  func testRandomOperationsKeepThePairsAlignedAtFullScale() throws {
    try Fuzz.skipFullScaleIfExcluded()
    try run(seeds: Self.seeds, steps: 2500)
  }

  private func run(seeds: some Sequence<UInt64>, steps: Int) throws {
    for seed in seeds {
      var generator = SplitMix(seed: seed)
      let lengths = { (generator: inout SplitMix) in
        (0..<30).map { _ in
          Int.random(in: 0..<4, using: &generator) == 0
            ? Int.random(in: 60..<260, using: &generator)
            : Int.random(in: 1..<30, using: &generator)
        }
      }
      let both = try pair(text(lengths(&generator)), text(lengths(&generator)))
      let zone = BoxZone(height: 40)
      let hexSeed = "0x" + String(seed, radix: 16)
      for index in 0..<steps {
        let label = "seed \(hexSeed) step \(index)"
        let passed = Fuzz.step(self, label) {
          step(Int.random(in: 0..<10, using: &generator), both, zone, &generator)
          assertPaired(both, label)
          for opened in [both.left, both.right] {
            let surface = opened.surface
            var (rows, other) = (surface.rows, try XCTUnwrap(surface.partner).rows)
            let versions = (rows.version, other.version)
            RowLayout.pair(&rows, &other, .all)
            XCTAssertEqual(rows.version, versions.0, "\(label): 全部を揃え直しても変わらない")
            XCTAssertEqual(other.version, versions.1, "\(label): 全部を揃え直しても変わらない")
            var settled = surface.rows
            settled.setWrapping(surface.rows.wrapping)
            XCTAssertEqual(surface.rows.heights, settled.heights, "\(label): 塊の高さ")
            XCTAssertEqual(surface.rows.prefix, settled.prefix, "\(label): 塊の高さの累積")
          }
        }
        guard passed else { return }
      }
    }
  }

  /// 手 `kind` を当てる。
  private func step(
    _ kind: Int, _ both: (left: Opened, right: Opened), _ zone: BoxZone,
    _ generator: inout SplitMix
  ) {
    let (left, right) = (both.left.surface, both.right.surface)
    let text = both.right.document.text
    let line = Int.random(in: 0..<text.lineCount, using: &generator)
    let content = text.contentRange(ofRow: line)
    switch kind {
    case 0, 1:
      right.selectedRange = NSRange(
        location: content.location + Int.random(in: 0...content.length, using: &generator),
        length: 0)
      let count = Int.random(in: 1..<(kind == 0 ? 4 : 40), using: &generator)
      right.placed.view.insertText(String(repeating: "word ", count: count))
    case 2:
      right.selectedRange = NSRange(location: content.location, length: content.length / 2)
      right.placed.view.insertText("x")
    case 3:
      right.selectedRange = NSRange(location: NSMaxRange(content), length: 0)
      right.placed.view.insertText(Bool.random(using: &generator) ? "\n" : "\nnew line\n")
    case 4:
      guard text.lineCount > 3, line + 1 < text.lineCount else { return }
      right.selectedRange = NSRange(
        location: content.location, length: text.lineStart(line + 1) - content.location)
      right.placed.view.insertText("")
      right.placed.view.deleteBackward(nil)
    case 5, 6:
      let surface = kind == 5 ? left : right
      let lineCount = (kind == 5 ? both.left : both.right).document.text.lineCount
      var insertions: [RowInsertion] = []
      var boundary = Int.random(in: 0...3, using: &generator)
      while boundary <= lineCount {
        let lines = (0..<Int.random(in: 1..<4, using: &generator)).map { _ in
          InsertedLine(style: 0)
        }
        insertions.append(RowInsertion(line: boundary, content: .lines(lines)))
        if kind == 5, Int.random(in: 0..<4, using: &generator) == 0, insertions.count == 1 {
          insertions.append(RowInsertion(line: boundary, content: .zone(zone)))
        }
        boundary += Int.random(in: 1..<9, using: &generator)
      }
      if kind == 6,
        case .zone? = left.rows.contents.first(where: {
          if case .zone = $0 { return true }
          return false
        })
      {
        insertions.insert(RowInsertion(line: 0, content: .gap(zone)), at: 0)
      }
      surface.setRows(SurfaceRows(insertions: insertions))
    case 7:
      resize([left, right], width: CGFloat(Int.random(in: 240..<520, using: &generator)))
    case 8:
      placeBothAfterShiftingLines(both, line: line, &generator)
    default:
      zone.height = CGFloat(Int.random(in: 0..<90, using: &generator))
      left.redrawZone(zone)
      right.scroll(toFirstLine: CGFloat(Int.random(in: 0..<40, using: &generator)))
    }
  }

  /// 2 面の幅を、1 つの取引で `width` に変える。
  private func resize(_ surfaces: [MetalTextSurface], width: CGFloat) {
    transactMetalTextSurfaces {
      for surface in surfaces {
        surface.viewStateDidChange(
          size: CGSize(width: width, height: 300), scale: 2, visible: false)
      }
    }
  }

  /// 右の面で行を足すか消し、同じ取引で、2 面に詰め物の並びを置き直す。詰め物の数は、2 面の項目の数が揃う並びと、
  /// 食い違う並びの両方を出す。
  private func placeBothAfterShiftingLines(
    _ both: (left: Opened, right: Opened), line: Int, _ generator: inout SplitMix
  ) {
    let (left, right) = (both.left.surface, both.right.surface)
    let text = both.right.document.text
    let content = text.contentRange(ofRow: line)
    let adds = text.lineCount < 4 || line + 1 == text.lineCount || Bool.random(using: &generator)
    right.selectedRange =
      adds
      ? NSRange(location: NSMaxRange(content), length: 0)
      : NSRange(location: content.location, length: text.lineStart(line + 1) - content.location)
    let pads = { (lineCount: Int, count: Int, generator: inout SplitMix) in
      var lines: [Int: Int] = [:]
      for _ in 0..<count {
        lines[Int.random(in: 0...lineCount, using: &generator), default: 0] += 1
      }
      return lines.sorted { $0.key < $1.key }.map {
        RowInsertion(
          line: $0.key, content: .lines(Array(repeating: InsertedLine(style: 0), count: $0.value)))
      }
    }
    right.input {
      right.editor.perform(adds ? .insert("\nnew line") : .deleteSelection)
      let lines = (both.left.document.text.lineCount, both.right.document.text.lineCount)
      let extra = Int.random(in: 0..<3, using: &generator)
      var counts = (max(0, lines.1 - lines.0) + extra, max(0, lines.0 - lines.1) + extra)
      if Int.random(in: 0..<3, using: &generator) == 0 {
        counts.0 += Int.random(in: 1..<3, using: &generator)
      }
      left.setRows(SurfaceRows(insertions: pads(lines.0, counts.0, &generator)))
      right.setRows(SurfaceRows(insertions: pads(lines.1, counts.1, &generator)))
    }
  }
}
