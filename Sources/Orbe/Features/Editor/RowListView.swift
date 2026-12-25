import AppKit

/// 行を並べる列（`RowList` の文書）。行は数万になりうるので、見えている行の数＋1 本の枠だけを持ち、行 r を枠
/// r mod 本数 に割り当てて使い回す——送って描き直すのは新しく見えた行だけで、行の数が変わっても列の高さを変えるだけ
/// （行ごとの仕事をしない）。行の高さは既定でどれも同じ（`rowHeight`）で、源が行ごとの高さを答えれば行ごとに違う。行の
/// 位置と当たりは、組を読み直したときに作る寸法（`RowListMetrics`）から引き、枠の本数はいちばん低い行の高さで決める。
/// 既定では最後の行の下に行 1 つ分（`rowHeight`）の空きを持つ——末尾まで
/// 送っても最後の行が下端に付かない（VS Code の一覧と同じ）。空きは文書の内側なので、ホイール・つまみ・End のどれでも届き、
/// 押しても行は無い。高さを行の数に合わせる列（浮く一覧）は空きを持たない（`trailingSpace`）。
///
/// キーは源の操作へ渡す（`RowListKey`）。Home / End・PageUp / PageDown は列が送るだけ。押すと焦点を取り
/// （焦点を持たない源の列は取らない）、行の番号を源へ渡す——行の中の部品の上なら、行のクリックではなく部品の押下として渡す
/// （押せない姿の部品なら何も渡さず、錨も守りも触らない）。
/// 右クリックと ⌃クリックは、焦点も選択も動かさずに、その行のメニューを源に問うて出し、開いている間は対象の行に枠を付ける
/// （→ `RowListMenu`）。⌃↩ と読み上げからのメニューは、選択の行に出す。
/// ポインタの下の行には行の中の位置を写す（hover と、部品の説明のツールチップ）。VoiceOver には AX のリスト（行の総数と、
/// 見えている行・選択の行）として見せる。
///
/// 部品の押下に源が錨を返せば、留める行の上端を押した行の窓の中の高さに合わせ続け、押し続けの守りを張る
/// （→ `RowListAnchor`・`RowListPressGuard`）。上へは原点が 0 に着くまでしか送らず、下へ送りきれなければ文書の下に一時の
/// 空きを足して収める。外せば空きを取り、原点を範囲に収める。
final class RowListView<Source: RowListSource>: NSView, NSViewContentSelectionInfo {
  let source: Source
  let rowHeight: CGFloat
  /// 最後の行の下に行 1 つ分の空きを持つか。
  let trailingSpace: Bool
  var emoji: NSFont?
  /// 描いている行の組（`reloadRows` で源から写す）。問いと操作はすべてこれで渡す。
  private(set) var drawn: Source.Rows
  /// 行の並びの寸法（`reloadRows` で源から作る）。
  private var metrics: RowListMetrics
  /// 列の高さを決めた行の数（`reloadRows` で源から写す）。
  var rowCount: Int { metrics.count }
  /// 留める行と、その上端を合わせる窓の中の高さ。
  var anchor: (rows: RowListAnchor<Source.Selection>, windowY: CGFloat)?
  /// 錨のための一時の空き（文書の下）。
  var bottomSpace: CGFloat = 0
  /// 押し続けの守り（錨を受け取った押下で張る）。
  var pressGuard: RowListPressGuard?
  /// ポインタが列の中に居るか（入った・中で動いた・押したで立ち、出た・外で動いた・窓に載り直したで下りる）。
  private var pointerIsInside = false
  /// 1 クリック目で当たった部品の番号（2 クリック目以降は同じ部品だけを通し、地や別部品からの誤発火を防ぐ）。
  private var multiClickControl: Int?
  /// 1 クリック目で当たった行の番号（2 クリック目以降が別行へ落ちたときの `doubleClick` 誤発火を防ぐ）。
  private var multiClickRow: Int?
  private var slots: [Source.RowView] = []
  /// 開いているメニューの対象の行を、組から引く口。
  private var menuTarget: ((Source.Rows) -> Int?)? {
    didSet { layoutRows() }
  }
  private lazy var menuMark = MenuTargetMark<(Source.Rows) -> Int?> { [weak self] in
    self?.menuTarget = $0
  }

