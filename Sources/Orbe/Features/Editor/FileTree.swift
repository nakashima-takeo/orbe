import AppKit
import Foundation

/// エクスプローラーのツリー——根の実ファイルの、展開集合・一覧・git status・選択・行内入力。
/// 面が画面に見えている間だけ（`isLive`）根のサービスを握り、離すと監視は止まるが一覧と status の
/// キャッシュは保つ（隠れて戻るたびに空から描き直さない）。
///
/// 一覧は展開したディレクトリだけ遅延で取り、監視の通知で変わったパスの親のうち展開中のものを取り直す。
/// status はツリー自身のキャッシュで、サービスの status が非 nil のときだけ上書きする——握り直した直後の
/// 新しいサービスは git が返るまで nil で、それを写すとバッジが毎回消えて戻る。
/// 展開集合は根からの相対パスの集合で、祖先について閉じている（畳めば配下も外れる）。永続しない。
///
/// 子がフォルダ 1 つだけのフォルダの連なりは 1 行にまとめる（行の組み立ては `FileTree+Rows`）。連なりは「フォルダ → ただ 1 つの
/// 子フォルダ」の覚え（`onlyChild`）から導く。覚えは、一覧を持つフォルダについては一覧から書き、開いていないフォルダについては
/// 根が git の作業ツリーのときだけ裏の先読み（`FileTreeLookahead`）が書く。覚えは調べ直した結果が届くまでの仮の姿で、一覧を
/// 新しく取ったフォルダの開いていない子フォルダは、覚えの有無に依らず調べ直す（先読みしない根では覚えを消す）。
@MainActor @Observable
final class FileTree: RootFilesObserver {
  /// 根（正規形）。
  let root: String
  private(set) var expanded: Set<String> = []
  /// 相対ディレクトリ → 一覧。空文字が根。
  private(set) var entries: [String: [RootFiles.Entry]] = [:]
  private(set) var status: GitStatus?
  /// 開いている文書（仮の文書を含む）の、根からの相対パス → 行の印（×・未保存の丸・ディスクが変わったときの丸）。面が
  /// セッションから作って書く写し。
  private(set) var openMarks: [String: EditorItemListRow.Mark] = [:]
  /// フォルダ（根からの相対）→ ただ 1 つの子フォルダの名前。中身がフォルダ 1 つだけでないフォルダは持たない。
  private(set) var onlyChild: [String: String] = [:]
  /// エクスプローラーの中の入力のフォーカス（絞り込みの欄か、行内入力とその世代）。
  enum ExplorerFocus: Hashable {
    case filter
    case input(generation: Int)
  }

  /// エクスプローラーの中の 2 つの入力のどちらがフォーカスを持つか（無ければ nil）。入力欄が、フォーカスの出入りのたびに写す
  /// （片方からもう片方へ移るときは nil を通る）。絞り込みの欄に入ったら対象の一覧が無いか古ければ取り、欄から出て字が空なら
  /// 一覧を捨てる。
  var explorerFocus: ExplorerFocus? {
    didSet { if explorerFocus != oldValue { explorerFocusDidChange(from: oldValue) } }
  }
  /// エクスプローラーが出ているか（面が見えていて、左の列が開いていて、Files の左の列がエクスプローラー）。面が書く。出し
  /// 直したとき、絞り込み中で対象の一覧が古ければ取り直す。
  var isExplorerShown = false {
    didSet { if isExplorerShown, !oldValue { refreshFilterListIfStale() } }
  }
  /// 絞り込み（字・結果・絞り込みの間の開閉と、裏の仕事）。
  @ObservationIgnored let filter: FileTreeFilter
  struct Selection: Equatable {
    let path: String
    let isDirectory: Bool
  }

