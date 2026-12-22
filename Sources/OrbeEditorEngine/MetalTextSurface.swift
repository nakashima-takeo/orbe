import Accessibility
import AppKit
import OrbeEditorCore
import QuartzCore
import simd

/// `TextSurface` の Metal 実装（main 側）。本文を持たず、文書の写し（本文・役割・版）を契約の口（`surfaceContent`）で
/// 引いて描く側。面は面の並びの置き場（→ `SurfacePlace`）に載っている間だけ描かれ、view・スクロールの箱・出す 1 か所は
/// 置き場が持つ。main がするのは「写し・選択・見え方を出す前の状態に積み、出す 1 か所（`flush`）で描く材料の箱に置く」
/// だけで、組版も描画も描画スレッドが行う。写しは自分の欄に持たず、要るとき
/// （`viewport` の計算・編集の規則・行の印の行への写像）は出す前の状態か箱から読む。
///
/// 編集は面の編集の場（`EditingSite`）の編集係（`SurfaceEditor`）が持ち、1 回の操作を 1 つの取引にする（→ `transact`）。
/// IME の変換も同じ道で文書に入る。契約の選択・キャレット・undo の区切り・丸ごとの置き換えは、本文の場を指す。
/// アクセシビリティは持たない。
@MainActor
final class MetalTextSurface: TextSurface {
  let id: Int
  let config: SurfaceConfig
  let material = MaterialBox()
  /// 並びの左右の面の区画の相手と、自分が先に結んだ面か（→ `pairInStack`）。
  weak var partner: MetalTextSurface?
  var leadsPair = false
  /// 閉じた（→ `close`）。閉じた面の取引は確定しない。
  var isClosed = false
  /// 最後に描いたミニマップの配置（描画スレッドが書く）。
  let placementBox = MinimapPlacementBox()
  let style: TextSurfaceStyle
  /// 本文の場（文書）。
  private(set) lazy var bodySite = EditingSite(surface: self, body: DocumentText(surface: self))
  let lineStops: LineStopsCache

