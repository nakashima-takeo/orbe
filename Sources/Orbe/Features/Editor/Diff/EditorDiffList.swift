import AppKit
import OrbeEditorCore

/// 差分の並び——本体に出す区画の列（先頭の絵の区画 0〜1 と、ファイルごとの区画）を持ち、エンジンの面の並び（`SurfaceStack`）
/// へ置く。ファイルの区画は、見出し（→ `DiffHeaderZone`）と、差分 1 つ（`EditorDiff`）を中身に持つ。個別の差分は区画が 1 つの
/// 並び（`single`）、一覧は先頭に絵の区画を置けてファイルの区画が続く並び（`files`）。
///
/// 差分 1 つを用意するのは、面の並びが知らせる近くの区画（見えている範囲を上下に 1 画面ぶん広げた範囲に掛かる区画）と、
/// 範囲の外でも手放さない区画（キーの行き先の面を持つ区画・見せる頼みの宛先の区画）だけで、外れた区画は手放す。用意して
/// いない区画は、見出しと見積もりの高さの空き。個別の唯一の区画は常に用意してある。差分 1 つを作るのは、作る側（セッション）が
/// 渡す関数で、並びは出どころの種類を知らない。区画ごとの軽い状態（畳んだか・開いた未変更行）は並びが持ち、差分 1 つを手放しても
/// 残る。見せ方（インラインか並列か）と左の面の幅は、並びの全部の区画で共通。
@MainActor
final class EditorDiffList {
  enum Shape {
    case single
    case files
  }

  /// 区画ごとの軽い状態——畳んだか、利用者が開いた未変更行（古い側の本文と組）。
  struct SectionState {
    var collapsed = false
    var folding = EditorDiff.Folding()
  }

  /// 見せる頼み。スレッドは、`highlight` なら見せた後にしばらく強調する。
  enum RevealTarget {
    case line(DiffLine)
    case thread(String, comment: String, highlight: Bool = false)
  }

  let shape: Shape
  private(set) var files: [EditorDiff.Key]
  /// エンジンの面の並び（pane が view を本体に置く）。
  let stack: any SurfaceStack
  let surfaces: EditorSurfaces
  let lead: SurfaceZone?
  let makeDiff: (EditorDiff.Key) throws -> EditorDiff
  /// 新しい側の文書の、面を貸す文書の並びを引く口。
  let documentStack: (EditorDocument) -> DocumentStack
  private(set) var index: [EditorDiff.Key: Int]
  var states: [EditorDiff.Key: SectionState] = [:]
  /// ファイルごとの、区画の畳みを最後に印へ合わせたときの確認済みの印（`files` の順。合わせていなければ nil。→
  /// `followMarks`）。
  var marks: [Bool?]
  /// 用意している区画の差分 1 つ。
  var prepared: [EditorDiff.Key: EditorDiff] = [:]
  var headers: [EditorDiff.Key: DiffHeaderZone] = [:]
  var notices: [EditorDiff.Key: DiffNoticeZone] = [:]
  /// 見せている見せ方（見せていなければ nil）と、並び全体の配置。
  private(set) var presented: EditorDiff.Mode?
  private(set) var layout: StackLayout
  /// 見せる頼みの宛先の区画。
  var revealing: EditorDiff.Key?
  /// 最後にキーの行き先だった区画と、その面が並列の左の面だったか。
  private(set) var keySection: EditorDiff.Key?
  var keyIsLeft = false
  /// キーの行き先を最後に寄せた、主の入力欄の部品（→ `settleKey`）。
  weak var keyComposer: PrCommentComposer?
  /// 面が見えている間（pane が見ている間）。
  var watching = false
  /// 差分 1 つを作れなかった区画（作り直さない）。
  var failed: Set<EditorDiff.Key> = []
  /// 遅れて用意する区画の用意を、main の runloop の次の 1 周に予約済み。
  var preparingScheduled = false
  /// 初めて見せたときの、色付けを待つ時間の期限と、そのとき見えていた区画（一覧だけ）。
  var firstShow: (deadline: DispatchTime, keys: Set<EditorDiff.Key>)?
  /// まとめた操作の入れ子の深さと、区画を置き直す仕事が保留中か（→ `perform`）。
  var batching = 0
  var needsCommit = false
  /// 用意している区画のほかに、次に置き直す区画（手放した・畳んだ・開いた区画）。
  var unsettled: Set<EditorDiff.Key> = []
  /// 区画の置き直し後に同期で後始末する差分（→ `drainPendingDetach`）。
  var pendingDetach: [EditorDiff] = []
  /// 面を借りている文書の並び（返すまで持つ。→ `commitSections`）。
  var lenders: [ObjectIdentifier: DocumentStack] = [:]
  /// 一覧で、返すときに一覧の中で見せていた所を添える文書（見出しの「ファイルを開く」を押した区画の文書）。
  var handingOver: Set<ObjectIdentifier> = []
  /// 見出しの値の元の観測の世代（最後に結んだ観測の変化だけを受ける）。
  var headerTracking = 0
  /// 値を導いた見出しの区画（近くの区画から外れたら忘れる）。
  var derivedHeaders: Set<EditorDiff.Key> = []

