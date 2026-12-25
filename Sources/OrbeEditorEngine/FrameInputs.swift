import AppKit
import CoreText
import OrbeEditorCore
import os

struct SurfaceConfig: @unchecked Sendable {
  struct Decorations: Sendable {
    var whitespaceDiameter: CGFloat
    var linkUnderlineThickness: CGFloat
    var linkUnderlineOffset: CGFloat
    var strikethroughThickness: CGFloat
  }

  struct Marks: Sendable {
    var gutterWidth: CGFloat
    var barWidth: CGFloat
    var barInset: CGFloat
    var barRadius: CGFloat
    var triangleSize: CGFloat
  }

  let font: CTFont
  let gutterFont: CTFont
  let lineHeight: CGFloat
  let topInset: CGFloat
  let caretSize: CGSize
  let gutterWidth: CGFloat
  let gutterTrailingInset: CGFloat
  let marks: Marks
  let decorations: Decorations
  let overview: Overview
  let omittedLabel: @Sendable (Int) -> String
  let cell: CGFloat
  let ascent: CGFloat
  let descent: CGFloat
  let gutterAscent: CGFloat
  let gutterDescent: CGFloat
  let digitGlyphs: [CGGlyph]
  let digitAdvances: [CGFloat]

  init(style: TextSurfaceStyle, omittedLabel: @escaping @Sendable (Int) -> String) {
    font = style.font as CTFont
    gutterFont = style.gutterFont as CTFont
    lineHeight = style.lineHeight
    topInset = style.topInset
    caretSize = style.caretSize
    gutterWidth = style.gutterWidth
    gutterTrailingInset = style.gutterTrailingInset
    marks = Marks(
      gutterWidth: style.marks.gutterWidth, barWidth: style.marks.barWidth,
      barInset: style.marks.barInset, barRadius: style.marks.barRadius,
      triangleSize: style.marks.triangleSize)
    decorations = Decorations(
      whitespaceDiameter: style.decorations.whitespaceDiameter,
      linkUnderlineThickness: style.decorations.linkUnderlineThickness,
      linkUnderlineOffset: style.decorations.linkUnderlineOffset,
      strikethroughThickness: style.decorations.strikethroughThickness)
    overview = Overview(style.overview)
    self.omittedLabel = omittedLabel
    cell = Self.advances(of: [0x20], in: font).advances[0]
    ascent = CTFontGetAscent(font)
    descent = CTFontGetDescent(font)
    gutterAscent = CTFontGetAscent(gutterFont)
    gutterDescent = CTFontGetDescent(gutterFont)
    (digitGlyphs, digitAdvances) = Self.advances(of: Array("0123456789".utf16), in: gutterFont)
  }

  private static func advances(of characters: [UniChar], in font: CTFont) -> (
    glyphs: [CGGlyph], advances: [CGFloat]
  ) {
    var characters = characters
    var glyphs = [CGGlyph](repeating: 0, count: characters.count)
    CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count)
    var sizes = [CGSize](repeating: .zero, count: glyphs.count)
    CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &sizes, glyphs.count)
    return (glyphs, sizes.map(\.width))
  }

  func numberWidth(_ number: Int) -> CGFloat {
    var n = number
    var width: CGFloat = 0
    repeat {
      width += digitAdvances[n % 10]
      n /= 10
    } while n > 0
    return width
  }

  func tabWidth(columns: Int) -> CGFloat { CGFloat(columns) * cell }

  var baseline: CGFloat { (lineHeight - (ascent + descent)) / 2 + ascent }
}

struct RowEdit: Equatable, Sendable {
  var rows: Range<Int>
  var inserted: Int
  var version: Int
  var rolesOnly = false
  var text: TextChange?

  struct TextChange: Equatable, Sendable {
    var range: NSRange
    var replacementLength: Int
  }

  static func all(version: Int) -> RowEdit {
    RowEdit(rows: 0..<Int.max, inserted: 0, version: version)
  }

  init(rows: Range<Int>, inserted: Int, version: Int, rolesOnly: Bool = false) {
    self.rows = rows
    self.inserted = inserted
    self.version = version
    self.rolesOnly = rolesOnly
  }

  init(_ edit: TextEdit, in text: TextRope, version: Int) {
    let first = text.row(containing: edit.range.location)
    let last = text.row(containing: NSMaxRange(edit.range))
    rows = first..<last + 1
    inserted = edit.replacement.reduce(1) { $1 == 0x0A ? $0 + 1 : $0 }
    self.version = version
    self.text = TextChange(range: edit.range, replacementLength: edit.replacementLength)
  }
}

struct CaretMaterial: Equatable, Sendable {
  var selections: [NSRange] = []
  var carets: [Int] = []
  var upstream: [Int] = []
  var collapsed: [Int] = []
  var epoch: Double = 0
  var focused = false
  var blinks = true
  var marked: MarkedMaterial?

  static let blinkInterval = 0.5

  var showsCaret: Bool { focused && !carets.isEmpty }

  func caretVisible(at t: Double) -> Bool {
    showsCaret
      && (!blinks || Int((max(0, t - epoch) / Self.blinkInterval).rounded(.down)) % 2 == 0)
  }

