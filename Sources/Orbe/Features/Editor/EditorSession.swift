import Foundation
import OrbeEditorCore

/// 連（`TabGroup`）1 つが持つ、エディターの中身——選んだ画面、Files の開いている文書の列（今の文書・仮の文書）、Changes と
/// PR の画面ごとに 2 つずつある差分のスロット（Changes は変更タブとグラフタブ、PR は変更ファイルタブとコミットタブ。スロット
/// ごとに保持している一覧と個別を 0〜1 ずつ持つ）と、画面ごとの表示モード。連のタブはどれも同じセッションを見る。本体は画面と
/// その表示モードから導く（→ `body`）。
///
/// 文書は実体の URL ごとに 1 つで（→ `locate`）、テキスト面 1 つを開いてから閉じるまで対で持つ。持ち主は開いている文書の
/// 列と、それを新しい側に使う Changes の差分の並びの区画（作業ツリー diff）——どちらも手放したら閉じる。同じ文書の本体と
/// diff の新しい側は、同じ面の位置・選択・undo を共有する。未保存になった文書は列に入る——diff は入れ替わり、閉じる操作を
/// 持たないので、人が打った内容は diff の外（開いている文書の列）に置く。変化は `onChange` 1 本で連へ上がる。
///
/// 列は最近使った順で、先頭が今の文書（`open`・`activate` で今の文書にした文書を先頭へ置く。ほかの口——diff の中で
/// 未保存になった文書・`restore`・`adopt`——が入れる位置は、その口が持つ）。列の中に仮の文書（見るだけの文書）を高々 1 つ
/// 持つ。仮で新しく開くと前の仮の文書を列から外すので、見て回るだけなら列が伸びない。仮の文書は常に未保存でない——未保存に
/// なった瞬間に普通の文書へ戻すので、入れ替えで中身を失わない。普通の文書は仮に戻らない。
///
/// 見せ方（コード表示か整形表示か）と、取得してよい外部の画像は、列の項目が持つ——列の中で動けば付いて動き、列から外せば消える
/// （→ `OpenDocument`）。
@MainActor
final class EditorSession {
  let surfaces: EditorSurfaces
  /// 連の根（nil は連に属さないセッション）。
  private(set) var root: String?
  /// 人か制御 API が選んだ画面（選ぶまでは nil）。
  private(set) var chosenScreen: EditorScreen?
  /// 選ぶまでの画面（連が根から決める）。
  private(set) var defaultScreen: EditorScreen
  /// Files の開いている文書の列の項目（最近使った順。先頭が今の文書）。
  private(set) var items: [OpenDocument] = []
  /// Files の開いている文書の列。
  var documents: [EditorDocument] { items.map(\.document) }
  /// Files の仮の文書（列の中の 1 つか nil）。
  private var previewDocument: EditorDocument?
  var previewURL: URL? { previewDocument?.url }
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
  init(
    surfaces: EditorSurfaces, root: String? = nil, defaultScreen: EditorScreen,
    chosenScreen: EditorScreen? = nil
  ) {
    self.surfaces = surfaces
    self.root = root
    self.defaultScreen = defaultScreen
    self.chosenScreen = chosenScreen
  }

  // MARK: - 画面

  /// 今の画面——選んだ画面、無ければ選ぶまでの画面。
  var screen: EditorScreen { chosenScreen ?? defaultScreen }

