import AppKit
import OrbeEditorCore
import simd

/// 編集の場——面の中で編集を受ける文 1 つ。本文（文書）と、絵の差し込みの入力欄（`ZoneTextField`）が場になる。場は
/// 編集係（カーソル・undo・変換）・文の出どころ（`SiteText`）・入力の文脈を持ち、面の 1 つの取引・1 つのコマに乗る。
/// 面は view・材料の箱・出す口・スクロールの物理を 1 つずつ持つ単位で、場はその中で打つ単位——編集係・
/// IME・コマンド・ペーストボード・マウスの選択は、面でなく場の口（取引・編集の環境・文への受け渡し・幾何・見せ方）に
/// 依存する。
///
/// 入力欄の場は、絵の差し込みの中の矩形に 1 行ずつ字を置き（折り返さない）、縦にはスクロールしない——縦に見せるのは
/// 面の縦の位置で、長い行は場の横の送り（`scrollX`。描画スレッドがキャレットの行を組んで寄せる）でキャレットに
/// 追従する。
@MainActor
final class EditingSite {
  enum Kind {
    case body
    case field(ZoneTextField)
  }

  unowned let surface: MetalTextSurface
  let kind: Kind
  let source: SiteText
  /// 材料の箱で入力欄の場を引く通し番号（本文は 0）。
  let serial: Int
  private(set) lazy var editor = SurfaceEditor(site: self)
  /// 入力の文脈（場ごとに 1 つ——macOS の入力ソースの書類ごとの切り替えが場ごとに効く）。置き場の view は主の場の文脈を
  /// 返す。受け手は面が載っている置き場の view で、面が置き場を替えると作り直す（→ `placeDidChange`）。載っていない面は
  /// 文脈を持たない（nil）。テストは偽の IME に差し替える。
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

  /// 面が載る置き場を替えた。入力の文脈を、次に要るときに新しい置き場の view で作り直す。
  func placeDidChange() {
    madeInputContext = nil
  }
  /// 進行中の取引での、この場の取引の前の状態と差分（取引の外では nil）。
  var change: SiteChange?
  /// 入力欄の場を描いている絵の差し込みと、その中の文を打つ矩形（入力欄の場だけ。どの絵の差し込みにも無ければ nil）。
  var zone: ObjectIdentifier?
  var frame = CGRect.zero
  /// 横の送り（入力欄の場だけ。描画スレッドが寄せる）と、頼んだ横の「見えるところまで」の通し番号。
  let horizontal = FieldScroll()
  var revealSerial = 0
  var scrollX: Double { horizontal.x }
  /// 入力欄の場の外観で解いた色（外観が変われば解き直す）。
  var palette: FieldPalette?
  /// 文を編集できるか（本文の場だけが読むだけになれる——入力欄の場はいつも編集できる）。読むだけの場では、文を変える
  /// コマンドと IME は編集係の入口で、undo / redo は並びの view の入口で止め、文の丸ごとの置き換えは undo に載せない。
  var isEditable = true
  private let fieldStops: LineStopsCache?
  /// 入力欄の場のタブの桁と刻み（既定の字下げの桁 × 入力欄の字体の空白）。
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

  // MARK: - 取引と文

  /// 取引の中で `body` を行う（→ `MetalTextSurface.transact`）。`reveal` は取引の後の見せ方（`range` は見せる区間、nil なら
  /// 主のキャレット。`upstream` は空の区間の付き。`glide` は見せ方の位置へなめらかに送る動き。後から頼んだものが勝つ）、
  /// `remeasure` は最も長い行の測り直し（本文の場）。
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

  /// 取引の中でこの場に触れる（初めてなら取引の前の状態を控え、確定の対象にする）。本文の場は取引を開くときに控える。
  func touch() {
    guard change == nil else { return }
    change = SiteChange(editor)
    surface.transaction?.touched.append(self)
  }

  /// 今の写し。本文の場は、取引が引いた最新の写し、無ければまだ出していない写し、無ければ出した写し。入力欄の場は入力欄の
  /// 今の文。
  var currentContent: SurfaceContent? {
    guard isBody else { return source.content }
    return change?.content ?? surface.pending.content ?? surface.committedContent
  }