  /// 選択表示する行と、その種別（`selectedDirectory` を決める）。種別は選ばせた側が知っているので一緒に持つ——
  /// 一覧のキャッシュから引き直すと、すべて畳んだ後は親の一覧が無く、ディレクトリがファイル扱いになる。
  private(set) var selection: Selection?
  /// 選択表示する行（相対パス）。
  var selected: String? { selection?.path }
  /// 開いている右クリックのメニューの対象（行か、連なりの段のパス。無ければ nil）。面が書く。
  var menuTarget: String?
  /// 行内入力（→ `FileTree+Input`）。非 nil → nil へ落ちることが「入力の終わり」で、理由（Enter・Esc・取り消し・畳む・
  /// 閉じる・cd・名前を変える行が無くなった）を問わず `onInputEnded` を同期に出す。
  var input: InlineInput? {
    didSet { if oldValue != nil, input == nil { onInputEnded?() } }
  }
  @ObservationIgnored var inputGeneration = 0
  /// 行内入力でファイルを作った（呼び手が開く）。
  @ObservationIgnored var onCreated: ((URL) -> Void)?
  /// 行内入力で名前を確定した。改名して、できたかを返す（呼び手がウィンドウに頼む）。
  @ObservationIgnored var onRename: ((PathMove) -> Bool)?
  /// 行内入力が終わった（呼び手が焦点を引き取る）。
  @ObservationIgnored var onInputEnded: (() -> Void)?
  @ObservationIgnored private(set) var files: RootFiles?
  @ObservationIgnored private let lookahead: FileTreeLookahead
  /// 一覧のスクロール位置（送れる範囲に対する比。0 が先頭、1 が末尾）。画面を切り替えて・左の列を閉じて一覧の view が
  /// 作り直されても戻すために、ツリーが覚える。
  @ObservationIgnored var scrollFraction: CGFloat = 0
  /// `scrollFraction` を覚えたときの選択。作り直した一覧は、今の選択がこれと違えば位置を戻さずに選択の行を見せる（隠れて
  /// いる間に選択が替わると、祖先が開いて中身の長さも変わり、覚えた位置は当てにならない）。
  @ObservationIgnored var scrolledSelection: String?

  /// 面が見えている間 true。立てると根のサービスを握って展開中を取り直し、下ろすと離す。
  var isLive = false {
    didSet {
      guard isLive != oldValue else { return }
      if isLive {
        let files = RootFiles.shared(for: root)
        self.files = files
        files.addObserver(self)
        reloadAll()
        if let status = files.status { self.status = status }
        // 見えていなかった間の変化は、通知が届いていない。
        filter.markStale()
        refreshFilterListIfStale()
      } else {
        files?.removeObserver(self)
        files = nil
      }
    }
  }

  init(root: String) {
    self.root = root
    lookahead = FileTreeLookahead(root: root)
    filter = FileTreeFilter(root: root)
  }

  // MARK: - 開閉・選択

  /// 行 `head`（連なりの先頭のフォルダ）を開閉する。開いていなければ連なりの全部を開き（どれも一覧を取る。覚えが古くて
  /// 連なりが途中で切れていれば、取った一覧が正になる）、開いていれば先頭から配下ごと畳む（覚えは残す）。選択は、連なりの
  /// いちばん深いフォルダ。
  func toggle(_ head: String) {
    if filter.shown != nil { return filter.toggle(head) }
    if expanded.contains(deepest(from: head)) {
      collapse(head)
    } else {
      var path = head
      expand(path)
      while let child = onlyChild[path] {
        path = Self.join(path, child)
        expand(path)
      }
    }
    selection = Selection(path: deepest(from: head), isDirectory: true)
  }

  /// 展開をすべて畳む。
  func collapseAll() {
    if filter.shown != nil { return filter.collapseAll() }
    expanded = []
    entries = entries.filter { $0.key.isEmpty }
    input = nil
  }

  /// 文書をアクティブにした。根の下なら祖先を開いてその行を選択表示し、根の外なら選択を外す。
  func reveal(_ url: URL) {
    guard let path = relativePath(of: url) else {
      selection = nil
      return
    }
    revealPath(path, isDirectory: false)
  }

  /// 祖先を開いて `path` を選択表示する。
  func revealPath(_ path: String, isDirectory: Bool) {
    for ancestor in Self.ancestors(of: path) { expand(ancestor) }
    selection = Selection(path: path, isDirectory: isDirectory)
  }

  func expand(_ directory: String) {
    guard !directory.isEmpty else { return }
    expanded.insert(directory)
    if entries[directory] == nil { reload(directory) }
  }

  /// 畳む（配下ごと）。入力行を置くフォルダが畳まれれば入力行は画面から消えるので、入力も終わる。
  private func collapse(_ directory: String) {
    for path in expanded where path == directory || path.hasPrefix(directory + "/") {
      expanded.remove(path)
      entries[path] = nil
    }
    if let input, input.directory == directory || input.directory.hasPrefix(directory + "/") {
      self.input = nil
    }
  }