  /// 載っている面の並び（載っていなければ nil）と、並びに載っている間に出した面の範囲の値（並びのスクロールの箱は面ごとの
  /// 範囲を持たない）。並びを弱く持つので、並びが手放されると、面は載っていない面になる。
  weak var stack: MetalSurfaceStack?
  var stackedLimits: LimitsUpdate?
  /// 載っている並びの置き場。
  var place: SurfacePlace? { stack?.place }
  /// 配色と絵を解いた外観（→ `appearanceDidChange`。並びに載せるとき、行き先の外観と違えば解き直す）。
  var resolvedAppearance: NSAppearance.Name?
  /// 色を解く外観——載っている置き場の外観（載っていなければアプリの外観）。
  var appearance: NSAppearance { place?.appearance ?? SurfacePlace.applicationAppearance }
  /// 上端の帯の高さ（→ `PlacingArrangement`）。
  var topInset: CGFloat { arrangement.placing.inset }
  weak var delegate: TextSurfaceDelegate? {
    didSet { pullContent() }
  }
  weak var host: TextSurfaceHost?
  var viewport = TextViewport.empty
  /// 見えている範囲の行の区間の配列と、それを出した見えている範囲（→ `measureViewport`）。
  var viewportLineRuns: (key: ViewportLineRunsKey, lines: [ClosedRange<Int>])?
  /// 面の大きさ（pt）・倍率・描く色空間。
  var size = CGSize.zero
  private(set) var scale: CGFloat = 2
  private(set) var space = FrameMaterial.defaultSpace
  private(set) var indentation = Indentation.fallback
  private(set) var lineBreak = LineBreak.lf
  /// 面に焦点がある（置き場の view が first responder で、窓が key）。
  private(set) var focused = false
  private(set) var linkPointer: CGPoint?
  /// キャレットを点滅させるか（→ `setCaretBlinks`）。
  private(set) var caretBlinks = CaretBlinking.systemPreference
  /// 進行中の取引（→ `transact`）。
  var transaction: Transaction?
  /// 出す前の状態（→ `flush`）。
  var pending = Pending()
  /// 出した写し——main が最後に材料へ書いた本文（→ `takePending`）。材料の本文を書くのは main だけなので、材料の箱の鍵を
  /// 取らずに読める。
  private(set) var committedContent: SurfaceContent?
  /// 出した写しの行の数（出した写しが無ければ 1）。写しを写さずに引く。
  private(set) var committedLineCount = 1
  /// 押された強調の地（同じ列の押し直しを書かない）。
  private var highlights = Highlights()
  /// 縦の並び（main の最新。取引の中で置き・ずらし・測り直し、出すときに材料へ書く）と、材料への書き込みに積んだ並びの版
  /// （まだ積んでいなければ nil）。
  var rows: RowLayout
  var writtenRows: Int?
  /// 本文の字体の ASCII の字の幅（折り返しの寸法）。
  private(set) lazy var asciiWidths = GlyphFonts.asciiWidths(config.font)
  /// 差し込んだ行の出どころの弱参照配列と、行の頭の印の知らせの受け手と、畳みの知らせの受け手と、出どころごとの写し・
  /// 折り返しメモ（→ `InsertedSource`。どれも並びと一緒に置く）。
  var rowSources: [WeakRowSource] = []
  weak var leadingMarkTarget: (any SurfaceLeadingMarkTarget)?
  weak var foldTarget: (any SurfaceFoldTarget)?
  weak var actionGutterTarget: (any SurfaceActionGutterTarget)?
  weak var numberSelectTarget: (any SurfaceNumberSelectTarget)?
  var inserted: [InsertedSource] = []
  /// ポインタの下の、印を出せる行と、引いている範囲と、表示の構成の印の絵を描いた材料。
  var leadingMarkHover: LeadingMarkSpot?
  var leadingMarkDrag: LeadingMarkDrag?
  /// 印を押してから離すまで（引く操作を知らせずに終えた後も、離すまでは絵を出さない）。
  var leadingMarkHeld = false
  var leadingMarkLook: ZoneMaterial?
  /// 操作ガターのボタンホバーとアイコン画素。
  var gutterButtonHover: Int?
  var gutterButtonIcons: [ActionGutterButtonIcons] = []
  /// 変更行の番号列ホバー・ドラッグ状態。
  var numberSelectHover: NumberSelectSpot?
  var numberSelectDrag: NumberSelectDrag?
  var numberSelectHeld = false
  /// ポインタの下の帯の畳みと、表示の構成の帯のアイコンを描いた材料。
  var foldBandHover: Int?
  var foldBandIcons: FoldBandIcons?
  /// 行の境の飾り帯のアイコン画素。
  var rowBandIcons: [ZonePixels?] = []
  /// 表示の構成と、そのうち配置と描き方に効くもの。
  var presentation = SurfacePresentation.code
  var arrangement = SurfaceArrangement()
  /// 置いている絵の差し込み（同一性で引く）と、絵を材料に写す係。
  var zones: [ObjectIdentifier: ZoneEntry] = [:]
  let painter = ZonePainter()
  /// 入力欄の場（入力欄の id で引く）と、場に振る通し番号。
  var fields: [AnyHashable: EditingSite] = [:]
  /// 取引の中で、どの絵の差し込みも描いていない場になりえた入力欄（取引の終わりに、どの絵の差し込みも描いていなければ閉じる）。
  var unplacedFields: Set<AnyHashable> = []
  var nextFieldSerial = 0
  /// 主（→ `Primary`）と、絵の差し込みの文が主の間の、その文の選択。
  var primary = Primary.body
  var zoneSelection: ZoneTextSelection?
  /// ポインタの下の押せる場所。
  var hoveredButton: HoveredButton?
  /// 絵の差し込みの当たりか表示の構成が変わるたびに進む版と、最後に確定したときのポインタの下の当たりを決める面の形
  /// （→ `PointerLayout`）。
  var pointerTargets = 0
  var pointerLayout: PointerLayout?
  /// 取引の中で、絵の高さが並びの高さと違う絵の差し込みを写した（取引の終わりに並びを組み直す）。
  var zoneHeightsChanged = false
  /// 取引の中で、絵の差し込みを置いたか外したか、写した絵の高さが変わった（取引の終わりに、相手の面の
  /// 空きを揃える）。
  var zonesResized = false
  /// 取引の中で、写した材料の画像が前から変わったか、画像を持つ材料を外した（取引の終わりに、どの絵の差し込みも指さない
  /// 画像の覚えを手放す）。
  var zoneImagesChanged = false
  /// 絵の差し込みの幅を合わせた、本文の区画の幅と面の幅（取引の終わりに、どちらかが変わったときだけ、その幅の絵を問い直す）。
  var settledZoneWidth: CGFloat?
  /// 描画スレッドへ頼んだ横の「見えるところまで」の通し番号。
  var revealSerial = 0
  /// 前回の `refreshViewport` で見た、見せている位置（端を越えて見せている分を含む）。変換中かどうかに依らず
  /// 更新し、動いたら変換中の IME へ知らせる（→ `inputMethodScrollDidChange`）。
  var inputMethodPosition = SIMD2<Double>(0, 0)

