import AppKit
import OrbeEditorCore

/// 骨の操作 → セッション。骨（上のバー・ツリー）の閉包を pane へ結び、pane が連経由でセッションに書く。
extension EditorPaneView {
  func wireShell() {
    shell.open = { [weak self] url, mode in self?.open(url, as: mode) }
    shell.createFile = { [weak self] in
      guard let self else { return }
      beginNew(isDirectory: false, in: tree.selectedDirectory)
    }
    shell.createDirectory = { [weak self] in
      guard let self else { return }
      beginNew(isDirectory: true, in: tree.selectedDirectory)
    }
    shell.collapseAll = { [weak self] in self?.tree.collapseAll() }
    shell.closeDocument = { [weak self] url, frame in self?.closeFromTree(url, markFrame: frame) }
    shell.focusBody = { [weak self] in self?.focusEditor() }
    shell.selectScreen = { [weak self] screen in self?.switchScreen(screen) }
    shell.performFileAction = { [weak self] action in self?.performFileAction(action) }
    shell.toggleSidebar = { [weak self] in self?.toggleSidebar() }
    shell.inlineInputLostFocus = { [weak self] generation in
      self?.inlineInputLostFocus(generation: generation)
    }
    shell.inlineInputMayTakeFocus = { [weak self] in
      guard let self, let window else { return true }
      return window.firstResponder === window || window.firstResponder === self
    }
  }

  func wireTree() {
    tree.onCreated = { [weak self] url in self?.open(url, as: .pinned, form: .code) }
    tree.onRename = { [weak self] move in self?.group?.onRename?(move) ?? false }
    tree.onInputEnded = { [weak self] in self?.inlineInputDidEnd() }
  }

  /// 改名が済んだ（文書は新しい場所に在る）。ツリーと検索結果のパスを移す。
  func pathsDidMove(_ move: PathMove) {
    guard let move = move.relative(to: tree.root) else { return }
    tree.pathsDidMove(move)
    projectSearch.pathsDidMove(move)
  }

  /// `url` の項目がゴミ箱へ移った。
  func pathDidDisappear(_ url: URL) {
    guard let path = tree.relativePath(ofAbsolute: url.path) else { return }
    tree.pathDidDisappear(path)
  }

  /// フォーカスの場所——左の列の一覧か、本体。
  enum FocusPlace {
    case list
    case body
  }

  /// 今のフォーカスの場所。ソース管理パネルか PR のパネルに在るか、一覧のために面が預かっていれば一覧、ほかは本体。
  var focusPlace: FocusPlace {
    focusIsInSourceControl || focusIsInPullRequest || heldListFocus != nil ? .list : .body
  }

  /// 上のバーで画面を選ぶ。選んだ後のフォーカスは、その画面の一覧へ（→ `returnFocus`）。
  func switchScreen(_ screen: EditorScreen) {
    guard let group else { return }
    group.editor.selectScreen(screen)
    returnFocus(to: .list)
  }

  /// フォーカスを場所 `place` へ移す。一覧なら、Changes・PR で左の列を開いていて、今の画面の一覧の状態が「無い」でなければ
  /// 面が預かって一覧へ渡し（→ `holdListFocus`）、一覧が既にフォーカスを持っていれば触らない。それ以外（一覧が無い・本体）
  /// は本体の行き先へ。
  func returnFocus(to place: FocusPlace) {
    let screen = group?.editor.screen ?? .files
    if place == .list, sidebar.isOpen, screen != .files {
      if listHasFocus(screen) { return }
      if listState(of: screen) != .none {
        holdListFocus(for: screen)
        return
      }
    }
    layoutSubtreeIfNeeded()
    focusEditor()
  }

