import AppKit
import OrbeEditorCore
import simd

@MainActor
final class EditingSite {
  enum Kind {
    case body
    case field(ZoneTextField)
  }

  unowned let surface: MetalTextSurface
  let kind: Kind
  let source: SiteText
  let serial: Int
  private(set) lazy var editor = SurfaceEditor(site: self)
  var inputContext: NSTextInputContext? {
    get {
      if let madeInputContext { return madeInputContext }
      guard let view = surface.place?.view else { return nil }
      let made = NSTextInputContext(client: view)
      madeInputContext = .some(made)
      return made
    }
    set { madeInputContext = .some(newValue) }
  }
  private var madeInputContext: NSTextInputContext??

  func placeDidChange() {
    madeInputContext = nil
  }
  var change: SiteChange?
  var zone: ObjectIdentifier?
  var frame = CGRect.zero
  let horizontal = FieldScroll()
  var revealSerial = 0
  var scrollX: Double { horizontal.x }
  var palette: FieldPalette?
  var isEditable = true
  private let fieldStops: LineStopsCache?
  private let fieldTab: (columns: Int, width: CGFloat)?

  init(surface: MetalTextSurface, body source: SiteText) {
    self.surface = surface
    kind = .body
    self.source = source
    serial = 0
    fieldStops = nil
    fieldTab = nil
  }

  init(surface: MetalTextSurface, field: ZoneTextField, serial: Int) {
    self.surface = surface
    kind = .field(field)
    source = field
    self.serial = serial
    fieldStops = LineStopsCache(font: field.style.font as CTFont)
    let columns = Indentation.fallback.unit
    fieldTab = (columns, CGFloat(columns) * Self.spaceWidth(field.style.font))
  }

  var isBody: Bool {
    if case .body = kind { return true }
    return false
  }

  var field: ZoneTextField? {
    if case .field(let field) = kind { return field }
    return nil
  }

  func transact(
    reveal: Reveal = .none, of range: NSRange? = nil, upstream: Bool = false,
    glide: ScrollGlide? = nil, scrollTo: SIMD2<Double>? = nil, remeasure: Bool = false,
    _ body: () -> Void = {}
  ) {
    surface.transact(scrollTo: scrollTo) {
      touch()
      if reveal != .none {
        surface.transaction?.reveal = reveal
        surface.transaction?.revealing = range
        surface.transaction?.revealingUpstream = upstream
        surface.transaction?.revealingRows = nil
        surface.transaction?.revealingZone = nil
        surface.transaction?.revealSite = self
        surface.transaction?.glide = glide
      }
      if remeasure { change?.remeasure = true }
      body()
    }
  }

  func touch() {
    guard change == nil else { return }
    change = SiteChange(editor)
    surface.transaction?.touched.append(self)
  }

  var currentContent: SurfaceContent? {
    guard isBody else { return source.content }
    return change?.content ?? surface.pending.content ?? surface.committedContent
  }

  var currentLineCount: Int {
    guard isBody else { return source.content?.text.lineCount ?? 1 }
    if let lineCount = change?.content?.text.lineCount { return lineCount }
    if let lineCount = surface.pending.content?.text.lineCount { return lineCount }
    return surface.committedLineCount
  }

  var textLength: Int? { currentContent?.text.length }

  var lineBreak: LineBreak { isBody ? surface.lineBreak : .lf }

  var lineStops: LineStopsCache { fieldStops ?? surface.lineStops }

  var tabColumns: Int { fieldTab?.columns ?? surface.indentation.unit }
  var tabWidth: CGFloat {
    fieldTab?.width ?? surface.config.tabWidth(columns: surface.indentation.unit)
  }

  func editingEnvironment() -> EditingEnvironment? {
    guard let text = currentContent?.text else { return nil }
    guard let field else {
      let config = surface.config
      let lines = Int(
        (Double(surface.size.height - surface.topInset) / Double(config.lineHeight)).rounded(.down))
      let rows = surface.rows
      return EditingEnvironment(
        text: text,
        geometry: ShapedLineGeometry(text: text, cache: lineStops, tabWidth: tabWidth, rows: rows),
        pageLines: max(1, lines - 2), rows: rows, indentation: surface.indentation,
        lineBreak: surface.lineBreak, killBuffer: KillBuffer.contents)
    }
    let rows = RowLayout(lineHeight: Double(field.style.lineHeight))
    return EditingEnvironment(
      text: text,
      geometry: ShapedLineGeometry(text: text, cache: lineStops, tabWidth: tabWidth, rows: rows),
      pageLines: 1, rows: rows, indentation: .fallback, lineBreak: .lf,
      killBuffer: KillBuffer.contents)
  }

