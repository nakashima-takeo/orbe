import AppKit
import OrbeEditorCore

/// 差分の並び——本体に出す区画の列（先頭の絵の区画 0〜1 と、ファイルごとの区画）を持ち、エンジンの面の並び（`SurfaceStack`）
/// へ置く。ファイルの区画は、見出し（→ `DiffHeaderZone`）と、差分 1 つ（`EditorDiff`）を中身に持つ。個別の差分は区画が 1 つの
/// 並び（`single`）、一覧は先頭に絵の区画を置けてファイルの区画が続く並び（`files`）。
///
/// 差分 1 つを用意するのは、面の並びが知らせる近くの区画（見えている範囲を上下に 1 画面ぶん広げた範囲に掛かる区画）と、
/// 範囲の外でも手放さない区画（キーの行き先の面を持つ区画・見せる頼みの宛先の区画）だけで、外れた区画は手放す。用意して
/// いない区画は、見出しと見積もりの高さの空き。個別の唯一の区画は常に用意してある。差分 1 つを作るのは、作る側（セッション）が
/// 渡す関数で、並びは出どころの種類を知らない。区画ごとの軽い状態（畳んだか・開いた未変更行・PR のコメントの書き込みの帯と
/// 送信中の返信のボタン）は並びが持ち、差分 1 つを手放しても残る。見せ方（インラインか並列か）と左の面の幅は、並びの全部の
/// 区画で共通。ファイルの数に比例する仕事（開く・ファイルの列を替える）は、ファイルごとの状態を列の順の配列で持ち、ファイル
/// ごとに識別のハッシュを 1 回求めて表に入れる仕事に留める。
@MainActor
final class EditorDiffList {
  enum Shape {
    case single
    case files
  }

  /// ファイルごとの状態——識別と、区画の id（識別を包んだもの。区画を置くたびに包み直さない）・見出し・畳んだか・区画の畳みを
  /// 最後に印へ合わせたときの確認済みの印（合わせていなければ nil。→ `followMarks`）。
  struct FileEntry {
    let key: EditorDiff.Key
    let id: AnyHashable
    let header: DiffHeaderZone
    var collapsed = false
    var mark: Bool?

    init(key: EditorDiff.Key, header: DiffHeaderZone) {
      self.key = key
      id = AnyHashable(key)
      self.header = header
    }
  }

  /// 見せる頼み。スレッドは、`highlight` なら見せた後にしばらく強調する。
  enum RevealTarget {
    case line(DiffLine)
    case thread(String, comment: String, highlight: Bool = false)
  }

  /// 一覧の列にまだ含まれない区画への見せる頼み（列に入った時点で通常の見せる頼みへ渡す）。
  struct PendingReveal {
    let key: EditorDiff.Key
    let target: RevealTarget
    let motion: ScrollMotion
  }

  let shape: Shape
  private(set) var files: [EditorDiff.Key]
  /// エンジンの面の並び（pane が view を本体に置く）。
  let stack: any SurfaceStack
  let surfaces: EditorSurfaces
  let lead: (any EditorDiffLead)?
  let makeDiff: (EditorDiff.Key) throws -> EditorDiff
  /// 新しい側の文書の、面を貸す文書の並びを引く口。
  let documentStack: (EditorDocument) -> DocumentStack
  private(set) var index: [EditorDiff.Key: Int]
  /// ファイルごとの状態（`files` と同じ順）。
  var entries: [FileEntry] = []
  /// 利用者が開いた未変更行（古い側の本文と組。開いたことのある区画だけ）。
  var foldings: [EditorDiff.Key: EditorDiff.Folding] = [:]
  /// PR の diff の区画の、コメントの書き込みの見せ方（帯と送信中の返信のボタン。用意したことのある区画だけ）。
  var commentWrites: [EditorDiff.Key: PrCommentWrites] = [:]
  /// 用意している区画の差分 1 つ。
  var prepared: [EditorDiff.Key: EditorDiff] = [:]
  var notices: [EditorDiff.Key: DiffNoticeZone] = [:]
  /// 見せている見せ方（見せていなければ nil）と、並び全体の配置。
  private(set) var presented: EditorDiff.Mode?
  private(set) var layout: StackLayout
  /// 見せる頼みの宛先の区画。
  var revealing: EditorDiff.Key?
  /// 一覧の列にまだ含まれない区画への保留中の見せる頼み。
  var pendingReveal: PendingReveal?
  /// 最後にキーの行き先だった区画と、その面が並列の左の面だったか。
  var keySection: EditorDiff.Key?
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
  /// 中央 52pt の操作ガターを使う並びか（Changes 変更タブの並びだけ true。PR とコミットの並びは false）。
  let usesActionGutter: Bool
  /// 一覧全体で単一の変更行選択状態。
  var lineSelection: DiffLineSelection?
  /// 変更行選択のバナーが出たときに、見えている行を保つため並びの縦の位置へ足した補正量（pt。足していなければ nil）。
  /// バナーが消えるときと、並びが本体から外れるとき（バナーの無い枠で出し直す）に戻す（→ `EditorDiffList+Stage`）。
  var selectionScroll: CGFloat?
  /// 区画ごとの直近の進捗リング進捗比キャッシュ（変化したときだけ見出しを描き直す）。
  var progressCache: [EditorDiff.Key: DiffStageProgress] = [:]
  /// 誤破棄防止が張りうる直近の見出し（非表示・終了時に O(1) で解除する）。
  weak var guardedHeader: DiffHeaderZone?

