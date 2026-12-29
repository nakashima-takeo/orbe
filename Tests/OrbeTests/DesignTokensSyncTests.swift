import AppKit
import DesignTokensCatalogCore
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class DesignTokensSyncTests: OrbeTestCase {
  private func document() throws -> TokenJSON {
    let url = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "docs/design/tokens.json")
    return try TokenJSON.document(Data(contentsOf: url))
  }

  private func compare<Value>(
    _ entries: [DesignTokenCatalogEntry<Value>], _ fields: [String: TokenJSON],
    _ check: (DesignTokenCatalogEntry<Value>, TokenJSON, String) throws -> Void
  ) {
    var remaining = fields
    for entry in entries {
      let source = "\(entry.file) の \(entry.name)"
      guard let json = remaining.removeValue(forKey: entry.name) else {
        XCTFail("\(source) の対応項目不足（Swift \(entry.value)、JSON 未登録または重複）")
        continue
      }
      let context = "Swift \(source) と JSON \(json.path)"
      do {
        try check(entry, json, context)
      } catch {
        XCTFail("\(context) の不一致（Swift \(entry.value)、JSON \(json.raw)）。\(error)")
      }
    }
    for key in remaining.keys.sorted() {
      if let json = remaining[key] {
        XCTFail("\(json.path) の対応項目不足（Swift \(key) 未定義、JSON \(json.raw)）")
      }
    }
  }

  func testNumericTokens() throws {
    let root = try document()
    try compare(DesignTokensCatalog.opacity(), root["opacity"].object()) { entry, json, context in
      let expected = try json.number()
      XCTAssertEqual(entry.value.number, expected, accuracy: 1e-6, context)
    }
    let domains = [
      ("space", DesignTokensCatalog.space()), ("radius", DesignTokensCatalog.radius()),
      ("stroke", DesignTokensCatalog.stroke()),
    ]
    for (domain, entries) in domains {
      try compare(entries, root[domain].object()) { entry, json, context in
        let expected = try json.number()
        XCTAssertEqual(entry.value.number, expected, accuracy: 1e-6, context)
      }
    }
    try compare(DesignTokensCatalog.layout(), root["layout"].object()) { entry, json, context in
      switch entry.value {
      case .int(let actual):
        let expected = try json.integer()
        XCTAssertEqual(actual, expected, context)
      case .cgFloat(let actual):
        let ratio = entry.name == "homeTopSpaceShare"
        let expected = try ratio ? json.ratio() : json.number()
        XCTAssertEqual(Double(actual), expected, accuracy: ratio ? 1e-9 : 1e-6, context)
      }
    }
    try compare(DesignTokensCatalog.motion(), root["motion"].object()) { entry, json, context in
      switch entry.value {
      case .number(let actual):
        let expected = try json.number()
        XCTAssertEqual(actual, expected, accuracy: 1e-6, context)
      case .bezier(let p1, let p2):
        let expected = try json.bezier()
        let actual = [p1.x, p1.y, p2.x, p2.y].map { Double($0) }
        for index in actual.indices {
          XCTAssertEqual(actual[index], expected[index], accuracy: 1e-6, "\(context) 座標 \(index)")
        }
      }
    }
  }

  func testTypography() throws {
    let fields = try document()["type"].typography()
    compare(DesignTokensCatalog.typography(), fields) { entry, json, context in
      switch entry.value {
      case .font(let actual):
        let expected = try json.font()
        XCTAssertEqual(actual, expected, context)
        XCTAssertEqual(actual.pointSize, expected.pointSize, context)
        XCTAssertEqual(actual.fontDescriptor, expected.fontDescriptor, context)
      case .metric(let actual):
        let expected = try json.number()
        XCTAssertEqual(Double(actual), expected, accuracy: 1e-6, context)
      }
    }
  }

  private func resolve(_ color: NSColor, under appearance: NSAppearance) throws -> TokenRGBA {
    var resolved: NSColor?
    appearance.performAsCurrentDrawingAppearance {
      resolved = color.usingColorSpace(.sRGB)
    }
    let srgb = try XCTUnwrap(resolved)
    let red = Int((srgb.redComponent * 255).rounded())
    let green = Int((srgb.greenComponent * 255).rounded())
    let blue = Int((srgb.blueComponent * 255).rounded())
    return TokenRGBA(rgb: (red << 16) | (green << 8) | blue, alpha: Double(srgb.alphaComponent))
  }

  func testColors() throws {
    let root = try document()
    let modes = [
      ("light", try XCTUnwrap(NSAppearance(named: .aqua))),
      ("dark", try XCTUnwrap(NSAppearance(named: .darkAqua))),
    ]
    var lookups: [(String, [SyntaxRole: NSColor])] = []
    let entries = DesignTokensCatalog.color().filter { entry in
      if case .roleLookup(let roles) = entry.value {
        lookups.append(("\(entry.file) の \(entry.name)", roles))
        return false
      }
      return true
    }
    var registered: [[TokenRGBA]] = []
    try compare(entries, root.colorEntries()) { entry, json, context in
      if case .single(let color) = entry.value {
        var pair: [TokenRGBA] = []
        for (mode, appearance) in modes {
          let actual = try self.resolve(color, under: appearance)
          let expected = try json.rgba(mode: mode, colors: root["color"])
          XCTAssertTrue(
            actual.matches(expected), "\(context) \(mode)（Swift \(actual)、JSON \(expected)）")
          pair.append(expected)
        }
        registered.append(pair)
      }
      if case .palette(let colors) = entry.value {
        for (mode, appearance) in modes {
          let expected = try json.palette(mode: mode)
          XCTAssertEqual(colors.count, expected.count, "\(context) \(mode)")
          for (index, (color, sample)) in zip(colors, expected).enumerated() {
            let actual = try self.resolve(color, under: appearance)
            XCTAssertTrue(
              actual.matches(sample), "\(context) \(mode)[\(index)]（Swift \(actual)、JSON \(sample)）"
            )
          }
        }
      }
    }
    for (source, roles) in lookups {
      for (role, color) in roles {
        let pair = try modes.map { try resolve(color, under: $0.1) }
        XCTAssertTrue(
          registered.contains { $0.elementsEqual(pair) { $0.matches($1) } },
          "\(source)[\(role)] の対応色不足（Swift light / dark \(pair)、JSON 未登録）")
      }
    }
  }
}