  func nextBlink(after t: Double) -> Double? {
    guard showsCaret, blinks else { return nil }
    let phase = (max(0, t - epoch) / Self.blinkInterval).rounded(.down) + 1
    return epoch + phase * Self.blinkInterval
  }
}

struct FieldMaterial: @unchecked Sendable {
  var content: SurfaceContent
  var caret: CaretMaterial
  let scroll: FieldScroll
  var reveal: HorizontalReveal?
  var font: CTFont
  var lineHeight: CGFloat
  var baseline: CGFloat
  var tabColumns: Int
  var tabWidth: CGFloat
  var palette: FieldPalette
}

final class FieldScroll: Sendable {
  private let state = OSAllocatedUnfairLock(initialState: (x: 0.0, serial: 0))

  var x: Double { state.withLock { $0.x } }

  func reveal(serial: Int, caret: ClosedRange<Double>, width: Double) -> Bool {
    state.withLock { s in
      guard serial > s.serial else { return false }
      s.serial = serial
      let before = s.x
      if caret.lowerBound < s.x {
        s.x = caret.lowerBound
      } else if caret.upperBound > s.x + width {
        s.x = max(0, caret.upperBound - width)
      }
      return s.x != before
    }
  }

  func clamp(to limit: Double) -> Bool {
    state.withLock { s in
      guard s.x > max(0, limit) else { return false }
      s.x = max(0, limit)
      return true
    }
  }
}

struct FieldPalette: Equatable, Sendable {
  var text: InkColor
  var caret: FrameColor
  var selection: FrameColor
  var inactiveSelection: FrameColor
}

struct HorizontalReveal: Equatable, Sendable {
  var range: NSRange
  var upstream = false
  var serial: Int
}

struct MarkedMaterial: Equatable, Sendable {
  var ranges: [NSRange]
  var appearance: MarkedAppearance
}

struct FrameMaterial: Sendable {
  var content: SurfaceContent?
  var rowEdits: [RowEdit] = []
  var keystrokes: [Double] = []
  var marks = LineMarks.empty
  var rows = RowLayout(lineHeight: 1)
  var rowSourceContents: [SurfaceContent] = []
  var characters = SurfaceCharacters()
  var arrangement = SurfaceArrangement()
  var zones: [ObjectIdentifier: ZoneMaterial] = [:]
  var fields: [Int: FieldMaterial] = [:]
  var zoneSelection: ZoneSelectionMaterial?
  var leadingMark: LeadingMarkMaterial?
  var foldBandIcons: FoldBandIcons?
  var foldHover: Int?
  var rowBandIcons: [ZonePixels?] = []
  var gutterButtonIcons: [ActionGutterButtonIcons] = []
  var gutterButtonHover: Int?
  var numberSelectHover: LeadingMarkRow?
  var numberSelectDrag: NumberSelectDragMaterial?
  var caret = CaretMaterial()
  var reveal: HorizontalReveal?
  var drop: Int?
  var highlights = Highlights()
  var overview = OverviewInput()
  var linkPointer: CGPoint?
  var palette: FramePalette?
  var tabColumns = Indentation.fallback.unit
  var size = CGSize.zero
  var scale: CGFloat = 2
  var space = FrameMaterial.defaultSpace
  var revision = 0

  static let defaultSpace = CGColorSpace(name: CGColorSpace.sRGB)!

  var primaryCaret: CaretMaterial {
    guard !caret.focused else { return caret }
    return fields.values.first { $0.caret.focused }?.caret ?? caret
  }

  mutating func note(_ edit: RowEdit) {
    rowEdits = rowEdits.count < 64 ? rowEdits + [edit] : [.all(version: edit.version)]
  }
}

final class MaterialBox: Sendable {
  private let state = OSAllocatedUnfairLock(initialState: FrameMaterial())

  var revision: Int { state.withLock { $0.revision } }

  @discardableResult
  func update(_ body: @Sendable (inout FrameMaterial) -> Void) -> Int {
    let (revision, before) = state.withLock { material in
      let before = Copies(content: material.content, rowSourceContents: material.rowSourceContents)
      body(&material)
      material.revision += 1
      return (material.revision, before)
    }
    let parcel = OSAllocatedUnfairLock<Copies?>(initialState: consume before)
    DispatchQueue.global(qos: .utility).async { parcel.withLock { $0 = nil } }
    return revision
  }

  private struct Copies: Sendable {
    let content: SurfaceContent?
    let rowSourceContents: [SurfaceContent]
  }

  func read() -> FrameMaterial { state.withLock { $0 } }

  func read<T>(_ body: (FrameMaterial) -> T) -> T { state.withLockUnchecked { body($0) } }

  func take() -> FrameMaterial {
    state.withLock {
      let material = $0
      $0.rowEdits.removeAll()
      $0.keystrokes.removeAll()
      return material
    }
  }

  func clear() -> FrameMaterial {
    state.withLock {
      let old = $0
      $0 = FrameMaterial()
      return old
    }
  }
}