  /// 一覧 `screen` のためにフォーカスを預かる——面自身がフォーカスを持ち、今の入力から作り終えた行があれば一覧へ求め、
  /// まだ作り終えていなければ（前の行が見えていても）作り終えた時点で求める（→ `advanceListFocusHold`）。預かっている
  /// フォーカスは、左の列のそのパネルのフォーカスとして数える（本体が替わっても動かず、パネルが隠れれば本体へ戻る）。
  /// 預かりは、面がフォーカスを手放したとき（一覧が受け取ったときを含む）と、本体へフォーカスを求めたとき
  /// （`focusEditor`・`reclaimSidebarFocus`）に終わる。
  private func holdListFocus(for screen: EditorScreen) {
    window?.makeFirstResponder(self)
    heldListFocus = screen
    advanceListFocusHold()
  }

  /// 預かりを一覧の状態に合わせて進める——行があれば一覧へフォーカスを求め、「無い」と決まれば本体の行き先へ移す。
  func advanceListFocusHold() {
    guard let screen = heldListFocus else { return }
    switch listState(of: screen) {
    case .rows:
      switch screen {
      case .changes: scm.requestListFocus()
      case .pullRequest: pullRequest.requestFocus()
      case .files: break
      }
    case .coming:
      break
    case .none:
      layoutSubtreeIfNeeded()
      focusEditor()
    }
  }

  /// 預かりを終える。一覧への要求が残っていれば取り消す——預かりの外で残った要求は、後で現れた一覧が、人の移した
  /// フォーカスを奪う。
  func endListFocusHold() {
    guard let screen = heldListFocus else { return }
    heldListFocus = nil
    switch screen {
    case .changes: scm.cancelListFocusRequest()
    case .pullRequest: pullRequest.cancelFocusRequest()
    case .files: break
    }
  }

  private func listState(of screen: EditorScreen) -> EditorListState {
    switch screen {
    case .changes: scm.listState
    case .pullRequest: pullRequest.listState
    case .files: .none
    }
  }

  /// 画面 `screen` の一覧が、既にフォーカスを持っている。
  private func listHasFocus(_ screen: EditorScreen) -> Bool {
    guard focusIsInSidebar, heldListFocus == nil else { return false }
    switch screen {
    case .changes: return scm.isListFocused
    case .pullRequest: return pullRequest.isListFocused
    case .files: return false
    }
  }

  /// 左の列を開閉する（上のバーの左端）。閉じるとき、左の列のパネルにあったフォーカスは本体へ移る（→ `sidebarDidChange`）。
  func toggleSidebar() {
    sidebar.setOpen(!sidebar.isOpen)
  }

  /// 骨・リンクから `mode` で開いて Files の画面を選ぶ。読めないときは beep（`open_file` と同じ理由でエラー面は持たない）し、
  /// 画面を選ばない。開けたら `target` の所を見せる（→ `revealOpened`）。`form` は開くときの見せ方（→ `EditorSession.open`）。
  func open(
    _ url: URL, as mode: EditorSession.OpenMode, form: DocumentForm? = nil,
    at target: DocumentTarget? = nil
  ) {
    guard let group else { return }
    let document: EditorDocument
    do {
      document = try group.editor.open(url, as: mode, form: form, countsAsOpened: true)
    } catch {
      NSSound.beep()
      return
    }
    group.editor.selectScreen(.files)
    revealOpened(document, at: target)
  }

  /// 開いた文書のツリーの行を選択し、`target` の所を見せて、焦点を面へ移す。人が指した行はコード表示に替えて見せ、見出しは
  /// 整形表示に替えて見せる。Orbe が補った行は、今の見せ方のまま見せる。
  func revealOpened(_ document: EditorDocument, at target: DocumentTarget?) {
    tree.reveal(document.url)
    switch target {
    case .pointed(let lines):
      group?.editor.setForm(.code, of: document.url)
      reveal(lines, in: document)
    case .suggested(let lines):
      reveal(lines, in: document)
    case .heading(let heading):
      group?.editor.setForm(.rendered, of: document.url)
      rendered?.reveal(heading: heading)
    case nil: break
    }
    focusEditor()
  }

