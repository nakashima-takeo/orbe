import AppKit

/// 行の列（`RowList`）の源。行の数・行の中身・操作の意味を答える。列は見えている行の枠（行の view）だけを持ち、
/// 行を番号で源に問うて描かせる。選択は源（model）が持ち、列は操作を渡すだけで自分では動かさない。選べる行の無い源
/// （`Selection == Never`）の列は焦点を持たず、押下だけを渡す。
///
/// 行の組（`Rows`）は列が読み直すたびに写し、次に読み直すまでの問いと操作はすべてその写しで渡す——源の組が差し替わってから
/// 列が読み直すまでの間に押しても、見えている行に当たる。
@MainActor
protocol RowListSource: AnyObject {
  associatedtype RowView: ListRowView
  /// 選択の同一性（行の番号がずれても同じ選択を指す値）。
  associatedtype Selection: Hashable
  /// 行の組（行の数・行の中身・選択の引き当ての元）。
  associatedtype Rows

  /// 今の行の組。
  var rows: Rows { get }
  /// 行の数。組が写しでない（その場で変わる）源のために、列は行を問う上限にも読み直した後のこの値を使う。
  func rowCount(in rows: Rows) -> Int
  /// 枠を 1 つ作る。列は見えている行の数＋1 本まで作って使い回す。
  func makeRowView() -> RowView
  /// 行ごとの高さ（行の組の行の数と同じ長さ）。nil なら、どの行も列の行の高さ（`RowList` に渡した高さ）。列は組を読み直す
  /// たびに 1 回だけ問う。
  func rowHeights(in rows: Rows) -> [CGFloat]?
  /// 行の並びの寸法（行の組と一緒に作り置いたもの）。nil なら、列が `rowHeights` から作る。行が数万になりうる列は、組と一緒に裏で
  /// 作って渡す（読み直すたびの main の仕事を、行の数に比例させない）。
  func rowMetrics(in rows: Rows) -> RowListMetrics?
  /// 枠 `view` に行 `row` の中身を写す。列は並べるたび（送るたびを含む）に見えている全行について呼ぶので、中身が
  /// 前と同じなら描き直さない。
  /// `emoji` は chrome の絵文字の字体（ユーザー由来の名前に充てる）。
  func show(_ row: Int, of rows: Rows, in view: RowView, emoji: NSFont?)
  /// 選択 `selection` の行の番号（その組に無ければ nil）。
  func row(of selection: Selection, in rows: Rows) -> Int?
  /// 最初の行を描く前に 1 度だけ要る準備（字体の読み込み・初回の字組み・色の解決）。列が窓に載った次の周回で呼ぶ。
  func prepareRows(for appearance: NSAppearance)

  /// 列が焦点を持つか（押されて焦点を取り、キーを受ける）。
  var acceptsFocus: Bool { get }
  /// 列へ焦点を入れる要求があるか（列が窓に載ったとき・`update` で求められたときに見る）。
  var wantsFocus: Bool { get }
  /// 列が焦点の要求を当てた。
  func focusRequestDidApply()
  /// 列の焦点が入った・抜けた。
  func focusDidChange(_ focused: Bool)

  /// キーの操作。
  func perform(_ key: RowListKey, in rows: Rows)
  /// 列に焦点がある間に押していたキーを離した。
  func keyDidRelease()
  /// 行 `row` のシングルクリック。
  func click(_ row: Int, in rows: Rows)
  /// 行 `row` のダブルクリック。
  func doubleClick(_ row: Int, in rows: Rows)
  /// 行 `row` の中の部品 `control`（行の view が `control(at:)` で押せると答えた番号。押せない部品の押下は届かない）を
  /// 押した。行のクリックにはならない。錨を返せば、その行を押した行の高さに留め、押し続けの守りを張る
  /// （→ `RowListAnchor`）。
  func press(_ row: Int, control: Int, in rows: Rows) -> RowListAnchor<Selection>?
  /// VoiceOver がリストの行 `row` を選んだ。
  func select(_ row: Int, in rows: Rows)
  /// 行 `row` の右クリックのメニュー（nil なら出さない）。出す前に同じ行で 2 度問われうるので、源の状態は変えない。
  func menu(for row: Int, in rows: Rows) -> RowListMenu<Rows>?
}

extension RowListSource {
  var acceptsFocus: Bool { true }
  func rowHeights(in rows: Rows) -> [CGFloat]? { nil }
  func rowMetrics(in rows: Rows) -> RowListMetrics? { nil }
  func press(_ row: Int, control: Int, in rows: Rows) -> RowListAnchor<Selection>? { nil }
  func menu(for row: Int, in rows: Rows) -> RowListMenu<Rows>? { nil }
}