extension DesignTokensSyncTests {
  func testDefinitionFiles() {
    for name in [
      "DesignTokens.swift", "DesignTokens+Home.swift", "DesignTokens+HarnessSearch.swift",
    ] {
      XCTAssertTrue(DesignTokensSourceScanner.isTokenFile(name), name)
    }
    for name in [
      "DesignTokens+Glass.swift", "DesignTokens+HarnessTextMetrics.swift",
      "DesignTokens+SwiftUI.swift", "DesignTokens+.swift", "DesignTokens.generated.swift",
      "DesignTokens+Home.swift.bak", "OrbePalette.swift",
    ] {
      XCTAssertFalse(DesignTokensSourceScanner.isTokenFile(name), name)
    }
  }

  private func declarations(_ source: String) throws -> [String: [String]] {
    try DesignTokensSourceScanner.declarations(in: source, file: "DesignTokens+Example.swift")
  }

  func testScopesAndAccess() throws {
    let source = """
      enum Theme {
        enum Layout {
          private static let hidden = 0
          fileprivate
          static var local: Int { 0 }
          private(set) static var visible = 1
          static func helper() -> Int { 0 }
          enum Nested { static let inner = 0 }
          static let width = { 1 }()
          static
          let
          height: CGFloat =
            width
            + 1
        }
        enum Glass { static let blur = 1 }
      }
      private typealias Spacing = Theme.Space
      extension Theme.Layout {
        private typealias Length = CGFloat
        internal static let inset: CGFloat = Length(Spacing.step)
        static internal let margin = 2
        static private let access = Access.private
        static
        internal
        private(set) var padding = 3
        fileprivate typealias Unit = CGFloat; static var offset: CGFloat { Unit.zero }
      }
      private typealias Accent = Theme.Color
      extension Orbe
        .Theme
        .Color { static let accent = makeColor() }
      struct Container { enum Theme { enum Color { static let other = 1 } } }
      extension Other.Theme.Layout { static let other = 0 }
      private extension Theme.Layout { static let detail = 0 }
      """
    XCTAssertEqual(
      try declarations(source),
      [
        "Layout": ["visible", "width", "height", "inset", "margin", "padding", "offset"],
        "Color": ["accent"],
      ])
  }

