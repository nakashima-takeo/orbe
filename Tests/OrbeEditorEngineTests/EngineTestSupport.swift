import AppKit
import Metal
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// 面のテストの足場。本物の文書（`EditorDocument`）に面を結び、窓に載せずに大きさと倍率を与える。
@MainActor
class EngineTestCase: XCTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
  }

  /// 見本の見え方の、折り返す字の量の上限。Orbe の既定（`EditorStyle.wrapLimit`）と同じ値で、上限の前後の大きさの関門
  /// （`LineWrapPerfTests`）が、製品の上限を確かめる。
  static let wrapLimit = 2_400_000

  /// 見本の見え方（Orbe の既定に近い値。色は外観に依らない固定値）。`wrapLimit` は折り返す字の量の上限。
  static func style(wrapLimit: Int = EngineTestCase.wrapLimit) -> TextSurfaceStyle {
    let text = NSColor(srgbRed: 0.8, green: 0.8, blue: 0.8, alpha: 1)
    return TextSurfaceStyle(
      font: .monospacedSystemFont(ofSize: 12, weight: .regular), lineHeight: 18,
      wrapLimit: wrapLimit, topInset: 4,
      textColor: text, backgroundColor: NSColor(srgbRed: 0.12, green: 0.12, blue: 0.12, alpha: 1),
      caretColor: .white, caretSize: CGSize(width: 1.5, height: 14),
      selectionColor: NSColor(srgbRed: 0.15, green: 0.31, blue: 0.47, alpha: 1),
      inactiveSelectionColor: NSColor(srgbRed: 0.23, green: 0.24, blue: 0.26, alpha: 1),
      gutterFont: .monospacedSystemFont(ofSize: 11, weight: .regular),
      gutterTextColor: NSColor(srgbRed: 0.43, green: 0.46, blue: 0.51, alpha: 1), gutterWidth: 44,
      gutterTrailingInset: 16,
      roleColors: [
        .keyword: NSColor(srgbRed: 0.34, green: 0.61, blue: 0.84, alpha: 1),
        .keywordControl: NSColor(srgbRed: 0.77, green: 0.53, blue: 0.75, alpha: 1),
        .type: NSColor(srgbRed: 0.31, green: 0.79, blue: 0.69, alpha: 1),
        .function: NSColor(srgbRed: 0.86, green: 0.86, blue: 0.67, alpha: 1),
        .string: NSColor(srgbRed: 0.81, green: 0.57, blue: 0.47, alpha: 1),
        .comment: NSColor(srgbRed: 0.42, green: 0.6, blue: 0.33, alpha: 1),
        .variable: NSColor(srgbRed: 0.61, green: 0.86, blue: 1, alpha: 1),
        .punctuation: text,
      ],
      marks: .init(
        gutterWidth: 9, barWidth: 3, barInset: 2, barRadius: 1, triangleSize: 6,
        added: NSColor(srgbRed: 0.2, green: 0.8, blue: 0.4, alpha: 0.85),
        modified: NSColor(srgbRed: 0.3, green: 0.5, blue: 0.9, alpha: 0.85),
        removed: NSColor(srgbRed: 0.9, green: 0.3, blue: 0.3, alpha: 0.85)),
      decorations: .init(
        whitespaceColor: .gray, whitespaceDiameter: 2, linkUnderlineThickness: 1,
        linkUnderlineOffset: 3, strikethroughThickness: 1),
      highlights: .init(
        findMatch: .yellow, currentFindMatch: .orange, currentFindLine: .gray,
        selectionOccurrence: .gray, selectionOccurrenceInactive: .gray, wordOccurrence: .gray),
      overview: overviewStyle())
  }

  /// 見本の俯瞰の見え方（寸法は Orbe の既定。色は外観に依らない固定値）。
  static func overviewStyle() -> TextSurfaceStyle.Overview {
    let gray = { (white: CGFloat, alpha: CGFloat) in
      NSColor(srgbRed: white, green: white, blue: white, alpha: alpha)
    }
    return TextSurfaceStyle.Overview(
      minimap: .init(
        maxWidth: 120, slider: gray(0.47, 0.2), sliderHover: gray(0.39, 0.35),
        sliderActive: gray(0.75, 0.2),
        selection: NSColor(srgbRed: 0.15, green: 0.31, blue: 0.47, alpha: 1),
        findMatch: NSColor(srgbRed: 0.92, green: 0.36, blue: 0, alpha: 0.33),
        wordOccurrence: NSColor(srgbRed: 0.68, green: 0.84, blue: 1, alpha: 0.15),
        added: NSColor(srgbRed: 0.2, green: 0.8, blue: 0.4, alpha: 1),
        modified: NSColor(srgbRed: 0.3, green: 0.5, blue: 0.9, alpha: 1),
        removed: NSColor(srgbRed: 0.9, green: 0.3, blue: 0.3, alpha: 1)),
      scrollbar: .init(
        width: 14, horizontalHeight: 12, slider: gray(0.47, 0.4), sliderHover: gray(0.39, 0.7),
        sliderActive: gray(0.75, 0.4), border: gray(1, 0.07),
        findMatch: NSColor(srgbRed: 0.82, green: 0.53, blue: 0.09, alpha: 0.49),
        wordOccurrence: gray(0.63, 0.8),
        added: NSColor(srgbRed: 0.2, green: 0.8, blue: 0.4, alpha: 0.6),
        modified: NSColor(srgbRed: 0.3, green: 0.5, blue: 0.9, alpha: 0.6),
        removed: NSColor(srgbRed: 0.9, green: 0.3, blue: 0.3, alpha: 0.6),
        caret: gray(1, 0.7)),
      topShadow: gray(0, 1), minimapShadow: gray(0, 0.08), fadeIn: 0.1, fadeOut: 0.8,
      hideDelay: 0.5)
  }

  /// 開いた文書と、それに結んだ面と、面を載せた文書の形の並び（面を外して開いたなら空の並び）。
  struct Opened {
    let document: EditorDocument
    let surface: MetalTextSurface
    let stack: MetalSurfaceStack
  }

  /// `text` を `name` のファイルとして開き、面を結んで、`size` の大きさの文書の形の並びに載せ、キーの行き先に置く（窓には
  /// 載せない）。`placed` が false なら面を並びに載せず、面へ直に大きさを与える（ほかの並びへ載せる面）。`wraps` が false なら、折り返す字の量の
  /// 上限が 0 の見え方で作る（どの本文も折り返さず、横にスクロールする面）。
  func open(
    _ text: String, name: String = "a.swift", size: CGSize = CGSize(width: 800, height: 600),
    scale: CGFloat = 2, style: TextSurfaceStyle? = nil, waitForColors: Bool = true,
    wraps: Bool = true, placed: Bool = true
  ) throws -> Opened {
    let url = TestScratch.caseDir.appendingPathComponent(UUID().uuidString).appendingPathComponent(
      name)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
    var style = style ?? Self.style()
    if !wraps { style.wrapLimit = 0 }
    let surface = MetalTextSurface(style: style, omittedLabel: { "+\($0)" })
    let document = EditorDocument(
      url: url, contents: try EditorDocument.read(url), surface: surface,
      registry: Self.registry)
    let stack = MetalSurfaceStack(style: style, overview: .document)
    stack.place.reduceMotion = false
    stack.view.appearance = NSAppearance(named: .darkAqua)
    stack.viewStateDidChange(
      size: size, scale: scale, space: FrameMaterial.defaultSpace, visible: false)
    if placed {
      stack.setSections(
        [StackSection(id: 0, body: .surface(surface))], layout: StackLayout())
      stack.keySurface = surface
    } else {
      surface.viewStateDidChange(size: size, scale: scale)
    }
    if waitForColors { XCTAssertTrue(document.waitUntilCaughtUp(timeout: 30)) }
    return Opened(document: document, surface: surface, stack: stack)
  }

  /// queries はテスト実行体の隣（`.build/<config>`）の資源バンドルから解く。
  static let registry = LanguageRegistry(
    queriesRoot: Bundle(for: EngineTestCase.self).bundleURL.deletingLastPathComponent())
}

