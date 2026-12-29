import AppKit
import Metal
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

@MainActor
class EngineTestCase: XCTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
  }

  static let wrapLimit = 2_400_000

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

  struct Opened {
    let document: EditorDocument
    let surface: MetalTextSurface
    let stack: MetalSurfaceStack
  }

  func makeIsolatedPasteboard() -> NSPasteboard {
    let board = NSPasteboard(name: NSPasteboard.Name("dev.orbe.test.\(UUID().uuidString)"))
    addTeardownBlock { board.releaseGlobally() }
    return board
  }

  func makeSurfaceStack(
    style: TextSurfaceStyle? = nil, overview: StackOverview = .thumbs, loadView: Bool = true
  ) -> MetalSurfaceStack {
    let stack = MetalSurfaceStack(
      style: style ?? Self.style(), overview: overview, pasteboard: makeIsolatedPasteboard())
    stack.place.reduceMotion = false
    if loadView {
      stack.view.appearance = NSAppearance(named: .darkAqua)
      stack.place.view.currentModifierFlags = { [] }
    }
    return stack
  }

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
    let stack = makeSurfaceStack(style: style, overview: .document)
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

  static let registry = LanguageRegistry(
    queriesRoot: Bundle(for: EngineTestCase.self).bundleURL.deletingLastPathComponent())
}

extension MetalTextSurface {
  var drawn: FrameMaterial {
    flush()
    return material.read()
  }

  func setRows(_ rows: SurfaceRows) {
    setPresentation(presentation, rows: rows)
  }
}

struct PixelShot {
  let bytes: [UInt8]
  let width: Int
  let height: Int

  func rgb(_ x: CGFloat, _ y: CGFloat) -> [Int] {
    let i = (Int(y * 2) * width + Int(x * 2)) * 4
    return [Int(bytes[i + 2]), Int(bytes[i + 1]), Int(bytes[i])]
  }

  func hasInk(_ x: CGFloat, _ y: CGFloat) -> Bool { rgb(x, y).contains { $0 >= 12 } }
}

@MainActor
extension EngineTestCase {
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

  func waitForPipelines() {
    XCTAssertTrue(
      RenderThread.shared.performAndWait { $0.gate.wait() != nil }, "前提: シェーダの用意が済む")
  }
}

extension MetalTextSurface {
  var hiddenColumns: CGFloat {
    let (position, limits) = scrollState()
    return CGFloat(min(max(0, position.x), limits.maximum.x) / Double(config.cell))
  }

  var visibleColumns: CGFloat {
    CGFloat(max(0, scrollState().limits.viewport.x) / Double(config.cell))
  }

  var clipsRight: Bool {
    let (position, limits) = scrollState()
    return min(max(0, position.x), limits.maximum.x) < limits.maximum.x - 0.25
  }
}

extension SurfaceConfig {
  func columnWidth(lineCount: Int) -> CGFloat {
    gutter(
      lineCount: lineCount, rows: RowLayout(lineHeight: Double(lineHeight)),
      arrangement: SurfaceArrangement()
    ).width
  }
}

@MainActor
final class InsertedText: SurfaceRowSource {
  private var texts: [String] = []
  private var content = SurfaceContent(text: TextRope(""), roles: RoleRuns(length: 0), version: 0)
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
  var placed: SurfacePlace {
    guard let place else { preconditionFailure("面は並びに載っている") }
    return place
  }

  func leaveDocumentStack() {
    guard let stack else { return }
    precondition(stack.overview == .document, "外すのは、開いたときに載せた文書の形の並び")
    stack.setSections([], layout: StackLayout())
  }

  func placeStateDidChange(size: CGSize, scale: CGFloat = 2, visible: Bool = false) {
    placed.viewStateDidChange(
      size: size, scale: scale, space: FrameMaterial.defaultSpace, visible: visible)
  }
}
