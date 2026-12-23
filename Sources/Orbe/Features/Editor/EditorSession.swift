import Foundation
import OrbeEditorCore

/// 連（`TabGroup`）1 つが持つ、エディターの中身——選んだ画面、Files の開いている文書の列（今の文書・仮の文書）、Changes と
/// PR の画面ごとに 2 つずつある差分のスロット（Changes は変更タブとグラフタブ、PR は変更ファイルタブとコミットタブ。スロット
/// ごとに保持している一覧と個別を 0〜1 ずつ持つ）と、画面ごとの表示モード。連のタブはどれも同じセッションを見る。本体は画面と
/// その表示モードから導く（→ `body`）。
///
/// 文書は実体の URL ごとに 1 つで、テキスト面 1 つを開いてから閉じるまで対で持つ。持ち主は開いている文書の列と、それを新しい
/// 側に使う Changes の差分の並びの区画（作業ツリー diff）——どちらも手放したら閉じる。同じ文書の本体と diff の新しい側は、同じ面の位置・
/// 選択・undo を共有する。未保存になった文書は列に入る——diff は入れ替わり、閉じる操作を持たないので、人が打った内容は diff の
/// 外（開いている文書の列）に置く。変化は `onChange` 1 本で連へ上がる。
///
/// 列は最近使った順で、先頭が今の文書（`open`・`activate` で今の文書にした文書を先頭へ置く。ほかの口——diff の中で
/// 未保存になった文書・`restore`・`adopt`——が入れる位置は、その口が持つ）。列の中に仮の文書（見るだけの文書）を高々 1 つ
/// 持つ。仮で新しく開くと前の仮の文書を列から外すので、見て回るだけなら列が伸びない。仮の文書は常に未保存でない——未保存に
/// なった瞬間に普通の文書へ戻すので、入れ替えで中身を失わない。普通の文書は仮に戻らない。
///
/// 見せ方（コード表示か整形表示か）は列の項目が持つ——列の中で動けば付いて動き、列から外せば消える（→ `OpenDocument`）。
@MainActor
final class EditorSession {
  let surfaces: EditorSurfaces
  /// 人か制御 API が選んだ画面（選ぶまでは nil）。
  private(set) var chosenScreen: EditorScreen?
  /// 選ぶまでの画面（連が根から決める）。
  private(set) var defaultScreen: EditorScreen
  /// Files の開いている文書の列の項目（最近使った順。先頭が今の文書）。
  private var items: [OpenDocument] = []
  /// Files の開いている文書の列。
  var documents: [EditorDocument] { items.map(\.document) }
  /// Files の仮の文書（列の中の 1 つか nil）。
  private(set) var previewURL: URL?
  /// タブの区分ごとの差分スロット（Changes 変更／グラフ、PR 変更ファイル／コミット）。
  var slots: [DiffSlot: DiffSlotState] = [:]
  /// 画面ごとの今の表示モード（既定は `.primary`）。
  var activeModes: [EditorScreen: DiffMode] = [:]
  /// 文書ごとの持ち物。文書と同寿命（閉じれば捨てる）。
  private var held: [ObjectIdentifier: Held] = [:]
  /// 画面・列・今の文書・仮の文書・diff・未保存の有無・「ディスクが変わった」の有無・文書の状態の字が変わった。
  var onChange: (() -> Void)?
  /// 本体のテキスト面が first responder になった／やめた。
  var onFocusChange: (() -> Void)?

  /// `chosenScreen` は復元した、選んでいた画面。
  init(surfaces: EditorSurfaces, defaultScreen: EditorScreen, chosenScreen: EditorScreen? = nil) {
    self.surfaces = surfaces
    self.defaultScreen = defaultScreen
    self.chosenScreen = chosenScreen
  }

  // MARK: - 画面と本体

  /// 今の画面——選んだ画面、無ければ選ぶまでの画面。
  var screen: EditorScreen { chosenScreen ?? defaultScreen }

  /// 画面を選ぶ（人と制御 API の入口が、開く操作と合わせて呼ぶ。開く操作そのものは画面に触れない）。
  func selectScreen(_ screen: EditorScreen) {
    guard chosenScreen != screen else { return }
    chosenScreen = screen
    onChange?()
  }