  /// 選んでいる行の番号（源の選択を写したもの）。
  var selectedRow: Int? {
    didSet {
      guard selectedRow != oldValue else { return }
      for slot in slots { slot.isSelected = slot.row != nil && slot.row == selectedRow }
      NSAccessibility.post(element: self, notification: .selectedRowsChanged)
    }
  }

  init(source: Source, rowHeight: CGFloat, trailingSpace: Bool) {
    self.source = source
    self.rowHeight = rowHeight
    self.trailingSpace = trailingSpace
    drawn = source.rows
    metrics = RowListMetrics(uniform: rowHeight, count: 0)
    super.init(frame: .zero)
    setAccessibilityElement(true)
    setAccessibilityRole(.list)
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  override var isFlipped: Bool { true }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    endPressGuard()
    clearMultiClick()
    guard window != nil else { return }
    applyFocusRequest()
    // 列が出た更新そのものには載せず、次の周回で済ませる。
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      source.prepareRows(for: effectiveAppearance)
    }
  }

  // MARK: - 行

  /// 行の組を写し直し、行の数・高さ（行の並びの寸法）・中身を読み直す。見えている行の枠は捨てずに中身だけを差し替える。錨があれば、留める行を
  /// 押した行の高さへ送る。前の写しは裏で手放す（列が最後の持ち主になりうるので、数万行の組の解放を main に載せない）。
  func reloadRows() {
    let previous = drawn
    drawn = source.rows
    DispatchQueue.global(qos: .utility).async { withExtendedLifetime(previous) {} }
    let count = source.rowCount(in: drawn)
    metrics =
      source.rowMetrics(in: drawn)
      ?? source.rowHeights(in: drawn).map { RowListMetrics(heights: $0, fallback: rowHeight) }
      ?? RowListMetrics(uniform: rowHeight, count: count)
    holdAnchor()
    resizeDocument()
    layoutRows()
    updatePointer()
  }

  /// 選択 `selection` の描いている組での行。
  func row(of selection: Source.Selection) -> Int? {
    source.row(of: selection, in: drawn)
  }

  /// 行と最後の行の下の空きの高さの和（一時の空きを含まない）。
  var contentHeight: CGFloat { metrics.total + (trailingSpace ? rowHeight : 0) }

  /// 文書の高さ（行・最後の行の下の空き・一時の空き）。
  func resizeDocument() {
    let height = contentHeight + bottomSpace
    guard frame.height != height else { return }
    setFrameSize(NSSize(width: frame.width, height: height))
  }

  func fitWidth(to width: CGFloat) {
    guard width != frame.width else { return }
    setFrameSize(NSSize(width: width, height: frame.height))
    for slot in slots { slot.setFrameSize(NSSize(width: width, height: slot.frame.height)) }
  }

  /// 見えている行に枠を割り当てて描かせる（行が見えなくなった枠は隠す）。
  func layoutRows() {
    let visible = visibleRect
    let lowest = metrics.minHeight
    let capacity = Int((max(visible.height, lowest) / lowest).rounded(.up)) + 1
    while slots.count < capacity {
      let slot = source.makeRowView()
      slot.frame = NSRect(x: 0, y: 0, width: bounds.width, height: rowHeight)
      addSubview(slot)
      slots.append(slot)
    }
    let count = shownCount
    let menuRow = menuTarget?(drawn)
    let first = min(metrics.row(at: max(0, visible.minY)) ?? count, count)
    var shown = Set<Int>()
    var row = first
    while row < count {
      let rect = self.rect(ofRow: row)
      guard rect.minY < visible.maxY else { break }
      let index = row % slots.count
      shown.insert(index)
      let slot = slots[index]
      if slot.row != row { slot.row = row }
      if slot.frame != rect { slot.frame = rect }
      source.show(row, of: drawn, in: slot, emoji: emoji)
      slot.isSelected = row == selectedRow
      slot.isMenuTarget = row == menuRow
      slot.isHidden = false
      row += 1
    }
    for (index, slot) in slots.enumerated() where !shown.contains(index) {
      slot.isHidden = true
      slot.row = nil
      slot.isSelected = false
      slot.isMenuTarget = false
      slot.pointer = nil
    }
  }

  /// 描ける行の数——読み直した時点の行の数と、源の今の行の数の小さい方（組がその場で変わる源は、読み直す前に行が
  /// 減りうる）。
  private var shownCount: Int { min(rowCount, source.rowCount(in: drawn)) }

  func rect(ofRow row: Int) -> NSRect {
    NSRect(
      x: 0, y: metrics.top(of: row), width: bounds.width, height: metrics.height(of: row))
  }

  func row(at point: NSPoint) -> Int? {
    metrics.row(at: point.y).flatMap { $0 < shownCount ? $0 : nil }
  }

  /// 見えている行 `row` の枠。
  func slot(showing row: Int) -> Source.RowView? {
    slots.first { $0.row == row && !$0.isHidden }
  }

  // MARK: - ポインタ

  private func clearMultiClick() {
    multiClickControl = nil
    multiClickRow = nil
  }

  /// ポインタが列に入った・中で動いた（`inside`）、出た・外で動いた・列が窓に載り直した（`!inside`）。
  func pointerMoved(inside: Bool) {
    pointerIsInside = inside
    if !inside { clearMultiClick() }
    updatePointer()
  }

  /// ポインタの下の行へ、行の中の位置を写す（ほかの行は外す）。部品の説明をツールチップにする。ポインタが列の中に居なければ
  /// （アプリが背後にある間を含む）、どの行にも写さない。
  func updatePointer() {
    guard pointerIsInside, let window, let scroll = enclosingScrollView else {
      return pointerDidLeave()
    }
    let location = window.mouseLocationOutsideOfEventStream
    guard scroll.bounds.contains(scroll.convert(location, from: nil)) else {
      return pointerDidLeave()
    }
    let point = convert(location, from: nil)
    let target = row(at: point).flatMap(slot(showing:))
    for slot in slots where slot !== target { slot.pointer = nil }
    guard let target else {
      toolTip = nil
      return
    }
    let local = convert(point, to: target)
    target.pointer = local
    let help = target.help(at: local)
    if toolTip != help { toolTip = help }
  }

  private func pointerDidLeave() {
    for slot in slots { slot.pointer = nil }
    toolTip = nil
  }

  // MARK: - 焦点

  /// 列へ焦点を入れる要求を当てる（窓に載っていなければ、載ったときにもう一度呼ばれる）。
  func applyFocusRequest() {
    guard source.wantsFocus, let window else { return }
    window.makeFirstResponder(self)
    source.focusRequestDidApply()
  }

  /// ⌃クリックを受けている間は、焦点を受けない——AppKit は、⌃クリックではメニューを問う前に焦点を移す。
  override var acceptsFirstResponder: Bool {
    source.acceptsFocus
      && (window as? OrbeWindow)?.dispatchingEvent.map(Self.isControlClick) != true
  }

  override func becomeFirstResponder() -> Bool {
    source.focusDidChange(true)
    return true
  }

  override func resignFirstResponder() -> Bool {
    source.focusDidChange(false)
    return true
  }

  // MARK: - マウス

  /// 右クリックの代わりの ⌃クリックか。
  private static func isControlClick(_ event: NSEvent) -> Bool {
    event.type == .leftMouseDown && event.modifierFlags.contains(.control)
  }

  override func mouseDown(with event: NSEvent) {
    guard !Self.isControlClick(event) else { return }
    pointerIsInside = true
    if source.acceptsFocus { window?.makeFirstResponder(self) }
    let point = convert(event.locationInWindow, from: nil)
    guard let row = row(at: point) else { return clearMultiClick() }
    if let slot = slot(showing: row), let control = slot.control(at: convert(point, to: slot)) {
      multiClickRow = nil
      if event.clickCount <= 1 {
        multiClickControl = control.id
      } else if multiClickControl != control.id {
        return
      }
      if control.isEnabled { press(control, in: slot, row: row) }
      return
    }
    if event.clickCount <= 1 {
      multiClickControl = nil
      multiClickRow = row
      source.click(row, in: drawn)
    } else if multiClickControl == nil, multiClickRow == row {
      source.doubleClick(row, in: drawn)
    }
  }

  // MARK: - 右クリックのメニュー

  override func menu(for event: NSEvent) -> NSMenu? {
    guard let row = row(at: convert(event.locationInWindow, from: nil)),
      let answer = source.menu(for: row, in: drawn)
    else { return nil }
    menuMark.attach(answer.row, to: answer.menu)
    return answer.menu
  }

  /// 選択の行の見えている部分（無ければ、この列にはメニューを出させない）。
  var selectionAnchorRect: NSRect {
    guard let selectedRow, selectedRow < shownCount else { return .null }
    let shown = rect(ofRow: selectedRow).intersection(visibleRect)
    return shown.isEmpty ? .null : shown
  }

  // MARK: - キー

  /// 解釈中の押下がキーリピートか（`interpretKeyEvents` が同期に呼ぶ操作へ添える）。
  private var keyIsRepeat = false

  override func keyDown(with event: NSEvent) {
    releaseAnchor()
    clearMultiClick()
    keyIsRepeat = event.isARepeat
    defer { keyIsRepeat = false }
    interpretKeyEvents([event])
  }

  override func keyUp(with event: NSEvent) {
    source.keyDidRelease()
  }

  private func perform(_ action: RowListKey.Action) {
    source.perform(RowListKey(action: action, isRepeat: keyIsRepeat), in: drawn)
  }

  override func moveUp(_ sender: Any?) { perform(.up) }
  override func moveDown(_ sender: Any?) { perform(.down) }
  override func moveUpAndModifySelection(_ sender: Any?) { perform(.up) }
  override func moveDownAndModifySelection(_ sender: Any?) { perform(.down) }
  override func moveLeft(_ sender: Any?) { perform(.left) }
  override func moveRight(_ sender: Any?) { perform(.right) }
  override func insertNewline(_ sender: Any?) { perform(.enter) }
  override func cancelOperation(_ sender: Any?) { perform(.escape) }

  override func scrollToBeginningOfDocument(_ sender: Any?) {
    scroll(NSPoint(x: 0, y: 0))
  }

  override func scrollToEndOfDocument(_ sender: Any?) {
    scroll(NSPoint(x: 0, y: max(0, bounds.height - visibleRect.height)))
  }

  override func scrollPageUp(_ sender: Any?) { page(by: -1) }
  override func scrollPageDown(_ sender: Any?) { page(by: 1) }
  override func pageUp(_ sender: Any?) { page(by: -1) }
  override func pageDown(_ sender: Any?) { page(by: 1) }

  // MARK: - アクセシビリティ

  override func accessibilityRows() -> [Any]? {
    slots.filter { $0.row != nil }.sorted { $0.row! < $1.row! }
  }

  override func accessibilityChildren() -> [Any]? { accessibilityRows() }

  override func accessibilityVisibleRows() -> [Any]? { accessibilityRows() }

  override func accessibilitySelectedRows() -> [Any]? {
    slots.filter(\.isSelected)
  }

  override func setAccessibilitySelectedRows(_ rows: [Any]?) {
    guard let row = (rows?.first as? ListRowView)?.row else { return }
    source.select(row, in: drawn)
  }

  override func accessibilityRowCount() -> Int { source.rowCount(in: drawn) }
}