  init(style: TextSurfaceStyle, omittedLabel: @escaping @Sendable (Int) -> String) {
    id = RenderIDs.next()
    self.style = style
    config = SurfaceConfig(style: style, omittedLabel: omittedLabel)
    rows = RowLayout(lineHeight: Double(style.lineHeight))
    lineStops = LineStopsCache(font: config.font)
    let id = id
    let material = material
    let placement = placementBox
    let config = config
    RenderThread.shared.perform { renderer in
      renderer.attach(
        id: id, boxes: SurfaceBoxes(material: material, placement: placement), config: config)
    }
    appearanceDidChange()
  }

  isolated deinit {
    // 切り離しを描画スレッドへ頼む前に出した写しを手放す（写しの最後の持ち主を、描画スレッドが手放す材料の箱にする）。
    committedContent = nil
    let id = id
    RenderThread.shared.perform { $0.detach(id) }
    partner?.partnerDidClose()
  }

  // MARK: - 選択と編集（契約）

  /// 本文の場の編集係。
  var editor: SurfaceEditor { bodySite.editor }

  var selectedRange: NSRange {
    get { editor.state.cursors.primary.selection }
    set {
      transact {
        setPrimary(.body)
        editor.setSelection(newValue)
      }
    }
  }

  var caretLocation: Int { editor.state.cursors.primary.position }

  /// 本文の場を編集できるか。読むだけにするときは、本文の変換を確定し、AppKit に入力の文脈を取り直させる（読むだけの本文は
  /// 文脈を返さない）。
  var isEditable: Bool {
    get { bodySite.isEditable }
    set {
      guard newValue != bodySite.isEditable else { return }
      transact {
        bodySite.editor.finishComposition(.commit)
        bodySite.isEditable = newValue
        place?.syncInputContext()
      }
    }
  }

  var cursorSelections: [NSRange] { editor.state.cursors.selections }

  var searchContinuation: SearchQuestion? { editor.state.continuation }

  func markUndoBoundary() {
    editor.markBoundary()
  }

  func commitMarkedText() {
    primarySite?.editor.finishComposition(.commit)
  }

  /// 本文の丸ごとの置き換え（外部変更の差し替え）。通常の編集と同じく undo に載る（読むだけの面では載せず、それまでの
  /// 取り消しも捨てる）。この面から始めた本文のドラッグの途中なら、運んでいる範囲は古い本文の位置なので手放し、以後は
  /// コピーとして落とす（元の字は消さない）。
  func replaceAll(with text: String) {
    if let view = place?.viewIfLoaded, view.draggedText?.surface === self { view.draggedText = nil }
    editor.replaceAll(with: text)
  }

  /// 強調の地を材料に置く（同じ区間の列を押し直されても書かない）。
  func setHighlights(_ ranges: [NSRange], for kind: TextHighlightKind) {
    guard highlights[kind] != ranges else { return }
    highlights[kind] = ranges
    write { $0.highlights[kind] = ranges }
  }

  func setIndentation(_ indentation: Indentation) {
    self.indentation = indentation
    write { $0.tabColumns = indentation.unit }
  }

  func setLineBreak(_ lineBreak: LineBreak) {
    self.lineBreak = lineBreak
  }

  // MARK: - 写しと材料

  /// 出す前の状態を引き取って空にし、引き取った写しを出した写しとして覚える（引き取った書き込みは、呼び手の出す 1 か所が
  /// 材料へ書く）。出した写しを材料より先に置き換えるので、書き換える前の写しの最後の持ち主は材料の箱のまま（→ `MaterialBox.update`）。
  func takePending() -> Pending {
    let out = pending
    pending = Pending()
    if let content = out.content {
      committedContent = content
      committedLineCount = content.text.lineCount
    }
    return out
  }

  /// 文書の写しを引いて箱に置く（結ばれたとき・役割が変わったとき・行の印を受けたとき）。取引の中なら、その取引の終わりに
  /// まとめて置く。
  private func pullContent(marks: LineMarks? = nil) {
    guard let delegate else { return }
    transact {
      bodySite.change?.content = delegate.surfaceContent(self)
      if let marks { transaction?.marks = marks }
    }
  }

  /// 役割が変わった。写しを引き、変わった区間をその写しの行へ写して、本文の編集と同じ列に「色だけ変わった行」として積む。
  func rolesDidChange(_ ranges: IndexSet) {
    guard let delegate else { return }
    transact {
      let content = delegate.surfaceContent(self)
      bodySite.change?.content = content
      let text = content.text
      bodySite.change?.rowEdits += ranges.rangeView.map { range in
        let rows = text.rows(of: NSRange(range))
        return RowEdit(
          rows: rows.lowerBound..<rows.upperBound + 1, inserted: rows.count,
          version: content.version, rolesOnly: true)
      }
    }
  }

  /// 印は、文書が押した時点の写しの行で書かれている。その写しを引き、同じ書き込みで箱に置く。
  func setLineMarks(_ marks: LineMarks) {
    pullContent(marks: marks)
  }