  /// 本体——画面の中身。Files は今の文書（見せ方で、文書の並びか整形表示）、Changes と PR は表示モードが指すスロットの個別か保持している一覧（コミットの一覧と
  /// 個別を含む）。無ければ Changes は空、PR は案内。
  var body: EditorBody {
    switch screen {
    case .files: items.first?.body ?? .empty
    case .changes: diffList(on: .changes).map(EditorBody.diff) ?? .empty
    case .pullRequest: diffList(on: .pullRequest).map(EditorBody.diff) ?? .pullRequestNotice
    }
  }

  /// 本体で編集している文書——本体が文書ならその文書（整形表示を含む）、差分の並びならキーの行き先の区画の新しい側の文書（無ければ nil）。
  var editedDocument: EditorDocument? {
    switch body {
    case .document(let shown): shown.document
    case .rendered(let shown): shown.document
    case .diff(let list): list.editedDocument
    case .pullRequestNotice, .empty: nil
    }
  }

  // MARK: - 文書

  /// Files の今の文書（列の先頭）とその実体。
  var activeDocument: EditorDocument? { items.first?.document }
  var activeURL: URL? { activeDocument?.url }

  /// 文書 `document` の git の状態の字（文書の属する根の status から。根の外・git 管理外・変化なしは nil）。
  func badge(of document: EditorDocument) -> GitStatus.Badge? {
    held[ObjectIdentifier(document)]?.link.badge
  }

  /// 持っている文書 `document` の文書の並び（持っていない文書を渡すのは呼び手の誤り）。
  func documentStack(of document: EditorDocument) -> DocumentStack {
    entry(of: document).stack
  }

  /// 列の中の実体 `url` の文書。
  func document(at url: URL) -> EditorDocument? { index(of: url).map { items[$0].document } }

  private func index(of url: URL) -> Int? { items.firstIndex { $0.document.url == url } }

  /// 持っている文書——開いている文書の列と、列に無い、Changes の差分の並び（一覧と個別）の区画の新しい側。
  var heldDocuments: [EditorDocument] {
    documents + diffDocuments.filter { document in !documents.contains { $0 === document } }
  }

  /// 文書 `document` を持っているか（開いている文書の列か、Changes の差分の並び〔一覧と個別〕の区画の新しい側）。
  func holds(_ document: EditorDocument) -> Bool {
    documents.contains { $0 === document } || diffDocuments.contains { $0 === document }
  }

  /// Changes 変更タブの差分の並び（一覧と個別。一覧から先に）。
  private var changesDiffLists: [EditorDiffList] {
    guard let state = slots[.changes] else { return [] }
    return [state.heldList?.list, state.single].compactMap { $0 }
  }

  /// Changes の差分の並び（一覧と個別）が用意している区画の新しい側の文書（重ねない）。
  private var diffDocuments: [EditorDocument] {
    var seen = Set<ObjectIdentifier>()
    return changesDiffLists.flatMap(\.documents).filter {
      seen.insert(ObjectIdentifier($0)).inserted
    }
  }

  /// 閉じれば失われる文書（未保存の列。未保存の文書は必ず列に居る）。
  func documentsToDiscard() -> [EditorDocument] { documents.filter(\.isDirty) }

  /// 永続から戻す。保存の順で列の末尾へ開き（読めないパスは黙って落とす）、`preview` のパスの文書を仮にする（既に未保存なら
  /// 普通の文書にする）。見せ方は既定にする。既に居るものは壊さない——materialize より先に制御 API の `open_file` が文書を開いていれば、その文書の
  /// 開き方と今の文書を保つ。先に文書が無かったときだけ、`active` の文書を先頭（今の文書）へ移す——保存の順が最近使った順で
  /// なかった状態からも、今の文書が先頭で戻る。通知は 1 本にまとめる。
  func restore(paths: [String], active: String, preview: String?) {
    let before = items.count
    let previewURL = preview.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
    for path in paths {
      let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
      guard document(at: url) == nil, let document = try? document(for: url) else { continue }
      items.append(item(document))
      if self.previewURL == nil, url == previewURL { self.previewURL = url }
    }
    guard items.count > before else { return }
    if before == 0 { moveToFront(URL(fileURLWithPath: active).resolvingSymlinksInPath()) }
    settlePreview()
    onChange?()
  }

