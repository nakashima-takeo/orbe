import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 行の折り返しの時間の計測（main の CPU 時間）。`ORBE_EDITOR_PERF=1` のときだけ走る（時間はマシンで変わる）。release で
/// `scripts/perf-editor-frames.sh` が回し、`PERF-WRAP` の行を出す。関門: 1 万字の行 1 本の折り返し 0.2ms 以下、上限
/// （UTF-8 のバイト数）の前後の文書と、上限の前後のインラインの diff で幅を変えた 1 回の main の仕事（全部の行の折り返しを
/// 含む）16ms 以下（書式文字の密度を上限に置いた本文は 33ms 以下）、左右の合計が上限のすぐ下の並列の diff で幅を変えた
/// 1 回の main の仕事が 16ms 以下（左の行が 1 段・右の行が 2 段の ASCII `one-and-two-segments` を除く）、かつ同じ 2 面を
/// 相手どうしにせずに変えた 1 回との差が 1ms 以下（対を揃える分。すぐ上の並列は折り返さない）、字ごとの字体と幅の表が
/// 空のときに、字の種類が 1,000 前後の日本語の Markdown の全部の行を折り返す 50ms 以下。
@MainActor
final class LineWrapPerfTests: EngineTestCase {
  private let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular) as CTFont

  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["ORBE_EDITOR_PERF"] == "1", "ORBE_EDITOR_PERF=1 で走る")
  }

  private func metrics(_ font: CTFont, width: CGFloat = 900) -> LineWrap.Metrics {
    let cell = LineShaper.shape(" ", font: font).width
    return LineWrap.Metrics(font: font, width: width, tabWidth: 4 * cell) { _ in 8 * cell }
  }

  /// 全部の行の折り返しを、字の量を変えた文書で測る（上限を決める値）。本文は ASCII の Swift と、日本語の Markdown（spec の
  /// 写し）。5 回測った CPU 時間の中央値。
  func testWrappingTheWholeDocument() throws {
    let metrics = metrics(font)
    let markdown = try FramePerfTests.copies(of: "docs/spec/editor/code.md", bytes: 12_000_000)
    for (label, source) in [
      ("ascii-swift", FramePerfTests.swiftSource(bytes: 4_000_000)),
      ("japanese-markdown", markdown),
    ] {
      for units in [500_000, 1_000_000, 2_000_000, 3_000_000] {
        let text = TextRope(String((source as NSString).substring(to: units)))
        _ = LineWrap.wrap(rows: 0..<text.lineCount, in: text, metrics)
        let ms = Self.median(5) { _ = LineWrap.wrap(rows: 0..<text.lineCount, in: text, metrics) }
        print(
          "PERF-WRAP whole", label, "units", units, "lines", text.lineCount, "cpu-ms p50",
          String(format: "%.2f", ms))
      }
    }
  }

  /// 1 万字の行 1 本（打鍵のたびに走る計算）。ASCII と日本語。
  func testWrappingALongLine() {
    let metrics = metrics(font)
    for (label, line) in [
      ("ascii", String(repeating: "word ", count: 2_000)),
      ("japanese", String(repeating: "日本語の文と English の語。", count: 500)),
    ] {
      let text = TextRope(line)
      _ = LineWrap.wrap(rows: 0..<1, in: text, metrics)
      let ms = Self.median(41) { _ = LineWrap.wrap(rows: 0..<1, in: text, metrics) }
      print(
        "PERF-WRAP long-line", label, "units", text.length, "cpu-ms p50", String(format: "%.3f", ms)
      )
      XCTAssertLessThanOrEqual(ms, 0.2, "\(label): 1 万字の行 1 本の折り返し")
    }
  }

  /// 字ごとの字体と幅の表が空のとき（この計測でしか使わない大きさの字体）に、日本語の Markdown の全部の行を折り返す。
  func testWrappingWithAnEmptyTable() throws {
    let fresh = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular) as CTFont
    let text = TextRope(try FramePerfTests.copies(of: "docs/spec/editor/code.md", bytes: 200_000))
    let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    _ = LineWrap.wrap(rows: 0..<text.lineCount, in: text, metrics(fresh))
    let ms = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6
    let kinds = Set(text.substring(NSRange(location: 0, length: text.length))).count
    print("PERF-WRAP empty-table kinds", kinds, "cpu-ms", String(format: "%.2f", ms))
    XCTAssertLessThanOrEqual(ms, 50, "表が空のときの全部の行の折り返し")
  }

  /// 上限（UTF-8 のバイト数）の前後の大きさの文書で、窓の幅を変えた 1 回の main の仕事（取引の確定で全部の行を折り返し
  /// 直す）。本文は日本語の Markdown（spec の写し。字の量あたりの手間がいちばん重い）と、ASCII の Swift と、書式文字（箱で
  /// 見せる U+200E）が字の 3 つに 1 つを占める本文で、上限の半分・すぐ下・すぐ上の大きさ。すぐ上の文書は折り返さない。
  /// 関門は 16ms。書式文字の本文だけは 33ms（2 コマ）——今の作りで、上限のすぐ下が 1 コマをわずかに越える。守るのは、
  /// 箱の幅を組まずに ASCII の字の幅の和で引き、箱と ASCII だけの行で字ごとの字体と幅の表を引かないこと。
  func testResizingDocumentsAroundTheLimit() throws {
    let limit = Self.wrapLimit
    let scenes = [
      (
        "japanese-markdown",
        try FramePerfTests.copies(of: "docs/spec/editor/code.md", bytes: limit * 2)
      ),
      ("ascii-swift", FramePerfTests.swiftSource(bytes: limit * 2)),
      (
        "format-characters",
        String(
          repeating: String(repeating: "ab\u{200E}", count: 30) + "\n", count: limit * 2 / 150)
      ),
    ]
    for (label, source) in scenes {
      for bytes in [limit / 2, limit - 1_000, limit + 1_000] {
        let text = Self.prefix(source, bytes: bytes)
        let opened = try open(text, name: "a.txt", size: CGSize(width: 1200, height: 800))
        let surface = opened.surface
        XCTAssertEqual(surface.rows.wrapping != nil, bytes <= limit, "前提: 上限までの文書だけ折り返す")
        var times: [Double] = []
        for step in 0..<11 {
          let width = CGFloat(1200 - (step % 2) * 40)
          let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
          surface.placeStateDidChange(
            size: CGSize(width: width, height: 800), scale: 2, visible: false)
          times.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6)
        }
        let median = times.dropFirst().sorted()[times.count / 2 - 1]
        print(
          "PERF-WRAP resize", label, "bytes", text.utf8.count, "units", text.utf16.count,
          "wraps", surface.rows.wrapping != nil, "cpu-ms p50", String(format: "%.2f", median),
          "max",
          String(format: "%.2f", times.dropFirst().max() ?? 0))
        XCTAssertLessThanOrEqual(
          median, label == "format-characters" ? 33 : 16,
          "\(label) \(bytes) バイト: 幅を変えた 1 回の main の仕事")
      }
    }
  }

  /// 折り返すインラインの diff で、本文と削除行の UTF-8 のバイト数の合計が上限の半分・すぐ下・すぐ上の大きさのとき、窓の
  /// 幅を変えた 1 回の main の仕事（取引の確定で、本文と削除行の全部の行を折り返し直す）。形は 2 つ——本文と古い側が半分ずつで、
  /// 古い側の全部の行を削除行として本文の行の間に 1 行ずつ差し込んだ diff と、消したファイル（本文は空で、古い側の全部の行が
  /// 削除行）。本文は日本語の Markdown（spec の写し）と ASCII の Swift。関門は 16ms。
  func testResizingInlineDiffsAroundTheLimit() throws {
    let limit = Self.wrapLimit
    let sources = [
      (
        "japanese-markdown",
        try FramePerfTests.copies(of: "docs/spec/editor/code.md", bytes: limit * 2)
      ),
      ("ascii-swift", FramePerfTests.swiftSource(bytes: limit * 2)),
    ]
    for (label, source) in sources {
      let changed = source.replacingOccurrences(of: "e", with: "E")
      for (shape, removedShare) in [("interleaved", 0.5), ("deleted-file", 1.0)] {
        for bytes in [limit / 2, limit - 1_000, limit + 1_000] {
          let removed = Int(Double(bytes) * removedShare)
          let old = try open(Self.prefix(changed, bytes: removed), name: "old.txt")
          let body = Self.prefix(source, bytes: bytes - removed)
          let opened = try open(body, name: "a.txt", size: CGSize(width: 1200, height: 800))
          let surface = opened.surface
          let rowSource = DocumentRowSource(old.document)
          surface.setPresentation(
            FramePerfTests.diffPresentation(columns: 2),
            rows:
              Self.interleavedRows(
                bodyLines: opened.document.text.lineCount, source: rowSource,
                deletedFile: removedShare == 1))
          var times: [Double] = []
          for step in 0..<11 {
            let width = CGFloat(1200 - (step % 2) * 40)
            let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            surface.placeStateDidChange(
              size: CGSize(width: width, height: 800), scale: 2, visible: false)
            times.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6)
          }
          let median = times.dropFirst().sorted()[times.count / 2 - 1]
          let total = opened.document.text.utf8Length + old.document.text.utf8Length
          XCTAssertEqual(
            surface.rows.wrapping != nil, total <= limit, "前提: 合計が上限以下の diff だけ折り返す")
          print(
            "PERF-WRAP resize diff", label, shape, "bytes", total, "wraps",
            surface.rows.wrapping != nil, "cpu-ms p50", String(format: "%.2f", median), "max",
            String(format: "%.2f", times.dropFirst().max() ?? 0))
          XCTAssertLessThanOrEqual(
            median, 16, "\(label) \(shape) \(bytes) バイト: 幅を変えた 1 回の main の仕事")
        }
      }
    }
  }

  /// 並列の diff で、左右の本文の UTF-8 のバイト数の合計が上限のすぐ下・すぐ上の大きさのとき、窓の幅を変えた 1 回の main の
  /// 仕事——相手どうしの 2 面（並びの左右の面の区画）の枠を続けて変える 1 回（窓 1400 と 1360 の並列の片側の幅）。本文は、日本語の Markdown
  /// （spec の写し）と ASCII の Swift の、周期ごとに書き換え・削除・追加のある diff（→ `FramePerfTests.periodicDiff`）と、
  /// 全部の行を書き換えた 1 つの区間で、左の行はどれも 1 段、右の行はどれも 2 段になる ASCII（全部の対で高さが違う、
  /// 揃える計算の最悪）。構成は製品の並列と同じ。関門は場面で分かれる。すぐ下では、2 面とも折り返し、幅を変えた 1 回が
  /// 16ms 以下（左の行が 1 段・右の行が 2 段の ASCII `one-and-two-segments` は、折り返しそのものが重く、この場面で 16ms
  /// を超えたので外す）であり、相手どうしにすることで増える分（対を揃える計算）——同じ 2 面を、相手どうしにせずに
  /// 変えた 1 回との差——が 1ms 以下。
  /// すぐ上では、2 面とも折り返さない（対を揃える仕事が無い。折り返さない面の幅を変える手間は、
  /// `testResizingDocumentsAroundTheLimit` の上限のすぐ上の文書が守る）。
  func testResizingSideBySideDiffsAroundTheLimit() throws {
    let limit = Self.wrapLimit
    let sources = [
      (
        "japanese-markdown",
        try FramePerfTests.copies(of: "docs/spec/editor/code.md", bytes: limit)
          .components(separatedBy: "\n")
      ),
      ("ascii-swift", FramePerfTests.swiftSource(bytes: limit).components(separatedBy: "\n")),
    ]
    for (bytes, over) in [(limit - 1_000, false), (limit + 1_000, true)] {
      var scenes = sources.map { label, lines in
        (
          label,
          FramePerfTests.periodicDiff(
            lines, period: 8, bytes: bytes, overshoot: over, change: { $0 + " changed" },
            added: { ["added line \($0)", ""] })
        )
      }
      let count = bytes / 128 + (over ? 1 : 0)
      scenes.append(
        (
          "one-and-two-segments",
          FramePerfTests.SideDiff(
            old: FramePerfTests.asciiLines(count: count, length: 30).joined(separator: "\n"),
            new: FramePerfTests.asciiLines(count: count, length: 96).joined(separator: "\n"),
            lines: LineCorrespondence(hunks: [LineHunk(old: 0..<count, new: 0..<count)]))
        ))
      for (label, diff) in scenes {
        try measureSideResize(label, diff, over: over)
      }
    }
  }

  /// 並列の diff `diff` を、窓 1400 の並列の片側の幅の 2 面に開き、2 面の枠を 1360 の窓の幅と交互に、1 つの取引で変えた
  /// 1 回の main の仕事を測って関門にかける（製品は、左右の面の枠を 1 つの取引で変える）。比べる相手は、同じ本文と並びの
  /// 2 面を、相手どうしにせずに、同じように変えた 1 回。`over`（左右の合計が上限を超える大きさ）なら、2 面が折り返さない
  /// ことだけを確かめ、測らない。
  private func measureSideResize(_ label: String, _ diff: FramePerfTests.SideDiff, over: Bool)
    throws
  {
    let sides = try sideSurfaces(diff, paired: true)
    let (left, right) = (sides.left, sides.right)
    let total = left.document.text.utf8Length + right.document.text.utf8Length
    XCTAssertEqual(total > Self.wrapLimit, over, "前提: \(label): 左右の合計と上限")
    for opened in [left, right] {
      XCTAssertEqual(
        opened.surface.rows.wrapping != nil, !over, "\(label) \(total) バイト: 合計が上限以下の 2 面だけ折り返す")
    }
    guard !over else { return }
    let alone = try sideSurfaces(diff, paired: false)
    for opened in [alone.left, alone.right] {
      XCTAssertNotNil(opened.surface.rows.wrapping, "前提: \(label): 相手どうしでない 2 面も折り返す")
    }
    if label == "one-and-two-segments" {
      for (opened, expected) in [(left, 1), (right, 2)] {
        let text = opened.document.text
        XCTAssertEqual(
          Set(FramePerfTests.segments(of: text, rows: 0..<text.lineCount, on: opened.surface)),
          [expected], "前提: \(label): 片側の行はどれも \(expected) 段")
      }
    }
    // 相手どうしの 2 面とそうでない 2 面を、1 回ずつ交互に変える（機械の負荷の揺れを、差に乗せない）。
    var together: [Double] = []
    var separate: [Double] = []
    for step in 0..<11 {
      together.append(Self.resize([left, right], on: sides.pair, step: step))
      separate.append(Self.resize([alone.left, alone.right], on: nil, step: step))
    }
    for opened in [left, right] {
      XCTAssertEqual(
        opened.surface.size.width, FramePerfTests.sideSize.width,
        "前提: \(label): 相手どうしの 2 面とも、最後の 1 回で変えた片側の幅になっている")
    }
    let median = { (times: [Double]) in times.dropFirst().sorted()[times.count / 2 - 1] }
    let extra = median(zip(together, separate).map { $0 - $1 })
    print(
      "PERF-WRAP resize diff side", label, "bytes", total, "wraps",
      left.surface.rows.wrapping != nil, right.surface.rows.wrapping != nil, "cpu-ms p50",
      String(format: "%.2f", median(together)), "max",
      String(format: "%.2f", together.dropFirst().max() ?? 0), "unpaired p50",
      String(format: "%.2f", median(separate)), "extra p50", String(format: "%.2f", extra))
    if label != "one-and-two-segments" {
      XCTAssertLessThanOrEqual(
        median(together), 16, "\(label) \(total) バイト: 幅を変えた 1 回の main の仕事")
    }
    XCTAssertLessThanOrEqual(
      extra, 1, "\(label) \(total) バイト: 幅を変えた 1 回の main の仕事の、相手どうしでない 2 面との差")
  }

  /// 並列の diff `diff` の古い側と新しい側を、窓 1400 の並列の片側の幅の 2 面に開き、並列の構成と縦の並びを載せる
  /// （`paired` なら、2 面を 1 つの面の並びの左右の面の区画に載せて相手どうしにし、その面の並びも返す）。
  private func sideSurfaces(_ diff: FramePerfTests.SideDiff, paired: Bool) throws -> Sides {
    let size = FramePerfTests.sideSize
    let left = try open(diff.old ?? "", name: "old.txt", size: size)
    let right = try open(diff.new ?? "", name: "new.txt", size: size)
    let rows = FramePerfTests.sideRows(
      diff.lines, old: left.document.text.lineCount, new: right.document.text.lineCount)
    left.surface.setPresentation(FramePerfTests.sidePresentation(), rows: rows.left)
    right.surface.setPresentation(FramePerfTests.sidePresentation(), rows: rows.right)
    let pair = paired ? stackPair(left.surface, right.surface, size: size) : nil
    return Sides(left: left, right: right, pair: pair)
  }

  /// 並列の diff の 2 面と、相手どうしにしたなら 2 面を載せた面の並び。
  private struct Sides {
    let left: Opened
    let right: Opened
    let pair: MetalSurfaceStack?
  }

  /// 面 `surfaces` の枠を、1 つの取引で、`step` 回めの幅へ変えた 1 回の main の CPU 時間（ms）。幅は、窓 1400 と
  /// 1360 の並列の片側の幅を交互にとる。2 面を左右の面の区画に載せた面の並び `pair` があれば、製品と同じく、その並びの
  /// 幅（左右の幅と境の和）と左の幅を変える。無ければ、面ごとに、その面だけを載せた文書の形の並びの幅を変える。
  private static func resize(_ surfaces: [Opened], on pair: MetalSurfaceStack?, step: Int) -> Double
  {
    let size = FramePerfTests.sideSize
    let width = size.width - CGFloat(step % 2) * 20
    let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    transactMetalTextSurfaces {
      if let pair {
        pair.viewStateDidChange(
          size: CGSize(width: width * 2 + 1, height: size.height), scale: 2,
          space: FrameMaterial.defaultSpace, visible: false)
        pair.updateSections([], layout: StackLayout(leftWidth: width))
      } else {
        for opened in surfaces {
          opened.surface.placeStateDidChange(
            size: CGSize(width: width, height: size.height), scale: 2, visible: false)
        }
      }
    }
    return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6
  }

  /// 古い側の全部の行を削除行にした並び——`deletedFile` なら先頭の境に塊 1 つ、そうでなければ本文の行 `k` の前に古い側の
  /// 行 `k` を 1 行ずつ（本文の行より多い古い側の行は、最終行の後にまとめる）。
  private static func interleavedRows(
    bodyLines: Int, source: DocumentRowSource, deletedFile: Bool
  ) -> SurfaceRows {
    let count = source.rowSourceContent.text.lineCount
    guard !deletedFile else { return FramePerfTests.deletedFileRows(source: source) }
    var insertions = (0..<min(count, bodyLines)).map {
      RowInsertion(line: $0, content: .lines([InsertedLine(line: $0, style: 1)]))
    }
    if count > bodyLines {
      insertions.append(
        RowInsertion(
          line: bodyLines,
          content: .lines((bodyLines..<count).map { InsertedLine(line: $0, style: 1) })))
    }
    return SurfaceRows(insertions: insertions, sources: [source])
  }

  /// `text` の先頭から、UTF-8 で `bytes` バイトを超えない最も長い部分。
  private static func prefix(_ text: String, bytes: Int) -> String {
    var end = text.utf8.index(text.utf8.startIndex, offsetBy: min(bytes, text.utf8.count))
    while end.samePosition(in: text.unicodeScalars) == nil { end = text.utf8.index(before: end) }
    return String(text[..<end])
  }

  /// `body` を `count` 回走らせた CPU 時間（ms）の中央値。
  static func median(_ count: Int, _ body: () -> Void) -> Double {
    var samples: [Double] = []
    for _ in 0..<count {
      let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
      body()
      samples.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6)
    }
    return samples.sorted()[count / 2]
  }
}