  /// 本体に出ている文書の行 `lines` を見せる。コード表示なら、配置を確定させてから選択し（1 行ならカーソルを置く）、中央へ送る。
  /// 整形表示なら、始まりの行を上端に置く。
  private func reveal(_ lines: UntrustedLink.LineTarget, in document: EditorDocument) {
    let range = Self.selectionRange(for: lines, in: document.text)
    if let rendered { return rendered.reveal(ReadingPosition(offset: range.location)) }
    layoutSubtreeIfNeeded()
    document.surface.selectedRange = range
    document.surface.reveal(range, policy: .center)
  }

  /// 行指定（1 起算）を本文の UTF-16 選択区間へ変換する（文書行数を超える番号は最終行へ丸める）。
  static func selectionRange(for lines: UntrustedLink.LineTarget, in text: TextRope) -> NSRange {
    let maxRow = max(0, text.lineCount - 1)
    switch lines {
    case .line(let line):
      let row = min(max(0, line - 1), maxRow)
      return NSRange(location: text.lineStart(row), length: 0)
    case .range(let range):
      let startRow = min(max(0, range.lowerBound - 1), maxRow)
      let endRow = min(max(0, range.upperBound - 1), maxRow)
      let start = text.lineStart(startRow)
      let end = NSMaxRange(text.contentRange(ofRow: endRow))
      return NSRange(location: start, length: max(0, end - start))
    }
  }

  /// 開いている文書 `url` を今の文書にして Files の画面を選び、ツリーでその行を選択して焦点を本文へ移す（開いている文書の
  /// 列に無ければ何もしない）。
  func activate(_ url: URL) {
    guard let group, group.editor.document(at: url) != nil else { return }
    group.editor.activate(url)
    group.editor.selectScreen(.files)
    tree.reveal(url)
    focusEditor()
  }

  /// 開いている文書 `urls` をまとめて閉じる。未保存の文書があれば必ず、その数を添えた確認を 1 回だけ sheet で出し、保存／
  /// 保存しないで閉じる（保存が外部変更などで 1 つでも失敗すれば、1 つも閉じない）。応答が返るまでに列から消えた文書は
  /// 対象から外す。
  func requestClose(_ urls: [URL]) {
    guard let group else { return }
    let documents = urls.compactMap(group.editor.document(at:))
    let unsaved = documents.filter(\.isDirty).count
    guard unsaved > 0, let window else {
      group.editor.close(urls)
      return
    }
    let alert = UnsavedGate.alert(count: unsaved, language: localization.language)
    alert.beginSheetModal(for: window) { [weak self] response in
      guard let group = self?.group else { return }
      let open = documents.filter { group.editor.document(at: $0.url) === $0 }
      guard UnsavedGate.proceed(response, discarding: open.filter(\.isDirty)) else { return }
      group.editor.close(open.map(\.url))
    }
  }

  /// ツリーの開いている行の × で文書 `url` を閉じる。押した × の枠（左の列の host の座標）に押し続けの守り
  /// （`RowListPressGuard`。左の列の一覧の部品の押下と同じ守り）を張る——ポインタがその枠の中に居る間、枠の中の押下は、その
  /// 文書がまだ開いていて × が在るときだけ × へ通す。閉じた後は行が残って × だけが消えるので、続けた押下（ダブルクリックの
  /// 2 回目・連打）が行に落ちて、閉じた文書を開き直したり普通の文書にしたり、送られて来た別の行を開いたりしない。
  func closeFromTree(_ url: URL, markFrame: CGRect) {
    treeMarkPressGuard?.end()
    treeMarkPressGuard = nil
    if let window, let path = tree.relativePath(of: url) {
      treeMarkPressGuard = RowListPressGuard(
        window: window, frame: sideHost.convert(markFrame, to: nil)
      ) { [weak self] _ in self?.tree.openMarks[path] != nil }
    }
    requestClose([url])
  }