  /// ファイルを `mode` で開いて今の文書にする。既に開いていれば今の文書にするだけ（`.pinned` なら仮の文書を普通に変える）。
  /// 見せ方は `form`。省けば、既に開いている文書は今の見せ方のまま、新しく列に入る文書は、整形できるなら整形表示。
  /// 仮で新しく開けば、前の仮の文書を列から外す（閉じる＋開くを 1 本の通知で）。文書が Changes の diff のために
  /// 既に開いていればそれを使う。読めない・UTF-8 でなければ文書のエラー、テキスト面を作れなければ
  /// `EditorSurfaceError.noMetalDevice` で失敗し、列・仮の文書は変わらない。文書の識別は symlink を解いた実体のパス——
  /// 保存は一時ファイルの rename なので、リンクのパスへ書くとリンク自体が通常ファイルに置き換わり実体へ届かない。同じ実体を
  /// 別の綴りで開いても文書が割れない。
  @discardableResult
  func open(_ url: URL, as mode: OpenMode, form: DocumentForm? = nil) throws -> EditorDocument {
    let url = url.resolvingSymlinksInPath()
    if let existing = document(at: url) {
      focus(url, as: mode, form: form)
      return existing
    }
    let document = try document(for: url)
    place(document, as: mode, form: form)
    return document
  }

  /// 開いている文書 `url` を今の文書にする（`.pinned` なら仮の文書を普通に、`form` を渡せばその見せ方に変える）。
  private func focus(_ url: URL, as mode: OpenMode, form: DocumentForm? = nil) {
    let pins = mode == .pinned && previewURL == url
    let changesForm = form.map { changeForm(of: url, to: $0) } ?? false
    guard pins || changesForm || activeURL != url else { return }
    if pins { previewURL = nil }
    moveToFront(url)
    onChange?()
  }

  /// 新しい文書を列の先頭へ置いて今の文書にする（仮なら前の仮の文書を列から外す）。未保存の文書は、仮で頼まれても
  /// はじめから普通の文書にする——仮の文書は常に未保存でない。
  private func place(_ document: EditorDocument, as mode: OpenMode, form: DocumentForm?) {
    let mode = document.isDirty ? .pinned : mode
    var replaced: EditorDocument?
    if mode == .preview, let old = previewURL,
      let index = index(of: old)
    {
      replaced = items.remove(at: index).document
    }
    items.insert(item(document, form: form), at: 0)
    if mode == .preview { previewURL = document.url }
    release(replaced)
    onChange?()
  }

  /// 開いている文書 `url` を今の文書にする（列に無ければ何もしない）。
  func activate(_ url: URL) {
    guard document(at: url) != nil else { return }
    focus(url, as: .preview)
  }

  /// 列の文書 `url` を先頭へ移す（列に無ければ何もしない。通知しない）。
  private func moveToFront(_ url: URL) {
    guard let index = index(of: url), index > 0 else { return }
    items.insert(items.remove(at: index), at: 0)
  }

  /// 仮の文書を普通の文書にする（仮でなければ何もしない）。
  func pin(_ url: URL) {
    guard previewURL == url else { return }
    previewURL = nil
    onChange?()
  }

  /// 本体で編集している文書（`editedDocument`）を保存する。force でなければ、ディスクが変わっていれば失敗する
  /// （→ `EditorDocument.save`）。仮の文書は保存しても仮のまま。文書を使わない本体（ステージ済み diff など）では何もしない。
  func saveEdited(force: Bool = false) throws {
    try editedDocument?.save(force: force)
  }