  /// 色付きで写す HTML の見え方（今の外観で sRGB に解いた色。HTML の色は sRGB）。
  func htmlStyle() -> HTMLCopy.Style {
    let appearance = appearance
    let hex = { (color: NSColor) -> String in
      let packed = FrameColor(color, appearance: appearance, space: FrameMaterial.defaultSpace)
        .packed
      return String(
        format: "#%02x%02x%02x", packed & 0xFF, (packed >> 8) & 0xFF, (packed >> 16) & 0xFF)
    }
    // システムの等幅（名前が「.」で始まる内部の名前）は、貼る先の WebKit が解く `ui-monospace` で書く。
    let family = CTFontCopyFamilyName(config.font) as String
    return HTMLCopy.Style(
      text: hex(style.textColor), background: hex(style.backgroundColor),
      roles: style.roleColors.mapValues(hex),
      fontFamily: family.hasPrefix(".") ? "ui-monospace, monospace" : "'\(family)', monospace",
      fontSize: CTFontGetSize(config.font), lineHeight: config.lineHeight)
  }

  /// 本文の色（ドラッグの像）。
  var textColor: NSColor { style.textColor }

  /// 外観・色空間・倍率で色を解き直して置く。
  func appearanceDidChange() {
    let appearance = appearance
    resolvedAppearance = appearance.name
    let palette = FramePalette(
      style: style, presentation: presentation, appearance: appearance,
      space: space, scale: scale)
    write { $0.palette = palette }
    zonesAppearanceDidChange()
    if presentation.foldBand?.label != nil || foldBandIcons != nil { paintFoldBand() }
    if presentation.rowBands.contains(where: { $0.leading?.icon != nil }) || !rowBandIcons.isEmpty {
      paintRowBands()
    }
    if presentation.actionGutter != nil || !gutterButtonIcons.isEmpty {
      paintActionGutter()
    }
    if presentation.leadingMark != nil {
      transact {
        paintLeadingMark()
        publishLeadingMark()
      }
    }
  }

  /// 置き場が渡す面の大きさ・倍率・描く色空間が変わった。
  func viewStateDidChange(
    size: CGSize, scale: CGFloat, space: CGColorSpace = FrameMaterial.defaultSpace
  ) {
    transact {
      self.size = size
      write {
        $0.size = size
        $0.scale = scale
        $0.space = space
      }
      if scale != self.scale || space != self.space {
        self.scale = scale
        self.space = space
        appearanceDidChange()
      }
    }
  }

  // MARK: - 焦点と撮影

  /// ⌘ を押している間の、本文の上のポインタの位置（押していない・本文の外・面に焦点が無いなら nil）。取引に書くだけで、
  /// 出すきっかけは呼び手が決める（出来事の入口は処理の終わり、Orbe から始まる呼び出しは runloop の 1 周の終わり）。
  func setLinkPointer(_ point: CGPoint?) {
    guard point != linkPointer else { return }
    linkPointer = point
    write { $0.linkPointer = point }
  }

  /// 焦点（first responder で、窓が key）が変わりうる。変われば点滅を表示からやり直し、選択の地の色を替える。
  func updateFocus(_ focused: Bool) {
    guard focused != self.focused else { return }
    transact {
      self.focused = focused
      if !focused { setLinkPointer(nil) }
      zoneSelectionFocusDidChange()
    }
  }

  /// キャレットを点滅させるか（アクセシビリティの「点滅しない挿入ポイント」の設定が変わった）。点滅しなければ、止まって
  /// いる間の描画スレッドの起床は 0。
  func setCaretBlinks(_ blinks: Bool) {
    guard blinks != caretBlinks else { return }
    transact {
      caretBlinks = blinks
      for site in fields.values { site.touch() }
    }
  }

  func focusDidChange(_ focused: Bool) {
    delegate?.surface(self, focusDidChange: focused)
  }

  /// 載っている置き場の今の位置の 1 コマを画面外に描いた絵（→ `SurfacePlace.snapshot`。載っていなければ nil）。
  func snapshot() -> CGImage? {
    place?.snapshot()
  }
}

/// 差し込んだ行の出どころを弱く保持する枠（diff 終了後に古い版を握り続けない）。
@MainActor
struct WeakRowSource {
  weak var value: (any SurfaceRowSource)?
}

/// アクセシビリティの「点滅しない挿入ポイント」。独自のキャレットを描くアプリはこれに従う。
enum CaretBlinking {
  /// キャレットを点滅させるか。
  @MainActor static var systemPreference: Bool {
    !AccessibilitySettings.prefersNonBlinkingTextInsertionIndicator
  }

  /// 設定が変わった知らせ。
  static var didChangeNotification: Notification.Name {
    AccessibilitySettings.prefersNonBlinkingTextInsertionIndicatorDidChangeNotification
  }
}