extension MetalTextSurface {
  /// 描画スレッドが見る材料——出す前の状態をその場で出してから読む（テストが描画スレッドへ問う前に出す）。
  var drawn: FrameMaterial {
    flush()
    return material.read()
  }

  /// 今の表示の構成のまま、並びを置き直す。
  func setRows(_ rows: SurfaceRows) {
    setPresentation(presentation, rows: rows)
  }
}

/// 撮った絵（不透明な地に描いた 2x の 1 コマ）を pt で引く。
struct PixelShot {
  let bytes: [UInt8]
  let width: Int
  let height: Int

  /// (x, y) pt の画素の RGB（sRGB の 0…255）。
  func rgb(_ x: CGFloat, _ y: CGFloat) -> [Int] {
    let i = (Int(y * 2) * width + Int(x * 2)) * 4
    return [Int(bytes[i + 2]), Int(bytes[i + 1]), Int(bytes[i])]
  }

  /// 地（黒）から離れた色か。
  func hasInk(_ x: CGFloat, _ y: CGFloat) -> Bool { rgb(x, y).contains { $0 >= 12 } }
}

@MainActor
extension EngineTestCase {
  /// 出す前の状態を出し、不透明な地（既定は黒）に、時刻 `time`（省けば今）のコマを描いて撮る。
  func pixelShot(
    _ opened: Opened, at time: Double? = nil,
    background: MTLClearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
  ) throws -> PixelShot {
    let id = opened.surface.placed.id
    opened.surface.flush()
    let image = try XCTUnwrap(
      RenderThread.shared.performAndWait {
        Transfer(value: $0.snapshot(id, at: time ?? CACurrentMediaTime(), background: background))
      }
      .value)
    return PixelShot(bytes: GlyphPixelTests.pixels(image), width: image.width, height: image.height)
  }