  /// 文書 `url` を列から外す。未保存でも確認しない（確認は呼ぶ側の pane が出す）。今の文書だったなら、1 つ前に使った文書
  /// （列の次の文書）が今の文書になる。Changes の差分の並びの区画が使っていれば文書は生き続ける——ただし未保存のまま外す
  /// （保存しないで閉じる）なら、文書ごと捨て、使っていた区画の差分を同じ対象で作り直す（ディスクの姿から読み直す）。一覧を
  /// 先に作り直す（一覧は区画を手放すだけで、すぐには作らない）ので、個別が作り直すときに、捨てた文書を一覧から拾わない。個別を
  /// 作り直せなければ、個別を閉じる。
  func close(_ url: URL) {
    guard let index = index(of: url) else { return }
    let closed = items.remove(at: index).document
    if previewURL == url { previewURL = nil }
    let users = changesDiffLists.filter { $0.diff(using: closed) != nil }
    if closed.isDirty, !users.isEmpty {
      held[ObjectIdentifier(closed)] = nil
      for list in users {
        guard let diff = list.diff(using: closed), !list.remake(diff.id) else { continue }
        setSingle(nil, in: .changes)
      }
    } else {
      release(closed)
    }
    onChange?()
  }

  /// 列から外した・差分の並びが手放した文書を、もう持ち主（列・Changes の差分の並びの区画）が無ければ閉じる。
  func release(_ document: EditorDocument?) {
    guard let document, !holds(document) else { return }
    held[ObjectIdentifier(document)] = nil
  }

  /// 実体 `url` の文書（開いていればそれ、無ければ読んで面と文書の並びを作って結線する。列に入るのは置いたとき）。
  func document(for url: URL) throws -> EditorDocument {
    if let existing = document(at: url) { return existing }
    if let existing = diffDocuments.first(where: { $0.url == url }) { return existing }
    let contents = try EditorDocument.read(url)
    guard let surface = surfaces.make(), let stack = surfaces.makeStack(.document) else {
      throw EditorSurfaceError.noMetalDevice
    }
    let document = EditorDocument(
      url: url, contents: contents, surface: surface, registry: surfaces.registry)
    own(
      document,
      Held(
        link: DocumentLink(document: document),
        stack: DocumentStack(document: document, stack: stack)))
    return document
  }

  /// 文書の通知をこのセッションへ結び、持ち物を持つ。未保存になった文書が列に無ければ（Changes の差分の中で編集した）、
  /// 列の 2 番目へ普通の文書として足す——直前に触った文書を今の文書のすぐ次に置く（列が空なら先頭で、今の文書になる。画面は
  /// 変えない）。
  private func own(_ document: EditorDocument, _ entry: Held) {
    document.onDirtyChange = { [weak self, weak document] _ in
      guard let self, let document else { return }
      for list in changesDiffLists { list.diff(using: document)?.documentDirtyDidChange() }
      if document.isDirty, !items.contains(where: { $0.document === document }) {
        items.insert(item(document), at: min(1, items.count))
      }
      settlePreview()
      onChange?()
    }
    document.onDiskChange = { [weak self] _ in self?.onChange?() }
    document.onFocusChange = { [weak self] _ in self?.onFocusChange?() }
    entry.link.onBadgeChange = { [weak self] in self?.onChange?() }
    held[ObjectIdentifier(document)] = entry
  }

  /// 仮の文書が未保存なら普通の文書にする（入れ替えで中身を失わない）。
  private func settlePreview() {
    guard let previewURL, document(at: previewURL)?.isDirty == true else { return }
    self.previewURL = nil
  }

  // MARK: - 見せ方

  /// 列の文書 `url` の見せ方（整形できない文書と、列に無い文書は nil）。
  func form(of url: URL) -> DocumentForm? {
    guard surfaces.format(of: url) != nil else { return nil }
    return index(of: url).map { items[$0].form }
  }

  /// 列の文書 `url` の見せ方を `form` にする（列に無い文書には何もしない）。
  func setForm(_ form: DocumentForm, of url: URL) {
    if changeForm(of: url, to: form) { onChange?() }
  }

  private func changeForm(of url: URL, to form: DocumentForm) -> Bool {
    guard let index = index(of: url), items[index].form != form else { return false }
    items[index] = item(items[index].document, form: form)
    return items[index].form == form
  }

  /// 持っている文書 `document` の、列の項目。
  private func item(_ document: EditorDocument, form: DocumentForm? = nil) -> OpenDocument {
    OpenDocument(documentStack(of: document), form: form, surfaces: surfaces)
  }

