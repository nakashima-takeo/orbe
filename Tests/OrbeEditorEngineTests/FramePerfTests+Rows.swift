import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension FramePerfTests {
  func testManyRows() throws {
    let small = try measure(
      label: "200KB rows", text: Self.swiftSource(bytes: 200_000), prepare: Self.insertRows)
    let large = try measure(
      label: "1MB rows", text: Self.swiftSource(bytes: 1_000_000), prepare: Self.insertRows)
    print("PERF-FRAMES rows 1MB/200KB cpu p50", String(format: "%.2f", large / small))
    XCTAssertLessThanOrEqual(large, small * 2, "1MB の 1 コマの CPU の中央値は 200KB の 2 倍以内")

    let opened = try attach(Self.swiftSource(bytes: 1_000_000))
    Self.insertRows(opened)
    let surface = opened.surface
    surface.updateFocus(true)
    let middle = opened.document.text.lineCount / 2
    surface.selectedRange = NSRange(location: opened.document.text.lineStart(middle), length: 0)
    surface.reveal(NSRange(location: surface.caretLocation, length: 0), policy: .center)
    waitUntilIdle(surface)
    let main = typeKeys(surface, count: 60, interval: 0.05) { surface, _ in
      surface.editor.perform(.newline(indents: false))
    }
    print(
      "PERF-FRAMES rows 1MB newline keystroke main CPU p50", Self.ms(Self.quantile(main.cpu, 0.5)),
      "p99", Self.ms(Self.quantile(main.cpu, 0.99)), "/ main wall (参考) p99",
      Self.ms(Self.quantile(main.wall, 0.99)), "/ insertions", surface.rows.count)
    XCTAssertLessThanOrEqual(Self.quantile(main.cpu, 0.99), 1, "行の増える打鍵 1 回の main の仕事")
  }

  func testTypingIntoAZoneField() throws {
    let opened = try attach(Self.swiftSource(bytes: 1_000_000))
    let surface = opened.surface
    let field = ZoneTextField(id: "perf-reply", style: ThreadZone.fieldStyle())
    let thread = ThreadZone(comment: "打つ返信。", field: field)
    thread.surface = surface
    let lineCount = opened.document.text.lineCount
    let middle = lineCount / 2 / 10 * 10 + 5
    let source = InsertedText()
    var insertions = Self.rowInsertions(lineCount: lineCount, source: source)
    insertions.insert(
      RowInsertion(line: middle, content: .zone(thread)),
      at: insertions.firstIndex { $0.line > middle } ?? insertions.count)
    surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: insertions, sources: [source]))
    surface.updateFocus(true)
    surface.focus(field)
    surface.reveal(
      NSRange(location: opened.document.text.lineStart(middle), length: 0), policy: .center)
    gateFieldStrokes(surface, label: "zone-field 1MB")
    XCTAssertEqual(field.text.length, 120, "打鍵は入力欄に入る")
    var started = CACurrentMediaTime()
    surface.redrawZone(thread)
    let one = CACurrentMediaTime() - started
    started = CACurrentMediaTime()
    surface.placeStateDidChange(size: CGSize(width: 700, height: 600), scale: 2, visible: true)
    let all = CACurrentMediaTime() - started
    print(
      "PERF-FRAMES zone picture main: one zone", Self.ms(one * 1000), "/ width change",
      surface.zones.count, "zones", Self.ms(all * 1000))
  }

  func gateFieldStrokes(_ surface: MetalTextSurface, label: String) {
    waitUntilIdle(surface)
    for interval in [0.1, 1.0 / 30] {
      let name = "\(Int((interval * 1000).rounded()))ms"
      reset(surface)
      let main = typeKeys(surface, count: 60, interval: interval) { surface, k in
        surface.primarySite?.editor.perform(.insert(k % 7 == 6 ? " " : "x"))
      }
      waitUntilIdle(surface)
      let typing = totals(surface).typing.sorted()
      XCTAssertGreaterThanOrEqual(typing.count, 55, "\(name): 前提: 打鍵が画面に出た")
      print(
        "PERF-FRAMES", label, name, "keystroke→present median",
        Self.ms(Self.quantile(typing, 0.5)), "p95", Self.ms(Self.quantile(typing, 0.95)),
        "/ main CPU p50", Self.ms(Self.quantile(main.cpu, 0.5)), "p99",
        Self.ms(Self.quantile(main.cpu, 0.99)))
      XCTAssertLessThanOrEqual(Self.quantile(typing, 0.5), 12.5, "\(name): 打鍵→present の中央値")
      XCTAssertLessThanOrEqual(Self.quantile(typing, 0.95), 17, "\(name): 打鍵→present の p95")
      XCTAssertLessThanOrEqual(Self.quantile(main.cpu, 0.99), 1, "\(name): 打鍵 1 回の main の仕事")
    }
  }

  func testPaintingALongParagraphGrowsLinearly() throws {
    let look = ZonePainter.Look(
      appearance: try XCTUnwrap(NSAppearance(named: .darkAqua)),
      space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), scale: 2)
    for coded in [false, true] {
      let costs = [2_000, 8_000].map { length -> Double in
        let (comment, content) = Self.longParagraph(length, coded: coded)
        let picture = ThreadZone(comment: comment, content: content).picture(width: 700)
        let painter = ZonePainter()
        let times = (0..<9).map { _ -> Double in
          let started = CACurrentMediaTime()
          _ = painter.paint(picture, look) { _ in 0 }
          return CACurrentMediaTime() - started
        }
        return Self.quantile(times.sorted(), 0.5)
      }
      print(
        "PERF-FRAMES zone long paragraph paint main\(coded ? " (inline code)" : ""): 2000 chars",
        Self.ms(costs[0]), "/ 8000 chars", Self.ms(costs[1]), "/ ratio",
        String(format: "%.2f", costs[1] / costs[0]))
      XCTAssertLessThanOrEqual(costs[1], costs[0] * 6, "写す時間は段落の長さに比例する（コード: \(coded)）")
    }
  }

  func testTypesettingALongParagraphGrowsLinearly() {
    for coded in [false, true] {
      let costs = [2_000, 8_000].map { length -> Double in
        let (comment, content) = Self.longParagraph(length, coded: coded)
        let text = content ?? ThreadZone.content(comment)
        let times = (0..<9).map { _ -> Double in
          let started = CACurrentMediaTime()
          _ = ZoneTextLayout.typeset(text, width: 700)
          return CACurrentMediaTime() - started
        }
        return Self.quantile(times.sorted(), 0.5)
      }
      print(
        "PERF-FRAMES zone long paragraph typeset\(coded ? " (inline code)" : ""): 2000 chars",
        Self.ms(costs[0]), "/ 8000 chars", Self.ms(costs[1]), "/ ratio",
        String(format: "%.2f", costs[1] / costs[0]))
      XCTAssertLessThanOrEqual(costs[1], costs[0] * 6, "組む時間は段落の長さに比例する（コード: \(coded)）")
    }
  }

  func testTypesettingALongCodeAcrossWindowsGrowsLinearly() {
    let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    let costs = [8_000, 32_000].map { length -> Double in
      let text = ZoneStyledText([
        ("see ", ZoneTextStyle(font: ThreadZone.bodyFont, color: ThreadZone.ink)),
        (
          String(repeating: "1 ", count: length / 2),
          ZoneTextStyle(font: mono, color: ThreadZone.accent, padding: 4)
        ),
      ])
      let times = (0..<9).map { _ -> Double in
        let started = CACurrentMediaTime()
        _ = ZoneTextLayout.typeset(text, width: 700)
        return CACurrentMediaTime() - started
      }
      return Self.quantile(times.sorted(), 0.5)
    }
    print(
      "PERF-FRAMES zone long code typeset: 8000 chars", Self.ms(costs[0]), "/ 32000 chars",
      Self.ms(costs[1]), "/ ratio", String(format: "%.2f", costs[1] / costs[0]))
    XCTAssertLessThanOrEqual(costs[1], costs[0] * 6, "区切りをまたぐコードを組む時間は段落の長さに比例する")
  }

  static func longParagraph(_ length: Int, coded: Bool) -> (String, ZoneStyledText?) {
    let sentence = "tail だけ見ると、間に別種のイベントが挟まったときに畳み損ねない？"
    let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    let comment = String(
      String(repeating: sentence, count: length / sentence.count + 1).prefix(length))
    guard coded else { return (comment, nil) }
    let units = Array(comment.utf16)
    let content = ZoneStyledText(
      stride(from: 0, to: units.count, by: 20).map { start in
        let part = String(decoding: units[start..<min(start + 20, units.count)], as: UTF16.self)
        return (
          part,
          start / 20 % 2 == 0
            ? ZoneTextStyle(font: ThreadZone.bodyFont, color: ThreadZone.ink)
            : ZoneTextStyle(font: mono, color: ThreadZone.accent, padding: 4)
        )
      })
    return (comment, content)
  }

  static func insertRows(_ opened: Opened) {
    let surface = opened.surface
    surface.setPresentation(SurfacePresentation(showsMinimap: false), rows: SurfaceRows())
    let source = InsertedText()
    surface.setRows(
      SurfaceRows(
        insertions: Self.rowInsertions(lineCount: opened.document.text.lineCount, source: source),
        sources: [source]))
    surface.flush()
  }

  static func rowInsertions(lineCount: Int, source: InsertedText) -> [RowInsertion] {
    stride(from: 10, to: lineCount, by: 10).enumerated().map { k, line in
      k % 2 == 0
        ? RowInsertion(
          line: line, content: .lines(source.lines(["- removed \(k) a", "- removed \(k) b"])))
        : RowInsertion(
          line: line,
          content: .zone(
            ThreadZone(
              comment: "スクロールしても、この枠は本文の行の境から離れない。試し \(k) の本文は幅で折り返す。")))
    }
  }
}