  /// `directory`（根からの相対。根は空）の直下に作る行内入力を出す。読めない挿し先は、焦点を動かさずに beep して拒否する。
  /// 出す前に pane 自身を first responder にする——入力欄は、焦点を面が持っている（窓か面自身）ときだけ取る
  /// （`inlineInputMayTakeFocus`）。続けて出したときは前の入力欄がここで焦点を手放し、新しい行が「面が持っている」と
  /// 見て取る。
  func beginNew(isDirectory: Bool, in directory: String) {
    guard tree.canRead(directory) else { return NSSound.beep() }
    window?.makeFirstResponder(self)
    tree.beginNew(isDirectory: isDirectory, in: directory)
  }

  /// `path`（根からの相対）の名前を変える行内入力を出す。拒否と焦点の扱いは `beginNew` と同じ。
  func beginRename(_ path: String, isDirectory: Bool) {
    guard tree.canRead(FileTree.parent(of: path)) else { return NSSound.beep() }
    window?.makeFirstResponder(self)
    tree.beginRename(path, isDirectory: isDirectory)
  }

  /// 行内入力が焦点を失った（入力欄が手放したか、預かっていた面が明け渡した）。行き先はまだ決まっていないので、次のターンに
  /// 判定する（`settleInlineInputFocus`）。判定は、続けて動いても最後の居場所で 1 度だけ行う——知らせごとに判定すると、
  /// 1 つ目で面が預かった焦点を、2 つ目が「面自身へ移った」と取り違えて入力を取り消す。
  func inlineInputLostFocus(generation: Int) {
    let isScheduled = inlineInputFocusCheck != nil
    inlineInputFocusCheck = generation
    guard !isScheduled else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, let generation = inlineInputFocusCheck else { return }
      inlineInputFocusCheck = nil
      settleInlineInputFocus(generation: generation)
    }
  }

  /// 失った焦点の行き先で、行内入力の扱いを決める。別の view（端末・テキスト面・面自身）へ移ったなら取り消し＝入力の終わり。
  /// 窓へ落ちたなら人の操作ではない（容器が行を捨てた）ので、入力は生かしたまま焦点を面が預かる——行が戻れば入力欄が取り直し、
  /// 預かっている間に面が焦点を外へ明け渡せば、`resignFirstResponder` から同じ判定を通る。入力欄が取り直していれば
  /// （エクスプローラーのフォーカスの値で見る）取り消さない。
  private func settleInlineInputFocus(generation: Int) {
    guard let window, tree.input?.generation == generation else { return }
    if window.firstResponder === window {
      window.makeFirstResponder(self)
      return
    }
    guard tree.explorerFocus != .input(generation: generation) else { return }
    tree.cancelInput(generation)
  }

  /// 行内入力が終わった（状態が落ちた。Enter・Esc・取り消し・すべて折りたたむ・入力行を置くフォルダを畳む・
  /// 左の列を閉じる・cd・名前を変える行が無くなった）。
  func inlineInputDidEnd() {
    // 入力の途中で絞り込みの欄を押して終わったなら、焦点は欄に残す。
    guard tree.explorerFocus != .filter else { return }
    reclaimSidebarFocus()
  }

  /// 左の列の中の焦点が行き場を失った（行内入力が終わった・検索パネルが隠れた）。焦点がまだ左の列（左の列の host
  /// 配下）か面自身（`beginNew` が停めた・預かっている）か窓に居れば、その場で面の行き先へ移す。別の view へ移って
  /// 終わったなら（端末をクリックして抜けた）そこに居るので触らない。
  func reclaimSidebarFocus() {
    endListFocusHold()
    guard let window else { return }
    let responder = window.firstResponder
    let strayed =
      responder === window || responder === self
      || (responder as? NSView)?.isDescendant(of: sideHost) == true
    if strayed { window.makeFirstResponder(focusTarget) }
  }

  /// 本体の行き先へフォーカスを移す。一覧のための預かりはここで終わる（本体が文字だけの表示なら行き先は面自身で、面は
  /// フォーカスを手放さない）。
  func focusEditor() {
    endListFocusHold()
    window?.makeFirstResponder(focusTarget)
  }
}