  /// 開いている印の写しを置き換える（変わったときだけ書く）。
  func setOpenMarks(_ marks: [String: EditorItemListRow.Mark]) {
    if marks != openMarks { openMarks = marks }
  }

  // MARK: - 一覧

  /// 一覧を持つフォルダを全部取り直す（面が見え直した・取りこぼし）。どれも一覧を新しく取ったものとして、開いていない子
  /// フォルダを先読みへ頼む（見えていなかった間の変化は、通知が調べ直していない）。
  private func reloadAll() {
    var lookaheads = Set<String>()
    reload("", fresh: true, lookaheads: &lookaheads)
    for directory in expanded.sorted(by: { $0.count < $1.count }) where expanded.contains(directory)
    {
      reload(directory, fresh: true, lookaheads: &lookaheads)
    }
    requestLookahead(lookaheads)
    endRenameIfRowIsGone()
  }

  /// 一覧を取り直す（ほかの取り直しと先読みを束ねない 1 回）。
  func reload(_ directory: String) {
    var lookaheads = Set<String>()
    reload(directory, fresh: false, lookaheads: &lookaheads)
    requestLookahead(lookaheads)
  }

  /// 一覧を取り直す。読めなければ空として扱い、展開中なら畳む。取り直した親に無くなった展開中の
  /// ディレクトリは配下ごと畳み、その覚えも消す。覚えは一覧から書き、一覧を新しく取った（それまで持っていなかった）か
  /// `fresh` なら、開いていない子フォルダを `lookaheads` へ足す。
  private func reload(_ directory: String, fresh: Bool, lookaheads: inout Set<String>) {
    guard let files else { return }
    let isNew = fresh || entries[directory] == nil
    if let list = try? files.entries(of: url(of: directory)) {
      entries[directory] = list
      let folders = list.filter(\.isDirectory).map { Self.join(directory, $0.name) }
      let present = Set(folders)
      for path in expanded where Self.parent(of: path) == directory && !present.contains(path) {
        collapse(path)
      }
      var memo = onlyChild
      memo[directory] = list.count == 1 && list[0].isDirectory ? list[0].name : nil
      for path in memo.keys where Self.isGone(path, under: directory, present: present) {
        memo[path] = nil
      }
      if memo != onlyChild { onlyChild = memo }
      if isNew { lookaheads.formUnion(present.subtracting(expanded)) }
    } else if directory.isEmpty {
      entries[directory] = []
    } else {
      collapse(directory)
      entries[directory] = nil
    }
  }

  // MARK: - 先読み

  /// `paths`（開いていないフォルダ）の連なりを裏で調べさせる。届いた結果は、今も開いていないフォルダの分だけを覚えへ
  /// 書く（開いたフォルダは一覧が正）。根が git の作業ツリーでなければ調べず、その覚えを消す——調べ直せない覚えを古い形の
  /// まま残さない。git 管理下かの判定の前は何もしない（覚えはそのまま出し、判定が済んだときに扱い直す）。
  private func requestLookahead(_ paths: Set<String>) {
    guard let files, files.isResolved else { return }
    guard files.repo != nil else {
      let stale = paths.filter { onlyChild[$0] != nil && !expanded.contains($0) }
      if !stale.isEmpty { onlyChild = onlyChild.filter { !stale.contains($0.key) } }
      return
    }
    lookahead.request(paths) { [weak self] result in
      guard let self else { return }
      var memo = onlyChild
      for (path, child) in result where !expanded.contains(path) { memo[path] = child }
      if memo != onlyChild { onlyChild = memo }
      endRenameIfRowIsGone()
    }
  }

  // MARK: - 通知

  func rootFiles(_ files: RootFiles, filesDidChange change: RootFiles.Change) {
    switch change {
    case .scanAll: reloadAll()
    case .paths(let changed): refresh(changed.paths.compactMap(relativePath(ofAbsolute:)))
    }
    filterSawChange()
  }

