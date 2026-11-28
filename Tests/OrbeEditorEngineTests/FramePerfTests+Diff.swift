import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// diff の面の計測（`FramePerfTests` と同じ場で、`ORBE_EDITOR_PERF=1` のときだけ走る）。インラインは 1MB の文書に、8 行
/// ごとに別の 1MB の版（構文の色つき）の 3 行を指す削除の差し込みを置き（約 1.6 万行）、行の型の地と記号を付ける。並列は
/// 1MB の 2 面に詰め物の差し込みを置き、スクロールを共にして片側だけに指を流す。関門は本文だけのときと同じ（1 コマの CPU の
/// p99 2ms 未満・描画スレッド自身が落とすコマ 0）。打鍵は、同じ差し込みを置いた編集できる面（インラインと並列の右）で、
/// コードの面の打鍵と同じ関門にかける。インラインは、折り返さない構成（並列と上限を超えた diff の道）と折り返す構成の
/// 両方で測り、折り返す構成には、追加・文脈・削除行のどれも長い日本語の段落の diff と、消した大きなファイル（全部が削除行）を
/// 足す。壊れると、削除行の多い diff や並列の diff でスクロールのコマが落ちる・diff の中で打った字が遅れて出る。
extension FramePerfTests {
  func testDiffInline() throws {
    try measureDiffInline(wraps: false)
  }

  func testWrappedDiffInline() throws {
    try measureDiffInline(wraps: true)
  }

  /// 1MB の Swift のインラインの diff のスクロール（`wraps` は折り返す構成か）。
  func measureDiffInline(wraps: Bool) throws {
    let old = try open(
      Self.swiftSource(bytes: 1_000_000).replacingOccurrences(of: "Item", with: "Old"))
    let source = DocumentRowSource(old.document)
    _ = try measure(
      label: wraps ? "1MB wrapped diff inline" : "1MB diff inline",
      text: Self.swiftSource(bytes: 1_000_000)
    ) { opened in
      let lineCount = opened.document.text.lineCount
      opened.surface.setPresentation(
        Self.diffPresentation(columns: 2, wraps: wraps),
        rows: Self.inlineRows(lineCount: lineCount, source: source))
      opened.surface.isEditable = false
    }
  }

  /// 1 行が 2,000 字級の日本語の段落が並ぶ文書の、折り返すインラインの diff のスクロール——文脈の行・追加の行・削除行の
  /// どれも長い段落。
  func testWrappedLongParagraphDiff() throws {
    let old = try open(
      Self.paragraphs(length: 2_000, bytes: 200_000).replacingOccurrences(
        of: "段", with: "行"))
    let source = DocumentRowSource(old.document)
    _ = try measure(
      label: "wrapped-paragraphs diff inline", text: Self.paragraphs(length: 2_000, bytes: 200_000)
    ) { opened in
      let lineCount = opened.document.text.lineCount
      opened.surface.setPresentation(
        Self.diffPresentation(columns: 2, wraps: true),
        rows: Self.paragraphRows(lineCount: lineCount, source: source))
      opened.surface.isEditable = false
    }
  }

  /// 消した 1MB の Swift の、折り返すインラインの diff のスクロール——本文は空で、先頭の境に全部の行を指す削除行の塊 1 つ
  /// （数万行）。
  func testWrappedDeletedFileDiff() throws {
    let old = try open(Self.swiftSource(bytes: 1_000_000))
    let source = DocumentRowSource(old.document)
    _ = try measure(label: "1MB deleted file diff inline", text: "") { opened in
      opened.surface.setPresentation(
        Self.diffPresentation(columns: 2, wraps: true), rows: Self.deletedFileRows(source: source))
      opened.surface.isEditable = false
    }
  }