  /// 載っている面を載せる側（右クリックのメニュー・ファイルを落とす・URL・Esc を受ける pane）。
  weak var surfaceHost: (any TextSurfaceHost)?
  /// ファイルの見出しの値の元（ソース管理・PR のパネルの状態から導く事実と行数と、一覧と個別を行き来する部品。pane が置く）。
  /// 区画の差分 1 つを用意していなければ、差分は nil。
  var headerFacts: ((EditorDiff.Key, EditorDiff?, Shape) -> DiffHeaderFacts?)?
  /// 区画の中身・面・キーの行き先が変わった（pane が本体で編集する文書を結び直し、配置を頼む）。
  var onChange: (() -> Void)?
  /// 版の本文の面の焦点が変わった。
  var onFocusChange: (() -> Void)?
  /// 区画の差分 1 つのコメントの層が確認を頼んだ。
  var onConfirm: ((EditorConfirmContent, @escaping () -> Void) -> Void)?
  /// 見出しの、並びの外へ渡す部品が押された（→ `DiffHeaderControl`）。
  var onHeaderPress: ((EditorDiff.Key, DiffHeaderControl) -> Void)?
  /// 境が引かれた（ポインタの位置から出した左の面の幅）・ダブルクリックされた。
  var onDividerDrag: ((CGFloat) -> Void)?
  var onDividerReset: (() -> Void)?
  /// 区画の差分 1 つを手放した（セッションが、新しい側の文書を持ち主が無くなれば閉じる）。
  var onRelease: ((EditorDiff) -> Void)?

  /// 区画 `files`（重ならない）と先頭の絵の区画 `lead` の並び。個別（`files` が 1 つ）は、唯一の区画の差分 1 つをここで作り、
  /// 作れなければ失敗する。面の並びを作れなければ `EditorSurfaceError.noMetalDevice` で失敗する。新しい側の文書の面は、
  /// `documentStack` が引く文書の並びから借りる。
  init(
    shape: Shape, lead: SurfaceZone? = nil, files: [EditorDiff.Key], surfaces: EditorSurfaces,
    documentStack: @escaping (EditorDocument) -> DocumentStack,
    makeDiff: @escaping (EditorDiff.Key) throws -> EditorDiff
  ) throws {
    precondition(shape == .files || files.count == 1, "個別の差分の並びは区画が 1 つ")
    guard let stack = surfaces.makeStack(.thumbs) else { throw EditorSurfaceError.noMetalDevice }
    self.shape = shape
    self.lead = shape == .files ? lead : nil
    self.files = files
    self.stack = stack
    self.surfaces = surfaces
    self.makeDiff = makeDiff
    self.documentStack = documentStack
    index = Dictionary(uniqueKeysWithValues: files.enumerated().map { ($1, $0) })
    marks = Array(repeating: nil, count: files.count)
    layout = StackLayout(
      divider: StackLayout.Divider(
        width: Theme.Stroke.hairline, color: EditorStyle.hairline(Theme.Opacity.editorDiffDivider),
        hitWidth: Theme.Layout.editorDiffDividerHandle,
        highlight: StackLayout.DividerHighlight(
          color: Theme.Color.accentPrimary, width: Theme.Layout.editorResizeHighlight)))
    stack.delegate = self
    (self.lead as? EditorDiffLead)?.redraw = { [weak self] in
      guard let self, let lead = self.lead else { return }
      self.stack.redrawZone(lead)
    }
    for key in files { headers[key] = makeHeader(key) }
    stack.setSections(sections(), layout: layout)
    if shape == .single, let key = files.first {
      attach(try makeDiff(key), key)
    }
    commitSections()
  }