  /// 今の写しの行の数（写しが無ければ 1）。本文の場は、取引と出す前の状態が写しを持たなければ、写しを写さずに出した
  /// 写しの行の数を返す。
  var currentLineCount: Int {
    guard isBody else { return source.content?.text.lineCount ?? 1 }
    if let lineCount = change?.content?.text.lineCount { return lineCount }
    if let lineCount = surface.pending.content?.text.lineCount { return lineCount }
    return surface.committedLineCount
  }

  var textLength: Int? { currentContent?.text.length }

  /// 改行の作法（本文の場は文書の作法、入力欄は LF）。
  var lineBreak: LineBreak { isBody ? surface.lineBreak : .lf }

  /// 行の横位置を覚える入れ物。
  var lineStops: LineStopsCache { fieldStops ?? surface.lineStops }

  /// タブの桁と刻み（pt）。入力欄の場の値は、描画スレッドも材料で受けて同じ値で組む。
  var tabColumns: Int { fieldTab?.columns ?? surface.indentation.unit }
  var tabWidth: CGFloat {
    fieldTab?.width ?? surface.config.tabWidth(columns: surface.indentation.unit)
  }

  /// 編集の規則が読む環境。入力欄はページ送りが 1 行で、縦の並びに差し込みは無い。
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

  /// 編集の束を 1 回で文の出どころへ渡し、戻ったら写しを引く（取引の中だけ）。束を当てた後の文を返す（結ばれていなければ
  /// nil）。本文の場の編集だけが、縦の並びの差し込みの境と、行の中へ差し込む字と、字の範囲をずらす——渡す前にずらすので、
  /// 編集の知らせの中で載せる側が編集後の行で置き直した並びと範囲は、そのまま残る。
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
    // 束は後ろから当たる。後ろの編集は前の行を動かさないので、どの編集の行も束の前の文で数えられる。
    change?.rowEdits += batch.edits.reversed().map {
      RowEdit($0, in: before, version: content.version)
    }
    return content.text
  }

  /// 文の出どころの今の写し（編集の知らせの中なら、渡した編集の後）。
  var sourceContent: SurfaceContent? { source.content }

  /// 取引の中で、カーソルの列を ⌘U で戻した（カーソルの履歴に積まない）。
  func markCursorsRestored() {
    change?.restoresCursors = true
  }

  /// 本文の場への利用者操作を記録する（取引の中）。
  func markBodyInteracted() {
    precondition(surface.transaction != nil, "本文操作の記録は取引の中だけで行う")
    if isBody { surface.transaction?.bodyInteracted = true }
  }

  /// 変換の文字の座標が変わった（候補窓を追従させる）。
  func inputMethodCoordinatesDidChange() {
    inputContext?.invalidateCharacterCoordinates()
  }

  /// 選択の地・キャレット・変換中の文字（`focused` はこの場が主で面に焦点があるか）。変換中は、変換に入った各カーソルの
  /// キャレットが IME の注目位置（主の注目位置と同じ相対位置。文節を選んでいる間は無し）。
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

/// 進行中の取引での、場 1 つの取引の前の状態と差分。
struct SiteChange {
  /// 取引の前のカーソルの列と ⌘D の続きと、変換中だったか。
  let cursors: CursorList
  let continuation: SearchQuestion?
  let composing: Bool
  /// 取引の中で引いた写し（引かなければ nil）。
  var content: SurfaceContent?
  /// 取引の中で渡した編集で、組版の変わった行（当てた順。本文の場だけ）。
  var rowEdits: [RowEdit] = []
  /// 文を変えたか。
  var edited = false
  /// カーソルの列を ⌘U で戻した。
  var restoresCursors = false
  /// 最も長い行を測り直す（本文の丸ごと置き換え）。
  var remeasure = false

  @MainActor init(_ editor: SurfaceEditor) {
    cursors = editor.state.cursors
    continuation = editor.state.continuation
    composing = editor.isComposing
  }
}

/// 本文の場の文の出どころ——面の delegate（文書）を場の口に包む。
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