  func testDiffSideBySide() throws {
    let text = Self.swiftSource(bytes: 1_000_000)
    let left = try attach(text.replacingOccurrences(of: "Item", with: "Old"))
    let right = try attach(text)
    for (index, opened) in [left, right].enumerated() {
      opened.surface.setPresentation(
        Self.diffPresentation(columns: 1),
        rows:
          Self.paddedRows(lineCount: opened.document.text.lineCount, odd: index == 1))
      opened.surface.isEditable = false
    }
    left.surface.shareScroll(with: right.surface)
    waitUntilIdle(left.surface)
    waitUntilIdle(right.surface)
    print("PERF-FRAMES 1MB diff side lines", right.document.text.lineCount)
    for loaded in [false, true] {
      let name = loaded ? "main-load" : "no-load"
      if loaded { startLoad() }
      for driven in [left, right] {
        reset(left.surface)
        reset(right.surface)
        runDrag([driven.surface], seconds: 3, speed: 2400)
        runFlick(driven.surface, peak: 6000)
        waitUntilIdle(left.surface)
        waitUntilIdle(right.surface)
        let side = driven.surface === left.surface ? "driven-left" : "driven-right"
        report("1MB diff side left", "\(name) \(side)", totals(left.surface))
        report("1MB diff side right", "\(name) \(side)", totals(right.surface))
        XCTAssertEqual(left.surface.scrollPosition, right.surface.scrollPosition, "2 面は同じ位置")
      }
      load?.invalidate()
      load = nil
    }
  }

  /// diff の見え方を載せた編集できる 1MB の面での打鍵——インラインは削除の差し込みと行の型、並列の右は詰め物とスクロールの
  /// 共有。関門はコードの面の打鍵と同じ（打鍵→present の中央値 12.5ms・p95 17ms、打鍵 1 回の main の仕事 p99 1ms）。
  func testTypingInDiff() throws {
    let text = Self.swiftSource(bytes: 1_000_000)
    let old = try attach(text.replacingOccurrences(of: "Item", with: "Old"))
    let inline = try attach(text)
    inline.surface.setPresentation(
      Self.diffPresentation(columns: 2, wraps: false),
      rows:
        Self.inlineRows(
          lineCount: inline.document.text.lineCount, source: DocumentRowSource(old.document)))
    _ = gateStrokes(inline, scenario: "typing", label: "1MB diff inline", stroke: Self.type)

    let right = try attach(text)
    for (index, opened) in [old, right].enumerated() {
      opened.surface.setPresentation(
        Self.diffPresentation(columns: 1),
        rows:
          Self.paddedRows(lineCount: opened.document.text.lineCount, odd: index == 1))
    }
    old.surface.isEditable = false
    old.surface.shareScroll(with: right.surface)
    _ = gateStrokes(right, scenario: "typing", label: "1MB diff side right", stroke: Self.type)
  }

  /// 折り返すインラインの diff での打鍵（関門は `testTypingInDiff` と同じ）——1MB の Swift の diff の中ほどと、1 行が
  /// 5,000 字級の日本語の段落の diff の、折り返した追加の行の途中と、文脈の行の頭（字と Enter）。
  func testTypingInAWrappedInlineDiff() throws {
    let text = Self.swiftSource(bytes: 1_000_000)
    let old = try open(text.replacingOccurrences(of: "Item", with: "Old"))
    let swift = try attach(text)
    swift.surface.setPresentation(
      Self.diffPresentation(columns: 2, wraps: true),
      rows:
        Self.inlineRows(
          lineCount: swift.document.text.lineCount, source: DocumentRowSource(old.document)))
    _ = gateStrokes(swift, scenario: "typing", label: "1MB wrapped diff inline", stroke: Self.type)

    let paragraphs = Self.paragraphs(length: 5_000, bytes: 200_000)
    let oldParagraphs = try open(paragraphs.replacingOccurrences(of: "段", with: "行"))
    let markdown = try attach(paragraphs)
    let lineCount = markdown.document.text.lineCount
    markdown.surface.setPresentation(
      Self.diffPresentation(columns: 2, wraps: true),
      rows:
        Self.paragraphRows(lineCount: lineCount, source: DocumentRowSource(oldParagraphs.document)))
    // 中ほどの塊（12 行の文脈の区間・削除の差し込み・4 行の追加の区間）の頭。
    let period = lineCount / 2 / 16 * 16
    let added = period + 14
    XCTAssertEqual(markdown.surface.rows.style(ofLine: added), 0, "前提: 追加の行")
    XCTAssertNil(markdown.surface.rows.style(ofLine: period), "前提: 文脈の行")
    let body = markdown.document.text
    _ = gateStrokes(
      markdown, scenario: "typing", label: "wrapped-paragraphs diff added line",
      caret: body.lineStart(added) + body.contentRange(ofRow: added).length / 2,
      stroke: Self.type)
    _ = gateStrokes(
      markdown, scenario: "typing", label: "wrapped-paragraphs diff context line",
      caret: markdown.document.text.lineStart(period) + 4, stroke: Self.typeWithEnter)
  }