  func testConformingScopes() throws {
    let source = """
      enum Theme: Tokens { enum Layout: Sendable { static let gap = 4 } }
      extension Theme.Layout: LayoutScale { static var inset: CGFloat { 8 } }
      extension Theme.Layout where T: Scale { static var step: CGFloat { 2 } }
      extension Other.Layout: LayoutScale { static let other = 1 }
      """
    XCTAssertEqual(try declarations(source), ["Layout": ["gap", "inset", "step"]])
    let conditional =
      "extension Theme.Layout: LayoutScale {\n#if DEBUG\nstatic let gap = 1\n#endif\n}"
    XCTAssertThrowsError(try declarations(conditional)) { error in
      XCTAssertTrue(String(describing: error).contains("DesignTokens+Example.swift:2:"))
    }
  }

  func testEscapedTypeNames() throws {
    let source = """
      enum `Theme` { enum `Layout` { static let gap = 4 } }
      extension Theme.`Layout` { static let inset = 8 }
      extension `Orbe`.`Theme`.`Space`: Scale { static let step = 2 }
      """
    XCTAssertEqual(try declarations(source), ["Layout": ["gap", "inset"], "Space": ["step"]])
    XCTAssertThrowsError(try declarations("#if DEBUG\nextension `Theme`.`Layout` {}\n#endif"))
  }

  func testMultipleBindings() throws {
    let source = """
      extension Theme.Layout {
        static let width: CGFloat = 1, height: CGFloat = 2
        static var first = make(1, 2), second = [1, 2],
          third = { let (x, y) = (1, 2); return x + y }()
        static let pair: (Int, Int) = (1, 2), value = pair.0
        static let map: Dictionary<String, Result<Int, Error>> = [:],
          point = Pair<Int, Int>.init(1, 2), last = 3
        static let minimum = width < height ? width : height, maximum = max(width, height)
        private static let hidden = 0, local = 1
        static var offset: CGFloat { max(width, height) }
      }
      """
    XCTAssertEqual(
      try declarations(source)["Layout"],
      [
        "width", "height", "first", "second", "third", "pair", "value", "map", "point", "last",
        "minimum", "maximum", "offset",
      ])
  }

  func testIfExpressionBindings() throws {
    let source = """
      extension Theme.Layout {
        static let inset = if let n = Int("8") { n } else { 0 }, gap = 4
        static let area = if homeGlowWidth > 0, homeGlowHeight > 0 { 1 } else { 0 }
        static let size = if small { 1 } else if let n = value, n > 0 { n } else { 2 }, step = 3
      }
      """
    XCTAssertEqual(try declarations(source), ["Layout": ["inset", "gap", "area", "size", "step"]])
  }

  func testComparisonAndGenericBindings() throws {
    let source = """
      extension Theme.Layout {
        static let inset = homeGlowWidth < 900 && (homeGlowHeight > 300 || homeGlowRise > 40) ? 8 : 12, gap = 4
        static let map = Dictionary<String, Array<CGFloat>>(), count = map.count
      }
      """
    XCTAssertEqual(try declarations(source), ["Layout": ["inset", "gap", "map", "count"]])
  }