  func deliver(_ batch: EditBatch) -> TextRope? {
    precondition(change != nil, "場の文の変化は取引の中でだけ渡す")
    guard let before = currentContent?.text else { return nil }
    let unwrapped = isBody ? surface.rows.shift(batch.edits, in: before) : nil
    if isBody { surface.trackCharacters(through: batch, in: before) }
    if let unwrapped { surface.noteEdited(unwrapped, linesBefore: before.lineCount) }
    source.apply(batch.edits)
    guard let content = source.content else { return nil }
    change?.content = content
    change?.edited = true
    guard isBody else { return content.text }
    surface.rows.updateInsertedCharacters { $0.fit(after: batch.edits, in: content.text) }
    if let unwrapped { surface.rewrapEdited(content, unwrapped) }
    change?.rowEdits += batch.edits.reversed().map {
      RowEdit($0, in: before, version: content.version)
    }
    return content.text
  }

  var sourceContent: SurfaceContent? { source.content }

  func markCursorsRestored() {
    change?.restoresCursors = true
  }

  func markBodyInteracted() {
    precondition(surface.transaction != nil, "本文操作の記録は取引の中だけで行う")
    if isBody { surface.transaction?.bodyInteracted = true }
  }

  func inputMethodCoordinatesDidChange() {
    inputContext?.invalidateCharacterCoordinates()
  }

  func caretMaterial(focused: Bool, blinks: Bool) -> CaretMaterial {
    let all = editor.state.cursors.all
    let selections = all.map(\.selection).filter { $0.length > 0 }.sorted {
      $0.location < $1.location
    }
    let collapsed = all.filter { $0.selection.length == 0 }.map(\.position).sorted()
    guard let composition = editor.composition else {
      return CaretMaterial(
        selections: selections, carets: all.map(\.position).sorted(),
        upstream: all.filter(\.upstream).map(\.position).sorted(), collapsed: collapsed,
        epoch: CACurrentMediaTime(), focused: focused, blinks: blinks)
    }
    let attention = composition.selection
    let offset = attention.location - composition.range.location
    let carets = all.indices.compactMap { index -> Int? in
      guard index < composition.marked.count, let marked = composition.marked[index] else {
        return all[index].position
      }
      return attention.length == 0 ? marked.location + offset : nil
    }
    return CaretMaterial(
      selections: selections, carets: carets.sorted(), collapsed: collapsed,
      epoch: CACurrentMediaTime(), focused: focused, blinks: blinks,
      marked: MarkedMaterial(
        ranges: composition.marked.compactMap { $0 }.sorted { $0.location < $1.location },
        appearance: composition.appearance))
  }

  private static func spaceWidth(_ font: NSFont) -> CGFloat {
    var space: UniChar = 0x20
    var glyph: CGGlyph = 0
    CTFontGetGlyphsForCharacters(font as CTFont, &space, &glyph, 1)
    var advance = CGSize.zero
    CTFontGetAdvancesForGlyphs(font as CTFont, .horizontal, &glyph, &advance, 1)
    return advance.width
  }
}

struct SiteChange {
  let cursors: CursorList
  let continuation: SearchQuestion?
  let composing: Bool
  var content: SurfaceContent?
  var rowEdits: [RowEdit] = []
  var edited = false
  var restoresCursors = false
  var remeasure = false

  @MainActor init(_ editor: SurfaceEditor) {
    cursors = editor.state.cursors
    continuation = editor.state.continuation
    composing = editor.isComposing
  }
}

@MainActor
final class DocumentText: SiteText {
  private unowned let surface: MetalTextSurface

  init(surface: MetalTextSurface) {
    self.surface = surface
  }

  func apply(_ edits: [TextEdit]) {
    surface.delegate?.surface(surface, didChange: edits)
  }

  var content: SurfaceContent? { surface.delegate?.surfaceContent(surface) }
}