  // MARK: - 根と連

  /// 連の根が替わった。差分の並びは「その根の Changes・PR」のものなので手放し、選ぶまでの画面を新しい根で決め直す（選んだ画面・文書は保つ）。
  func rootDidChange(defaultScreen: EditorScreen) {
    releaseDiffs()
    self.defaultScreen = defaultScreen
    onChange?()
  }

  /// 別のセッションの開いている文書を、`other` の列の順で自分の列の末尾へ引き取る（cd で連が畳まれたとき）。`other` の差分の並びは手放させる（行き先の
  /// 左の列には出どころの行が無い）。文書は実体ごとに勝ち負けを決める——自分に無ければ結線ごと移す。あれば、`other` の
  /// 文書だけが未保存のときに限り `other` の文書が勝ち、それ以外は自分の文書が勝つ（負けた側は未保存でも捨てる）。列は
  /// `other` の列の順に見て、同じ実体が自分の列にあれば捨て、無ければ末尾へ足す。見せ方は、列に残る項目のものを保つ。仮の文書は自分に仮が無いときだけ仮のまま
  /// 移り、あれば普通の文書になる。足した後、列と Changes の差分の並びの区画の新しい側を勝った文書に揃える。今の文書（列の先頭）は
  /// 自分のものを保ち、自分の列が空だったなら `other` の今の文書になる。画面は変えない。`other` は通知なしに空になり、自分の変化は
  /// 1 本の通知で上げる。本体を見せていた pane は、呼ぶ前に手放しておく。
  func adopt(from other: EditorSession) {
    other.releaseDiffs()
    guard !other.items.isEmpty else { return }
    let winners = settleDocuments(from: other)
    for item in other.items where index(of: item.document.url) == nil {
      items.append(item)
      if item.document.url == other.previewURL, previewURL == nil { previewURL = other.previewURL }
    }
    replaceLosers(with: winners)
    var used = Set(documents.map(ObjectIdentifier.init))
    for document in diffDocuments { used.insert(ObjectIdentifier(document)) }
    held = held.filter { used.contains($0.key) }
    other.items = []
    other.held = [:]
    other.previewURL = nil
    settlePreview()
    for list in changesDiffLists { list.settle() }
    onChange?()
  }

  /// `other` の文書の勝ち負けを実体ごとに決め、移る文書（自分に無いもの・勝ったもの）を持ち物ごと引き取る。戻り値は
  /// 両方にあった実体の勝者。
  private func settleDocuments(from other: EditorSession) -> [URL: EditorDocument] {
    var winners: [URL: EditorDocument] = [:]
    for document in other.documents {
      let entry = other.entry(of: document)
      guard
        let mine = self.document(at: document.url)
          ?? diffDocuments.first(where: { $0.url == document.url })
      else {
        own(document, entry)
        continue
      }
      let theirs = document.isDirty && !mine.isDirty
      winners[document.url] = theirs ? document : mine
      if theirs { own(document, entry) }
    }
    return winners
  }

  /// 列の文書と Changes の差分の並びの区画の新しい側を、その実体の勝者に揃える（列の文書は同じ位置・同じ見せ方で置き換える）。
  private func replaceLosers(with winners: [URL: EditorDocument]) {
    for (index, old) in items.enumerated() {
      guard let winner = winners[old.document.url], winner !== old.document else { continue }
      items[index] = item(winner, form: old.form)
    }
    for list in changesDiffLists { list.replaceDocuments(with: winners) }
  }

  /// 持っている文書 `document` の持ち物。
  private func entry(of document: EditorDocument) -> Held {
    guard let entry = held[ObjectIdentifier(document)] else {
      preconditionFailure("持ち物は、セッションが持っている文書にだけ在る")
    }
    return entry
  }

  /// テキスト面を描く用意を裏で始める（エディター面が初めて見えたとき。何度呼んでもよい）。
  func prepareSurfaces() {
    surfaces.prepare()
  }
}

/// 文書 1 つにつき持つもの——根のサービスとの結線と、文書の並び。
private struct Held {
  let link: DocumentLink
  let stack: DocumentStack
}