/// 選べる行の無い源の列は焦点を持たない——押しても焦点を取らず（ほかの列の焦点と選択はそのまま）、キーを受けない。
/// 源が答えるのは描画と押下（クリック・行の中の部品）だけ。
extension RowListSource where Selection == Never {
  var acceptsFocus: Bool { false }
  var wantsFocus: Bool { false }
  func focusRequestDidApply() {}
  func focusDidChange(_ focused: Bool) {}
  func row(of selection: Never, in rows: Rows) -> Int? {
    switch selection {}
  }
  func perform(_ key: RowListKey, in rows: Rows) {}
  func keyDidRelease() {}
  func doubleClick(_ row: Int, in rows: Rows) {}
  func select(_ row: Int, in rows: Rows) {}
}

/// 行の中の部品を押した後、ポインタの下に留める行——押した行が組に在る間はその行、抜けたら後継の行（無ければ nil）。列は
/// 押した行の上端の窓の中の高さを覚え、組を読み直すたび・列の枠が窓の中で動くたびに、留める行の上端をその高さへ送る
/// （同じ位置で続けて押すと、次の行が次々に処理される）。送るのは原点が 0 に着くまでで、列の上に空きは作らない（届かなければ
/// 留めない）。下は一時の空きを足して留める。留める行が組に無ければ、今の原点を保つ。ポインタが列を出る・ホイール・つまみ・
/// キーで動かす・選択を見せるために送ると外す。押せない姿の部品の押下は、留めも守りも変えない。
///
/// 錨を受け取った列は、押し続けの守り（→ `RowListPressGuard`）も張る——ポインタが押した部品の枠の中に居る間、その枠の中の
/// 押下は、留めている行の同じ部品に当たるときだけ通す。留めきれずにポインタの下へ来た見出し・別の行・列の外のものは働かない。
struct RowListAnchor<ID: Hashable> {
  let pressed: ID
  let successor: ID?
}

/// 行の右クリックのメニューと、開いている間に枠を付ける対象の行。行の同一性は源だけが知るので、列は組を読み直すたびに
/// 対象の行を引き直す（行がずれても枠は対象に付いていく）。
struct RowListMenu<Rows> {
  let menu: NSMenu
  /// 組 `rows` での対象の行（無くなった・別のものに替わったなら nil）。
  let row: (Rows) -> Int?
}

/// 列が源へ渡すキーの操作。
struct RowListKey: Equatable {
  enum Action {
    /// ↑↓（⇧つきも同じ）。
    case up, down
    case left, right
    case enter, escape
  }

  let action: Action
  /// 押し続けて自動で繰り返された押下（`NSEvent.isARepeat`）。
  let isRepeat: Bool
}

/// 行の列のスクロールの器。持ち主（pane）が持ち続け、載せる SwiftUI が隠れている間も捨てない——出し直すたびに行の
/// view を作り直さない。読む値（行の版・選択・焦点の要求・絵文字の字体）は `update` で受ける。OS のスクロールバーは
/// 持たず、サイドバーの一覧のつまみ（`RowListScrollbar`）を子として重ねる。ポインタの位置は列へ渡し、列がその下の行へ写す
/// （行の hover と行の中の部品）。
final class RowList<Source: RowListSource>: NSScrollView {
  let list: RowListView<Source>
  let scrollbar = RowListScrollbar()
  private var hoverArea: NSTrackingArea?
  private var rowsVersion: Int?
  /// 最後に写した選択。選択が変わったときだけ、その行を見せる（行の番号がずれただけ・列が出ただけでは送らない）。
  private var selection: Source.Selection?
  /// 最後に写した、選んだ行を見える所へ送る要求の版（版で送る列だけ）。
  private var revealVersion: Int?
  /// 大きさが決まる前に見せると決めた選択と、中ほどへ送るか。大きさの無い列で送ると、後で大きさが付いても送った位置が
  /// 残るので、大きさが付いた最初の `tile` で見せる。
  private var pendingReveal: (selection: Source.Selection, centered: Bool)?