  /// 変わったパス `paths` を含む、一覧を持つフォルダのうちいちばん深いものを求める。パスがその直下なら一覧を取り直し、
  /// そのパスが開いていない子フォルダなら、その連なりを先読みへ頼む。直下でなければ、その一覧の子のうちパスを含むフォルダの
  /// 連なりを先読みへ頼む。`directories` は、ほかに一覧を取り直すフォルダ。
  private func refresh(_ paths: [String], reloading directories: Set<String> = []) {
    var directories = directories
    var direct = Set<String>()
    var lookaheads = Set<String>()
    for path in paths {
      var listed = Self.parent(of: path)
      while !listed.isEmpty, !expanded.contains(listed) { listed = Self.parent(of: listed) }
      let child = Self.child(of: listed, toward: path)
      if child == path {
        directories.insert(listed)
        direct.insert(child)
      } else if !expanded.contains(child) {
        lookaheads.insert(child)
      }
    }
    // 浅い順。親の取り直しで畳まれたディレクトリは取り直さない。
    for directory in directories.sorted(by: { $0.count < $1.count })
    where directory.isEmpty || expanded.contains(directory) {
      reload(directory, fresh: false, lookaheads: &lookaheads)
    }
    for child in direct where !expanded.contains(child) && isListedFolder(child) {
      lookaheads.insert(child)
    }
    requestLookahead(lookaheads)
    endRenameIfRowIsGone()
  }

  // MARK: - 改名と、無くなった項目

  /// `move`（根からの相対）の改名が済んだ。開いているフォルダ・一覧・連なりの覚え・選択・行内入力のパスを移し、親と、
  /// 動いた中の開いているフォルダの一覧を取り直す（一覧の URL は前のパスのまま）。
  func pathsDidMove(_ move: PathMove) {
    func moved(_ path: String) -> String { move.destination(of: path) ?? path }
    let reopened = Set(expanded.compactMap(move.destination(of:)))
    expanded = Set(expanded.map(moved))
    entries = Dictionary(entries.map { (moved($0.key), $0.value) }, uniquingKeysWith: { $1 })
    var memo: [String: String] = [:]
    for (path, child) in onlyChild {
      memo[moved(path)] = Self.name(of: moved(Self.join(path, child)))
    }
    onlyChild = memo
    selection = selection.map { Selection(path: moved($0.path), isDirectory: $0.isDirectory) }
    scrolledSelection = scrolledSelection.map(moved)
    input = input?.moved(by: move)
    refresh([move.from, move.to], reloading: reopened)
    filterSawChange()
  }

  /// `path`（根からの相対）の項目が無くなった。親の一覧を取り直し、それかその中を選んでいれば選択を外す。
  func pathDidDisappear(_ path: String) {
    refresh([path])
    if let selected, selected == path || selected.hasPrefix(path + "/") { selection = nil }
    filterSawChange()
  }

  /// git 管理下かの判定が済んだ。判定の前に先読みを頼めなかった分も含め、一覧に在る開いていないフォルダを全部扱い直す。
  func rootFilesDidResolve(_ files: RootFiles) {
    requestLookahead(listedFolders.subtracting(expanded))
    endRenameIfRowIsGone()
    filterSawChange()
  }

  func rootFilesStatusDidChange(_ files: RootFiles) {
    if let status = files.status { self.status = status }
  }

  func rootFiles(_ files: RootFiles, versionDidChange version: RootFiles.Version) {}

  // MARK: - 絞り込み

  /// 絞り込みの字を置き換える（欄が書く）。空になり、欄にフォーカスも無ければ対象の一覧を捨てる。
  func setFilterText(_ text: String) {
    filter.setText(text, files: files)
    if text.isEmpty, explorerFocus != .filter { filter.discardList() }
  }

  private func explorerFocusDidChange(from old: ExplorerFocus?) {
    if explorerFocus == .filter {
      if filter.isStale, let files { filter.relist(files) }
    } else if old == .filter, !filter.isActive {
      filter.discardList()
    }
  }

  /// 根の下が変わった・git 管理下かの判定が済んだ。絞り込み中でエクスプローラーが出ていれば対象の一覧を取り直し、それ以外は
  /// 「古い」の印だけを立てる。
  private func filterSawChange() {
    if filter.isActive, isExplorerShown, let files {
      filter.relist(files)
    } else {
      filter.markStale()
    }
  }

  private func refreshFilterListIfStale() {
    if filter.isActive, isExplorerShown, filter.isStale, let files { filter.relist(files) }
  }
}