  // MARK: - 区画の差分 1 つ

  /// 個別の差分の唯一の区画の差分 1 つ（一覧なら nil）。
  var single: EditorDiff? {
    shape == .single ? files.first.flatMap { prepared[$0] } : nil
  }

  /// 用意している区画 `key` の差分 1 つ。
  func diff(of key: EditorDiff.Key) -> EditorDiff? { prepared[key] }

  /// 新しい側に文書 `document` を使っている、用意している区画の差分 1 つ。
  func diff(using document: EditorDocument) -> EditorDiff? {
    prepared.values.first { $0.document === document }
  }

  /// キーの行き先の区画の差分 1 つ（個別なら唯一の区画の差分 1 つ）。
  var keyDiff: EditorDiff? { single ?? keySection.flatMap { prepared[$0] } }

  /// 本体で編集している文書——キーの行き先の区画の新しい側の文書（行き先が並びに無ければ、最後に行き先だった区画のもの）。
  var editedDocument: EditorDocument? { keyDiff?.document }

  /// 用意している区画の新しい側の文書。
  var documents: [EditorDocument] { prepared.values.compactMap(\.document) }

  /// 区画 `key` を畳んでいるか。
  func isCollapsed(_ key: EditorDiff.Key) -> Bool { states[key]?.collapsed ?? false }

  /// 並びの上端にファイルの見出しが留まっている（先頭が PR の概要の絵の区画で見えている間は false）。
  var hasStickyHeaderAtTop: Bool {
    guard lead is PrOverviewZone else { return true }
    guard let first = stack.visibleSections.first else { return false }
    return first.base is EditorDiff.Key
  }

  // MARK: - 見せる

  /// 見せ方 `mode` と左右の面の幅 `widths` で見せる——用意している差分 1 つを見せ、近くの区画を用意し直す。
  func present(_ mode: EditorDiff.Mode, widths: DiffSideSplit.Widths) {
    perform {
      if presented != mode { keyComposer = nil }
      presented = mode
      (layout.leftWidth, layout.rightWidth) = (widths.left, widths.right)
      for diff in prepared.values { diff.present(mode) }
      update()
    }
  }

  /// 左右の面の幅を `widths` にする（見せ方は変えない）。
  func setWidths(_ widths: DiffSideSplit.Widths) {
    guard widths.left != layout.leftWidth || widths.right != layout.rightWidth else { return }
    perform { (layout.leftWidth, layout.rightWidth) = (widths.left, widths.right) }
  }

  /// 見せるのをやめる——全部の区画の中身を空きにして面を並びから外し（借りた文書の面は文書の並びへ返す。位置と区画の
  /// 高さは面の並びに残る）、用意している差分 1 つを見せるのをやめさせる。
  func dismiss() {
    guard presented != nil else { return }
    perform { presented = nil }
    for diff in prepared.values { diff.dismiss() }
  }

  /// 手放す——pane 向けの通知を解き、見せるのをやめ、用意している差分 1 つを全部手放し、面の並びを閉じる。
  func close() {
    onChange = nil
    onFocusChange = nil
    onConfirm = nil
    onHeaderPress = nil
    onDividerDrag = nil
    onDividerReset = nil
    headerFacts = nil
    dismiss()
    drainPendingDetach()
    setWatching(false)
    let released = Array(prepared.values)
    prepared = [:]
    for diff in released { detach(diff) }
    stack.close()
  }