  /// 画面を選ぶ（人と制御 API の入口が、開く操作と合わせて呼ぶ。開く操作そのものは画面に触れない）。
  func selectScreen(_ screen: EditorScreen) {
    guard chosenScreen != screen else { return }
    chosenScreen = screen
    onChange?()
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

  /// 閉じれば失われる文書（未保存の列。未保存の文書は必ず列に居る）。
  func documentsToDiscard() -> [EditorDocument] { documents.filter(\.isDirty) }

  /// 永続から戻す。保存の順で列の末尾へ開き（読めないパスは黙って落とす）、`preview` のパスの文書を仮にする（既に未保存なら
  /// 普通の文書にする）。見せ方は既定にし、開いたものとして数える（既に居る文書も。→ `RemoteImages`）。既に居るものは壊さない——materialize より
  /// 先に制御 API の `open_file` が文書を開いていれば、その文書の開き方と今の文書を保つ。先に文書が無かったときだけ、`active` の文書を
  /// 先頭（今の文書）へ移す——保存の順が最近使った順でなかった状態からも、今の文書が先頭で戻る。通知は 1 本にまとめる。
  func restore(paths: [String], active: String, preview: String?) {
    let before = items.count
    let previewURL = preview.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
    for path in paths {
      let url = locate(URL(fileURLWithPath: path))
      if index(of: url) == nil, let document = try? document(for: url) {
        items.append(item(document))
        if previewDocument == nil, url == previewURL { previewDocument = document }
      }
      if let index = index(of: url) { items[index].countAsOpened() }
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
  /// 別の綴りで開いても文書が 2 つに分かれない。`countsAsOpened` は、開いたものとして数えるか——初めて数えるときは、今の本文に
  /// 書かれた外部の画像を、押さなくても取得してよいことにする（→ `RemoteImages`）。
  @discardableResult
  func open(
    _ url: URL, as mode: OpenMode, form: DocumentForm? = nil, countsAsOpened: Bool = false
  ) throws -> EditorDocument {
    let url = locate(url)
    let existing = items.first { $0.document.url == url }
    let item = try existing ?? self.item(document(for: url), form: form)
    if countsAsOpened { item.countAsOpened() }
    if existing == nil { place(item, as: mode) } else { focus(url, as: mode, form: form) }
    return item.document
  }

  /// 開いている文書 `url` を今の文書にする（`.pinned` なら仮の文書を普通に、`form` を渡せばその見せ方に変える）。
  private func focus(_ url: URL, as mode: OpenMode, form: DocumentForm? = nil) {
    let pins = mode == .pinned && previewURL == url
    let changesForm = form.map { changeForm(of: url, to: $0) } ?? false
    guard pins || changesForm || activeURL != url else { return }
    if pins { previewDocument = nil }
    moveToFront(url)
    onChange?()
  }

  /// 新しい文書を列の先頭へ置いて今の文書にする（仮なら前の仮の文書を列から外す）。未保存の文書は、仮で頼まれても
  /// はじめから普通の文書にする——仮の文書は常に未保存でない。
  private func place(_ item: OpenDocument, as mode: OpenMode) {
    let mode = item.document.isDirty ? .pinned : mode
    var replaced: EditorDocument?
    if mode == .preview, let old = previewDocument,
      let index = items.firstIndex(where: { $0.document === old })
    {
      replaced = items.remove(at: index).document
    }
    items.insert(item, at: 0)
    if mode == .preview { previewDocument = item.document }
    release(replaced)
    onChange?()
  }

  /// 人が、開いている文書 `url` を一覧で選んだ。今の文書にする（列に無ければ何もしない）。
  func activate(_ url: URL) {
    guard let index = index(of: url) else { return }
    items[index].countAsOpened()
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
    previewDocument = nil
    onChange?()
  }

  /// 文書 `urls` を列から外す（列に無いものは飛ばす）。未保存でも確認しない（確認は呼ぶ側の pane が出す）。今の文書が
  /// 外れたなら、残りのうち最後に使った文書（列の先頭）が今の文書になる。全部を外してから文書を手放すので、途中の文書は今の
  /// 文書にならず、変わった知らせも 1 回だけ出る。
  func close(_ urls: [URL]) {
    let closing = Set(urls)
    let closed = documents.filter { closing.contains($0.url) }
    guard !closed.isEmpty else { return }
    remove(closed)
    for document in closed { discard(document) }
    onChange?()
  }

  /// 文書 `closed` を列から外す（手放さない。通知しない）。
  func remove(_ closed: [EditorDocument]) {
    let ids = Set(closed.map(ObjectIdentifier.init))
    items.removeAll { ids.contains(ObjectIdentifier($0.document)) }
    if let previewDocument, ids.contains(ObjectIdentifier(previewDocument)) {
      self.previewDocument = nil
    }
  }

  /// 列から外した文書を手放す。Changes の差分の並びの区画が使っていれば文書は生き続ける——ただし未保存のまま外した
  /// （保存しないで閉じる）なら、文書ごと捨て、使っていた区画の差分を作り直す。
  private func discard(_ closed: EditorDocument) {
    guard closed.isDirty, changesDiffLists.contains(where: { $0.diff(using: closed) != nil })
    else { return release(closed) }
    held[ObjectIdentifier(closed)] = nil
    remakeDiffs(using: closed)
  }

  /// 持っている文書 `document` の場所を `url` へ替え、根のサービスとの結線を作り直す（通知しない）。前の結線は、新しい結線を
  /// 作った後に放す——根のサービスが一度消えて作り直されることがない。見せ方は保つ（整形できない種類になればコード表示）。
  func relocate(_ document: EditorDocument, to url: URL) {
    let stack = entry(of: document).stack
    document.move(to: url)
    own(document, Held(link: DocumentLink(document: document), stack: stack))
    guard let index = items.firstIndex(where: { $0.document === document }) else { return }
    items[index] = items[index].moved(surfaces: surfaces)
  }

  /// 列から外した・差分の並びが手放した文書を、もう持ち主（列・Changes の差分の並びの区画）が無ければ閉じる。
  func release(_ document: EditorDocument?) {
    guard let document, !holds(document) else { return }
    held[ObjectIdentifier(document)] = nil
  }

  /// `url` の実体の文書（開いていればそれ、無ければ読んで面と文書の並びを作って結線する。列に入るのは置いたとき）。
  func document(for url: URL) throws -> EditorDocument {
    let url = locate(url)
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
    document.mayRecreateFolders = { [weak self, weak link = entry.link] in
      guard let self, let link else { return false }
      return mayRecreateFolders(of: link)
    }
    entry.link.onBadgeChange = { [weak self] in self?.onChange?() }
    held[ObjectIdentifier(document)] = entry
  }

  /// 仮の文書が未保存なら普通の文書にする（入れ替えで中身を失わない）。
  private func settlePreview() {
    if previewDocument?.isDirty == true { previewDocument = nil }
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
    items[index] = items[index].replacing(form: form, surfaces: surfaces)
    return items[index].form == form
  }

  /// 持っている文書 `document` の、列の新しい項目。
  private func item(_ document: EditorDocument, form: DocumentForm? = nil) -> OpenDocument {
    OpenDocument(
      documentStack(of: document), form: form, remoteImages: RemoteImages(), surfaces: surfaces)
  }

  // MARK: - 根と連

  /// 連の根が `root` に替わった。差分の並びは「その根の Changes・PR」のものなので手放し、選ぶまでの画面を新しい根で決め直す（選んだ画面・文書は保つ）。
  func rootDidChange(to root: String, defaultScreen: EditorScreen) {
    self.root = root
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
    for document in other.documents { locate(other.locate(document.url)) }
    let winners = settleDocuments(from: other)
    for item in other.items where index(of: item.document.url) == nil {
      items.append(item)
      if item.document === other.previewDocument, previewDocument == nil {
        previewDocument = item.document
      }
    }
    replaceLosers(with: winners)
    var used = Set(documents.map(ObjectIdentifier.init))
    for document in diffDocuments { used.insert(ObjectIdentifier(document)) }
    held = held.filter { used.contains($0.key) }
    other.items = []
    other.held = [:]
    other.previewDocument = nil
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

  /// 列の文書と Changes の差分の並びの区画の新しい側を、その実体の勝者に揃える（列の文書は同じ位置・同じ見せ方で
  /// 置き換える。負けた文書が仮の文書なら、勝者が仮を引き継ぐ）。
  private func replaceLosers(with winners: [URL: EditorDocument]) {
    for (index, old) in items.enumerated() {
      guard let winner = winners[old.document.url], winner !== old.document else { continue }
      items[index] = old.replacing(stack: documentStack(of: winner), surfaces: surfaces)
      if old.document === previewDocument { previewDocument = winner }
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