  /// `trailingSpace` が偽なら、最後の行の下に空きを持たない（高さを行の数に合わせる列）。
  init(source: Source, rowHeight: CGFloat, trailingSpace: Bool = true) {
    list = RowListView(source: source, rowHeight: rowHeight, trailingSpace: trailingSpace)
    super.init(frame: .zero)
    documentView = list
    drawsBackground = false
    borderType = .noBorder
    hasVerticalScroller = false
    hasHorizontalScroller = false
    automaticallyAdjustsContentInsets = false
    addSubview(scrollbar)
    scrollbar.onScroll = { [weak self] position in
      self?.list.releaseAnchor()
      self?.list.scroll(NSPoint(x: 0, y: position))
    }
    let hoverArea = NSTrackingArea(
      rect: .zero,
      options: [
        .mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect,
        .enabledDuringMouseDrag,
      ],
      owner: self)
    addTrackingArea(hoverArea)
    self.hoverArea = hoverArea
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  /// 行の版が変わった（か絵文字の字体が変わった）ときだけ行を読み直し、選択の行を写す。選んだ行は、見えるところまで
  /// 最小限だけ送る——送るのは、`revealVersion` が nil なら選択が変わったとき、版を渡す列なら版が進んだときだけ（選択を
  /// 合わせることと、選んだ行へ送ることを分ける列）。
  func update(
    rowsVersion: Int, selection: Source.Selection?, revealVersion: Int? = nil, emoji: NSFont?,
    wantsFocus: Bool
  ) {
    if rowsVersion != self.rowsVersion || emoji !== list.emoji {
      self.rowsVersion = rowsVersion
      list.emoji = emoji
      list.reloadRows()
    }
    list.selectedRow = selection.flatMap(list.row(of:))
    let reveals =
      revealVersion.map { $0 != self.revealVersion } ?? (selection != self.selection)
    self.revealVersion = revealVersion
    if selection != self.selection || reveals {
      self.selection = selection
      pendingReveal = nil
      if reveals, let selection { reveal(selection, centered: false) }
    }
    if wantsFocus {
      // 焦点を移すと載せている SwiftUI の焦点も変わるので、この更新の外で当てる。
      DispatchQueue.main.async { [weak self] in self?.list.applyFocusRequest() }
    }
  }

  /// 選択 `selection` の行を、列の高さの中ほどへ送る（列に大きさが無ければ、大きさが付いたときに）。
  func center(_ selection: Source.Selection) {
    reveal(selection, centered: true)
  }

  private func reveal(_ selection: Source.Selection, centered: Bool) {
    pendingReveal = nil
    guard contentSize.height > 0 else {
      pendingReveal = (selection, centered)
      return
    }
    guard let row = list.row(of: selection) else { return }
    if centered { list.scrollRowToCenter(row) } else { list.scrollRowToVisible(row) }
  }

  override func tile() {
    super.tile()
    list.fitWidth(to: contentSize.width)
    list.holdAnchor()
    list.layoutRows()
    scrollbar.reflect(metrics)
    guard contentSize.height > 0, let pending = pendingReveal else { return }
    reveal(pending.selection, centered: pending.centered)
  }

  override func reflectScrolledClipView(_ clipView: NSClipView) {
    super.reflectScrolledClipView(clipView)
    list.layoutRows()
    list.updatePointer()
    scrollbar.reflect(metrics)
  }

  private var metrics: SidebarScrollbar.Metrics {
    SidebarScrollbar.Metrics(
      position: contentView.bounds.minY, total: list.frame.height, visible: contentSize.height)
  }

  override func scrollWheel(with event: NSEvent) {
    list.releaseAnchor()
    super.scrollWheel(with: event)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    list.releaseAnchor()
    // 隠れる間にポインタが出ても出た通知は来ないので、載せ直すたびに外に居るところから始める。ポインタの真下に
    // 載ったときは入った通知も来ないので、動いたところで内外を決め直す（→ mouseMoved）。
    scrollbar.hover(false)
    list.pointerMoved(inside: false)
  }

  override func mouseMoved(with event: NSEvent) {
    super.mouseMoved(with: event)
    // 焦点のある列へは外で動いても届くので、位置で内外を決める。
    let inside = bounds.contains(convert(event.locationInWindow, from: nil))
    scrollbar.hover(inside)
    if !inside { list.releaseAnchor() }
    list.pointerMoved(inside: inside)
  }

  override func mouseEntered(with event: NSEvent) {
    guard event.trackingArea === hoverArea else { return super.mouseEntered(with: event) }
    scrollbar.hover(true)
    list.pointerMoved(inside: true)
  }

  override func mouseExited(with event: NSEvent) {
    guard event.trackingArea === hoverArea else { return super.mouseExited(with: event) }
    scrollbar.hover(false)
    list.releaseAnchor()
    list.pointerMoved(inside: false)
  }
}