  /// 本体に出ていて面が見えている間の始まりと終わり（pane が対で呼ぶ）。先頭の絵の区画と、用意している差分 1 つへ配る。
  func setWatching(_ on: Bool) {
    guard watching != on else { return }
    watching = on
    (lead as? EditorDiffLead)?.setWatching(on)
    for diff in prepared.values {
      if on { diff.beginWatching() } else { diff.endWatching() }
    }
  }

  /// 積んだ作り直しを、見せていれば今行う。
  func settle() {
    for diff in prepared.values { diff.settle() }
  }

  /// 区画の新しい側の文書を、同じ実体の文書 `winners` に付け替える（cd で連が畳まれた）。
  func replaceDocuments(with winners: [URL: EditorDocument]) {
    for diff in prepared.values {
      guard let document = diff.document, let winner = winners[document.url], winner !== document
      else { continue }
      diff.replaceDocument(with: winner)
    }
  }

  /// ファイルの列を `next`（重ならない）に替える（一覧だけ）。残る区画は区画ごとの状態と用意した差分 1 つを保ち、抜けた区画は
  /// 手放す。位置は面の並びが保つ——見えている先頭の区画が残っていればその区画を基準に、抜けていれば隣の区画へ寄せる。
  /// 列の長さに比例する置き直しを 1 回行う。見せていない間にも呼べる（出し直す直前に合わせる）。
  func setFiles(_ next: [EditorDiff.Key]) {
    guard shape == .files, next != files else { return }
    let kept = Set(next)
    perform {
      for key in files where !kept.contains(key) {
        if let diff = prepared.removeValue(forKey: key) { pendingDetach.append(diff) }
        headers[key] = nil
        notices[key] = nil
        states[key] = nil
        failed.remove(key)
        unsettled.remove(key)
        derivedHeaders.remove(key)
        if revealing == key { revealing = nil }
        if keySection == key { keySection = nil }
      }
      let nextMarks = next.map { key in index[key].map { marks[$0] } ?? nil }
      files = next
      marks = nextMarks
      index = Dictionary(uniqueKeysWithValues: next.enumerated().map { ($1, $0) })
      for key in next where headers[key] == nil { headers[key] = makeHeader(key) }
      stack.setSections(sections(), layout: layout)
      update()
    }
  }

  /// 先頭の絵の区画を描き直させる（絵の元が変わった）。
  func redrawLead() {
    if let lead { stack.redrawZone(lead) }
  }

  /// 区画 `key` の差分 1 つを手放して作り直す（新しい側の文書を捨てたとき）。個別で作り直せなければ false。
  func remake(_ key: EditorDiff.Key) -> Bool {
    guard let diff = prepared[key] else { return true }
    perform {
      prepared[key] = nil
      unsettled.insert(key)
      pendingDetach.append(diff)
    }
    guard shape == .single else {
      perform { update() }
      return true
    }
    guard let next = try? makeDiff(key) else { return false }
    perform { attach(next, key) }
    return true
  }

  /// 初めて画面に出す前に、上限の時間まで色付けを待つ（pane が、面の並びの枠を置いた後に呼ぶ）。個別は区画の差分 1 つに任せる
  /// （差分ごとに 1 回）。一覧は、初めて見せるときに見えている区画の差分 1 つをその場で用意し、それらだけを並び全体で 1 つの
  /// 期限まで待ち、後から用意した区画は待たない。面の並びが大きさを持つまで（見えている区画が無い間）は、初めて見せたことに
  /// しない。
  func prepareToShow() {
    guard presented != nil else { return }
    if let single {
      single.prepareToShow(until: .now() + EditorDocument.firstColorsWait)
      return
    }
    if firstShow == nil {
      guard !stack.visibleSections.isEmpty else { return }
      let shown = prepareVisibleSections()
      firstShow = (.now() + EditorDocument.firstColorsWait, shown)
    }
    guard let firstShow else { return }
    for key in firstShow.keys { prepared[key]?.prepareToShow(until: firstShow.deadline) }
  }