  /// 打鍵 `k`——10 打鍵に 1 回は Enter、それ以外は `type` と同じ。
  static func typeWithEnter(_ surface: MetalTextSurface, _ k: Int) {
    if k % 10 == 9 {
      surface.editor.perform(.insert("\n"))
    } else {
      type(surface, k)
    }
  }

  /// 行の型 0（追加の地と記号）・1（削除の地と記号）・2（詰め物の地）の構成（`wraps` は折り返す構成か）。
  static func diffPresentation(columns: Int, wraps: Bool = false) -> SurfacePresentation {
    SurfacePresentation(
      showsMinimap: false, numberColumns: columns, numberWidth: 44, numberTrailing: 6,
      signWidth: columns == 2 ? 18 : 0, showsMarks: false,
      lineStyles: [
        LineStyle(
          background: NSColor(srgbRed: 0.2, green: 0.4, blue: 0.9, alpha: 0.12), sign: "+",
          signColor: .systemBlue),
        LineStyle(
          background: NSColor(srgbRed: 0.9, green: 0.5, blue: 0.2, alpha: 0.12), sign: "−",
          signColor: .systemOrange),
        LineStyle(background: NSColor(white: 1, alpha: 0.02)),
      ], wraps: wraps)
  }

  /// 8 行ごとに、6 行の文脈の区間と、出どころの 3 行を指す削除の差し込みと、2 行の追加の区間。
  static func inlineRows(lineCount: Int, source: DocumentRowSource) -> SurfaceRows {
    var insertions: [RowInsertion] = []
    var spans: [LineSpan] = []
    var old = 0
    let last = source.rowSourceContent.text.lineCount - 1
    for start in stride(from: 0, to: lineCount - 8, by: 8) {
      spans.append(LineSpan(line: start, otherNumber: old + 1))
      old += 6
      let removed = (0..<3).map { InsertedLine(line: min(old + $0, last), style: 1) }
      insertions.append(RowInsertion(line: start + 6, content: .lines(removed)))
      old += 3
      spans.append(LineSpan(line: start + 6, style: 0))
    }
    return SurfaceRows(insertions: insertions, spans: spans, source: source)
  }

  /// 段落と空の行が交互に並ぶ文書（→ `paragraphs`）の 16 行ごとに、12 行の文脈の区間と、出どころの段落 2 つ（と、その間の
  /// 空の行）を指す削除の差し込みと、4 行の追加の区間。
  static func paragraphRows(lineCount: Int, source: DocumentRowSource) -> SurfaceRows {
    var insertions: [RowInsertion] = []
    var spans: [LineSpan] = []
    var old = 0
    let last = source.rowSourceContent.text.lineCount - 1
    for start in stride(from: 0, to: lineCount - 16, by: 16) {
      spans.append(LineSpan(line: start, otherNumber: old + 1))
      old += 12
      let removed = (0..<3).map { InsertedLine(line: min(old + $0, last), style: 1) }
      insertions.append(RowInsertion(line: start + 12, content: .lines(removed)))
      old += 4
      spans.append(LineSpan(line: start + 12, style: 0))
    }
    return SurfaceRows(insertions: insertions, spans: spans, source: source)
  }

  /// 消したファイルの並び——先頭の境に、出どころの全部の行を指す削除行の塊 1 つ。
  static func deletedFileRows(source: DocumentRowSource) -> SurfaceRows {
    let count = source.rowSourceContent.text.lineCount
    return SurfaceRows(
      insertions: [
        RowInsertion(
          line: 0, content: .lines((0..<count).map { InsertedLine(line: $0, style: 1) }))
      ], source: source)
  }

  /// 12 行ごとに 3 行の詰め物（`odd` なら 6 行ずらす）。
  static func paddedRows(lineCount: Int, odd: Bool) -> SurfaceRows {
    let pads = (0..<3).map { _ in InsertedLine(style: 2) }
    return SurfaceRows(
      insertions: stride(from: odd ? 6 : 12, to: lineCount, by: 12).map {
        RowInsertion(line: $0, content: .lines(pads))
      })
  }
}

/// 文書の写しを出どころにする（構文の色つきの削除行を描かせる）。
@MainActor
final class DocumentRowSource: SurfaceRowSource {
  let document: EditorDocument

  init(_ document: EditorDocument) {
    self.document = document
  }

  var rowSourceContent: SurfaceContent {
    SurfaceContent(text: document.text, roles: document.roles, version: document.version)
  }
}