  /// 載っている面と面の並びを載せる側（右クリックのメニュー・ファイルを落とす・URL・Esc を受ける pane）。
  weak var surfaceHost: (any TextSurfaceHost)? {
    didSet { stack.host = surfaceHost }
  }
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
  /// 見出しの右クリックのメニューを問う（nil なら出さない）。
  var onHeaderMenu: ((EditorDiff.Key) -> NSMenu?)?
  /// PR のコメントの右クリックのメニューを問う（nil なら出さない）。
  var onCommentMenu: ((PrCommentMenuTarget) -> NSMenu?)?
  /// 操作ガターまたは選択バナーから部分操作が要求された。
  var onStageAction: ((EditorDiff.Key, DiffStageAction) -> Void)?
  /// 変更行選択が変わった。
  var onLineSelectionChange: ((LineSelectionChange) -> Void)?
  /// 境が引かれた（ポインタの位置から出した左の面の幅）・ダブルクリックされた。
  var onDividerDrag: ((CGFloat) -> Void)?
  var onDividerReset: (() -> Void)?
  /// 区画の差分 1 つを手放した（セッションが、新しい側の文書を持ち主が無くなれば閉じる）。
  var onRelease: ((EditorDiff) -> Void)?

  /// 区画 `files`（重ならない）と先頭の絵の区画 `lead` の並び。個別（`files` が 1 つ）は、唯一の区画の差分 1 つをここで作り、
  /// 作れなければ失敗する。面の並びを作れなければ `EditorSurfaceError.noMetalDevice` で失敗する。新しい側の文書の面は、
  /// `documentStack` が引く文書の並びから借りる。
  init(
    shape: Shape, lead: (any EditorDiffLead)? = nil, files: [EditorDiff.Key],
    usesActionGutter: Bool? = nil, surfaces: EditorSurfaces,
    documentStack: @escaping (EditorDocument) -> DocumentStack,
    makeDiff: @escaping (EditorDiff.Key) throws -> EditorDiff
  ) throws {
    precondition(shape == .files || files.count == 1, "個別の差分の並びは区画が 1 つ")
    guard let stack = surfaces.makeStack(.thumbs) else { throw EditorSurfaceError.noMetalDevice }
    let usesGutter = usesActionGutter ?? (files.first?.kind.usesStageGutter ?? false)
    self.shape = shape
    self.lead = shape == .files ? lead : nil
    self.files = files
    self.stack = stack
    self.surfaces = surfaces
    self.makeDiff = makeDiff
    self.documentStack = documentStack
    self.usesActionGutter = usesGutter
    index = Self.positions(of: files)
    layout = StackLayout(divider: Self.makeDivider(usesActionGutter: usesGutter))
    stack.delegate = self
    self.lead?.redraw = { [weak self] in self?.redrawLead() }
    entries.reserveCapacity(files.count)
    for key in files { entries.append(FileEntry(key: key, header: makeHeader(key))) }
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

  // MARK: - 見せる

  /// 見せ方 `mode` と左右の面の幅 `widths` で見せる——用意している差分を見せ、近くの区画を用意し直す。インラインに替わる
  /// ときは、先に変更行選択を対の両側へ広げる（インラインでは対が 1 行になる）。
  func present(_ mode: EditorDiff.Mode, widths: DiffSideSplit.Widths) {
    perform {
      if presented != mode { keyComposer = nil }
      if mode == .inline { joinSelectedPairs() }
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

  /// 見せるのをやめる——変更行選択を解除してバナーの分の補正を位置から戻し、全部の区画の中身を空きにして面を並びから外し
  /// （借りた文書の面は文書の並びへ返す。位置と区画の高さは面の並びに残る）、用意している差分 1 つを見せるのをやめさせる。
  /// 並びは次に本体へ出すときバナーの無い枠に置かれるので、補正を戻しておけば、離れる前に見えていた行がそのまま出る。
  func dismiss() {
    guard presented != nil else { return }
    guardedHeader?.cancelDiscardGuard()
    guardedHeader = nil
    let hadSelection = lineSelection != nil
    lineSelection = nil
    revertSelectionScroll()
    perform {
      presented = nil
      if hadSelection { update() }
    }
    for diff in prepared.values { diff.dismiss() }
    if hadSelection {
      onLineSelectionChange?(.cleared(compensateScroll: false))
    }
  }

  /// 手放す——pane 向けの通知を解き、見せるのをやめ、用意している差分 1 つを全部手放し、面の並びを閉じる。
  func close() {
    onChange = nil
    onFocusChange = nil
    onConfirm = nil
    onHeaderPress = nil
    onHeaderMenu = nil
    onCommentMenu = nil
    onStageAction = nil
    onLineSelectionChange = nil
    onDividerDrag = nil
    onDividerReset = nil
    headerFacts = nil
    lineSelection = nil
    progressCache = [:]
    for writes in commentWrites.values { writes.onBand = nil }
    commentWrites = [:]
    endReveal()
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
    if !on {
      guardedHeader?.cancelDiscardGuard()
      guardedHeader = nil
    }
    lead?.setWatching(on)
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
  /// 手放す。位置は面の並びが、見せた区画か、無ければ見えている先頭の区画を基準に保ち、先頭の区画が抜けていれば隣の区画へ
  /// 寄せる。列の長さに比例する置き直しを 1 回行う。見せていない間にも呼べる（出し直す直前に合わせる）。今の列とは列の順に
  /// 照らし（順が外れた所でだけ識別の表を引く）、残るファイルの状態をそのまま引き継ぐ。
  func setFiles(_ next: [EditorDiff.Key]) {
    guard shape == .files, next != files else { return }
    var clearedSelection = false
    surfaces.transact {
      perform {
        var nextEntries: [FileEntry] = []
        nextEntries.reserveCapacity(next.count)
        var kept = [Bool](repeating: false, count: entries.count)
        var cursor = 0
        for key in next {
          if let previous = position(of: key, from: &cursor) {
            kept[previous] = true
            nextEntries.append(entries[previous])
          } else {
            nextEntries.append(FileEntry(key: key, header: makeHeader(key)))
          }
        }
        for position in entries.indices where !kept[position] {
          if release(entries[position]) { clearedSelection = true }
        }
        files = next
        entries = nextEntries
        index = Self.positions(of: next)
        stack.setSections(sections(), layout: layout)
        update()
      }
      if clearedSelection {
        onLineSelectionChange?(.cleared(compensateScroll: true))
      }
    }
  }

  /// 今の列で識別 `key` のファイルの位置。列のカーソル `cursor` の位置から照らし、同じなら次へ進め、違えば識別の表を引いて、
  /// 見つかった位置の次へ進める。
  private func position(of key: EditorDiff.Key, from cursor: inout Int) -> Int? {
    if cursor < entries.count, entries[cursor].key == key {
      cursor += 1
      return cursor - 1
    }
    guard let found = index[key] else { return nil }
    cursor = found + 1
    return found
  }

  /// 列から抜けたファイル `entry` の状態を手放す（用意した差分 1 つは、区画の置き直しの後に後始末する）。変更行選択を解いたら
  /// true を返す。
  private func release(_ entry: FileEntry) -> Bool {
    let key = entry.key
    if let diff = prepared.removeValue(forKey: key) { pendingDetach.append(diff) }
    entry.header.forget()
    notices[key] = nil
    foldings[key] = nil
    commentWrites.removeValue(forKey: key)?.onBand = nil
    progressCache[key] = nil
    failed.remove(key)
    unsettled.remove(key)
    derivedHeaders.remove(key)
    if revealing == key { revealing = nil }
    if keySection == key { keySection = nil }
    guard lineSelection?.key == key else { return false }
    lineSelection = nil
    return true
  }

  /// ファイルの列 `files`（重ならない）の、識別から位置を引く表。
  private static func positions(of files: [EditorDiff.Key]) -> [EditorDiff.Key: Int] {
    var positions: [EditorDiff.Key: Int] = [:]
    positions.reserveCapacity(files.count)
    for (position, key) in files.enumerated() {
      precondition(positions.updateValue(position, forKey: key) == nil, "ファイルの列は重ならない")
    }
    return positions
  }

  /// 先頭の絵の区画を描き直させる（絵の元が変わった）。
  func redrawLead() {
    if let lead { stack.redrawZone(lead) }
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
      guard stack.visibleSections.contains(where: { $0.base is EditorDiff.Key }) else { return }
      let shown = prepareVisibleSections()
      firstShow = (.now() + EditorDocument.firstColorsWait, shown)
    }
    guard let firstShow else { return }
    for key in firstShow.keys { prepared[key]?.prepareToShow(until: firstShow.deadline) }
  }
}