  func testUnresolvedBindingBoundaries() {
    for binding in [
      "a = if let n = value { n }, b = 2", "a = if flag { 1 } else, b = 2",
      "a = (1], b = 2", "a = 1), b = 2", "a = call(1, b = 2", "a = , b = 2",
      "a = value., b = 2", "a = 1 b = 2", "a = value == , b = 2",
      "a: Dictionary<String, Array<Int> = [:], b = 2",
    ] {
      let source = "extension Theme.Layout {\n  static let \(binding)\n}"
      XCTAssertThrowsError(try declarations(source), binding) { error in
        XCTAssertTrue(String(describing: error).contains("DesignTokens+Example.swift:2:"), binding)
      }
    }
  }

  func testUnsupportedBindings() {
    for (pattern, line) in [("(x, y)", 2), ("value = 1,\n    (x, y)", 3), ("_", 2)] {
      let source = "extension Theme.Layout {\n  static let \(pattern) = (1, 2)\n}"
      XCTAssertThrowsError(try declarations(source), pattern) { error in
        XCTAssertTrue(String(describing: error).contains("DesignTokens+Example.swift:\(line):"))
      }
    }
  }

  func testEscapedIdentifiers() throws {
    let input = TestScratch.caseDir.appending(path: "DesignTokens+Example.swift")
    let output = TestScratch.caseDir.appending(path: "Catalog.swift")
    let source = "extension `Theme`.`Layout` { static let `default`: CGFloat = 8, `let` = 1 }"
    try source.write(to: input, atomically: true, encoding: .utf8)
    try DesignTokensSourceScanner.generate(inputs: [input], output: output)
    let code = try String(contentsOf: output, encoding: .utf8)
    for name in ["default", "let"] {
      XCTAssertTrue(code.contains("name: \"\(name)\""))
      XCTAssertTrue(code.contains("Theme.Layout.`\(name)`"))
    }

    let unfinished = "extension Theme.Space {\n  static let `default = 1\n}"
    XCTAssertThrowsError(try declarations(unfinished)) { error in
      XCTAssertTrue(String(describing: error).contains("DesignTokens+Example.swift:2:"))
    }
  }

  func testConditionalCompilation() throws {
    for directive in ["#if DEBUG", "#elseif DEBUG", "#else", "#endif"] {
      let source = "extension Theme.Layout {\n  \(directive)\n  static let inset = 1\n}"
      XCTAssertThrowsError(try declarations(source), directive) { error in
        let message = String(describing: error)
        XCTAssertTrue(message.contains("DesignTokens+Example.swift:2:"))
        XCTAssertTrue(message.contains("無条件の宣言のみ"))
      }
    }
    let source = """
      enum Theme {
        enum Space {
          #if DEBUG
          static let gap = 1
          #else
          static let gap = 2
          #endif
        }
      }
      """
    XCTAssertThrowsError(try declarations(source))
    XCTAssertThrowsError(try declarations("#if DEBUG\nextension Theme.Space {}\n#endif"))
    let unrelated = ###"""
      #if DEBUG
      struct Helper {}
      #endif
      extension Theme.Space { static let gap = measure(#"#if DEBUG, #endif"#) }
      """###
    XCTAssertEqual(try declarations(unrelated), ["Space": ["gap"]])
  }

  func testCombiningMarkAfterOpeningQuote() throws {
    let source = """
      extension Theme.Layout {
        private static let mark = "\u{0301}"
        static let gap = 4
      }
      """
    XCTAssertEqual(try declarations(source), ["Layout": ["gap"]])
  }

  func testCommentsStringsAndInterpolation() throws {
    let source = ###"""
      extension Theme.Space { // } static let extra = 0
        static /* } /* { */ static let extra */ let gap = 1
        static func helper() {
          let a = "\" } static var quoted { 0 }"
          let b = """
            } static let multiline = 0
            \("} static var nested = 0")
            """
          let c = #" " } static let raw = 0 "#
          let d = ##"""
            """ } static let multilineRaw = 0
            """##
        }
        static var step: CGFloat { gap * 2 }
      }
      """###
    XCTAssertEqual(try declarations(source), ["Space": ["gap", "step"]])
  }
}