  // MARK: - 畳む・見せる

  /// 区画 `key` を畳む・開く（畳んだ区画は見出しだけ）。
  func setCollapsed(_ collapsed: Bool, of key: EditorDiff.Key) {
    guard shape == .files, index[key] != nil, isCollapsed(key) != collapsed else { return }
    perform {
      states[key, default: SectionState()].collapsed = collapsed
      unsettled.insert(key)
      if collapsed, revealing == key { revealing = nil }
      update()
    }
    refreshHeader(key)
  }

  /// 区画 `key` の行またはスレッドを見せる——畳みを解き、区画を範囲の外でも用意し、その差分 1 つが行の並びを面へ載せた後に、
  /// 行またはスレッドを見える位置へ送り方 `motion` で送る。一瞬なら先に区画の頭を上端へ送る。なめらかなら区画の頭へは送らず、
  /// 見せられないと決まったときだけ、区画の頭へ同じ送り方で送る。頼みは 1 つだけ覚え、利用者が操作したら捨てる。
  func reveal(_ target: RevealTarget, in key: EditorDiff.Key, motion: ScrollMotion = .instant) {
    guard index[key] != nil else { return }
    let wasCollapsed = isCollapsed(key)
    perform {
      if wasCollapsed {
        states[key, default: SectionState()].collapsed = false
        unsettled.insert(key)
      }
      revealing = key
      if presented != nil, prepared[key] == nil { prepare(key) }
      if shape == .files, motion == .instant { stack.scroll(toSection: AnyHashable(key)) }
    }
    if wasCollapsed { refreshHeader(key) }
    guard let diff = prepared[key] else { return revealDidFail(in: key, motion: motion) }
    switch target {
    case .line(let line): diff.requestReveal(line, motion: motion)
    case .thread(let thread, let comment, let highlight):
      guard let comments = diff.comments else { return revealDidFail(in: key, motion: motion) }
      comments.requestReveal(
        thread: thread, comment: comment, motion: motion, highlight: highlight)
    }
  }

  /// 見せる頼みを捨てる（面が隠れた）。
  func endReveal() {
    revealing = nil
    for diff in prepared.values {
      diff.lineReveal = nil
      diff.comments?.endReveal()
    }
  }
}

extension EditorDiffList: SurfaceStackDelegate {
  /// 見えている区画か近くの区画が変わった——用意する区画を合わせ、近くの区画の外の見出しの値を忘れる（描き直すときに導く）。
  func stackDidChangeSections(_ stack: any SurfaceStack) {
    let nearby = Set(stack.nearbySections.compactMap { $0.base as? EditorDiff.Key })
    for key in derivedHeaders.subtracting(nearby) { headers[key]?.forget() }
    derivedHeaders.formIntersection(nearby)
    perform { update() }
    refreshHeaders()
  }

  /// キーの行き先の面が変わった——その面の区画と、並列の左の面かを覚える。
  func stackDidChangeKeySurface(_ stack: any SurfaceStack) {
    guard let surface = stack.keySurface else { return }
    for (key, diff) in prepared {
      if diff.newSurface === surface || diff.oldSurface === surface {
        keySection = key
        keyIsLeft = diff.oldSurface === surface
        if diff.document != nil || shape == .files { onChange?() }
        return
      }
    }
  }

  /// 利用者が並びを操作した——見せる頼みを捨てる（読んでいる最中・返信を打っている最中に、後から置かれたスレッドへ画面を
  /// 動かさない）。
  func stackDidReceiveUserInput(_ stack: any SurfaceStack) {
    revealing = nil
    for diff in prepared.values { diff.userDidInput() }
  }

  func stack(_ stack: any SurfaceStack, didDragDividerToLeft left: CGFloat) {
    onDividerDrag?(left)
  }

  func stackDidDoubleClickDivider(_ stack: any SurfaceStack) {
    onDividerReset?()
  }
}