  /// シェーダの用意が済むまで待つ。用意が済む前の刻みは、描かずに刻みを止める。
  func waitForPipelines() {
    XCTAssertTrue(
      RenderThread.shared.performAndWait { $0.gate.wait() != nil }, "前提: シェーダの用意が済む")
  }
}

/// 横のスクロールの観察（テストだけ）——見せている位置と範囲から読む。
extension MetalTextSurface {
  /// 左へ隠れている幅（半角の桁数）。
  var hiddenColumns: CGFloat {
    let (position, limits) = scrollState()
    return CGFloat(min(max(0, position.x), limits.maximum.x) / Double(config.cell))
  }

  /// 本文の見えている幅（半角の桁数）。
  var visibleColumns: CGFloat {
    CGFloat(max(0, scrollState().limits.viewport.x) / Double(config.cell))
  }

  /// 本文が右にまだ続く（横の位置が範囲の右端より左にある）。
  var clipsRight: Bool {
    let (position, limits) = scrollState()
    return min(max(0, position.x), limits.maximum.x) < limits.maximum.x - 0.25
  }
}

extension SurfaceConfig {
  /// コードの面の構成（番号 1 列・印の列あり・差し込みなし）で `lineCount` 行の文書の行番号の列の幅。
  func columnWidth(lineCount: Int) -> CGFloat {
    gutter(
      lineCount: lineCount, rows: RowLayout(lineHeight: Double(lineHeight)),
      arrangement: SurfaceArrangement()
    ).width
  }
}

/// 差し込んだ行の出どころ（テスト）。`lines` で字の行を足し、その行を指す差し込んだ行を返す。役割は持たない（本文の色）。
/// 字の行を足せるのは、面が写しを引く前だけ——出どころの写しの本文は、出どころが同じ間は変わらない（→ `SurfaceRowSource`）。
/// 並びを置いた後に別の本文を見せるなら、別の出どころを作る。
@MainActor
final class InsertedText: SurfaceRowSource {
  private var texts: [String] = []
  private var content = SurfaceContent(text: TextRope(""), roles: RoleRuns(length: 0), version: 0)
  /// 写しを引かれたか。
  private var isRead = false

  var rowSourceContent: SurfaceContent {
    isRead = true
    return content
  }

  func lines(_ added: [String], style: Int? = nil) -> [InsertedLine] {
    precondition(!isRead, "写しを引かれた出どころの本文は変えない（別の出どころを作る）")
    let first = texts.count
    texts += added
    let text = TextRope(texts.joined(separator: "\n"))
    content = SurfaceContent(text: text, roles: RoleRuns(length: text.length), version: 0)
    return added.indices.map { InsertedLine(line: first + $0, style: style) }
  }

  /// 行 `line` の中身全体に役割 `role` を置き、役割の変わった区間を返す（面へは知らせない）。
  func setRole(_ role: SyntaxRole, line: Int) -> IndexSet {
    let text = content.text
    var roles = content.roles
    let range = NSRange(location: text.lineStart(line), length: texts[line].utf16.count)
    let changed = roles.replace(range, with: [HighlightSpan(range: range, role: role)])
    content = SurfaceContent(text: text, roles: roles, version: 0)
    return changed
  }
}

extension MetalTextSurface {
  /// 面が載っている置き場（面を載せてから使う）。
  var placed: SurfacePlace {
    guard let place else { preconditionFailure("面は並びに載っている") }
    return place
  }

  /// 面を、開いたときに載せた文書の形の並びから外す（ほかの並びへ載せる前に。載っていなければ何もしない）。
  func leaveDocumentStack() {
    guard let stack else { return }
    precondition(stack.overview == .document, "外すのは、開いたときに載せた文書の形の並び")
    stack.setSections([], layout: StackLayout())
  }

  /// 面が載っている並びへ、view の大きさ・倍率・見えているかを渡す（並びが、区画の中の幅で面へ渡す）。
  func placeStateDidChange(size: CGSize, scale: CGFloat = 2, visible: Bool = false) {
    placed.viewStateDidChange(
      size: size, scale: scale, space: FrameMaterial.defaultSpace, visible: visible)
  }
}
