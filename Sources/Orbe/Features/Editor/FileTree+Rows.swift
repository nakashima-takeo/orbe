import Foundation

/// 行の組み立て。描画用に、根の直下から深さ優先で平坦にする（閉じたディレクトリの配下は出ない）。子がフォルダ 1 つだけの
/// フォルダの連なりは、覚え（`onlyChild`）をたどって 1 行にまとめる。行は覚えだけを読み、ディスクには触れない。
extension FileTree {
  enum RowKind: Equatable {
    case directory(isExpanded: Bool)
    /// `url` はそのファイル（開く・閉じるの宛先）。`mark` は開いている文書の印（開いていなければ nil）。
    case file(url: URL, badge: GitStatus.Badge?, mark: EditorItemListRow.Mark?)
    /// 行内入力。`isExpanded` と `badge` は、入れ替わった元の行の開閉と git の状態の字（新しく作る行では、閉じていて字が無い）。
    /// 世代は `InlineInput.generation`。
    case input(isDirectory: Bool, isExpanded: Bool, badge: GitStatus.Badge?, generation: Int)
  }

  struct Row: Identifiable, Equatable {
    /// 行の同一性。フォルダの行は連なりの先頭のフォルダのパス（先読みの結果が届いても、途中に子が増えても替わらない）。
    let id: String
    let depth: Int
    /// 名前の最後の段（行内入力の行では、アイコンを決める元の行の名前。新しく作る行は空）。
    let name: String
    /// 連なりの段のパス（先頭からいちばん深いフォルダまで。連なりでなければ空）。
    let chain: [String]
    let kind: RowKind
    /// 選択がこの行（連なりなら、そのどれか）。
    let isSelected: Bool
    /// 選択の行か、その祖先のフォルダの行（字下げの線を accent にする）。
    let isOnSelectionPath: Bool
  }

  /// `head` から覚えをたどった、連なりのいちばん深いフォルダ。
  func deepest(from head: String) -> String {
    var path = head
    while let child = onlyChild[path] { path = Self.join(path, child) }
    return path
  }

  /// 入力行の `Row.id`。NUL はファイル名に入らないので実ファイルの行と衝突しない。
  static func inputRowID(_ input: InlineInput) -> String { "\0input:\(input.generation)" }

  /// 選択のあるフォルダ——選択がフォルダなら、その連なりのいちばん深いフォルダ。ファイルならその親。無ければ根。
  var selectedDirectory: String {
    guard let selection else { return "" }
    return selection.isDirectory ? deepest(from: selection.path) : Self.parent(of: selection.path)
  }

  /// 選択を含む行の同一性（選択が連なりの途中か、いちばん深いフォルダなら、その連なりの先頭）。選択が無ければ nil。
  var selectedRowID: String? {
    guard let selection else { return nil }
    guard selection.isDirectory else { return selection.path }
    var head = selection.path
    while !head.isEmpty {
      let parent = Self.parent(of: head)
      guard !parent.isEmpty, onlyChild[parent] == Self.name(of: head) else { break }
      head = parent
    }
    return head
  }

  /// 行の入力。絞り込んでいないときはディスクの一覧と覚えと展開集合、絞り込み中は届いた結果と、絞り込みの間に畳んだ集合。
  private struct RowSource {
    let children: [String: [RootFiles.Entry]]
    let onlyChild: [String: String]
    let isExpanded: (String) -> Bool
    let input: InlineInput?

    /// 新しく作る入力行の挿し先。
    var insertion: String? {
      if case .create(let directory) = input?.purpose { return directory }
      return nil
    }
  }

  var rows: [Row] {
    var out: [Row] = []
    let source: RowSource
    if let result = filter.shown {
      let collapsed = filter.collapsed
      source = RowSource(
        children: result.children, onlyChild: result.onlyChild,
        isExpanded: { !collapsed.contains($0) }, input: nil)
    } else {
      let expanded = self.expanded
      source = RowSource(
        children: entries, onlyChild: onlyChild, isExpanded: expanded.contains, input: input)
    }
    append(directory: "", depth: 0, source: source, into: &out)
    return out
  }

  /// 一覧は名前順（→ `RootFiles.entries`）。ツリーではディレクトリを先に並べる（VS Code の慣習）。
  private static func directoriesFirst(_ list: [RootFiles.Entry]) -> [RootFiles.Entry] {
    list.filter(\.isDirectory) + list.filter { !$0.isDirectory }
  }

  private func append(
    directory: String, depth: Int, source: RowSource, into out: inout [Row]
  ) {
    if let input = source.input, source.insertion == directory {
      out.append(Self.row(input, depth: depth, name: "", isExpanded: false, badge: nil))
    }
    for entry in Self.directoriesFirst(source.children[directory] ?? []) {
      let path = Self.join(directory, entry.name)
      let onPath = isOnSelectionPath(path)
      guard entry.isDirectory else {
        if let input = source.input, input.renamedPath == path {
          out.append(
            Self.row(
              input, depth: depth, name: entry.name, isExpanded: false,
              badge: status?.badge(of: path)))
          continue
        }
        out.append(
          Row(
            id: path, depth: depth, name: entry.name, chain: [],
            kind: .file(url: entry.url, badge: status?.badge(of: path), mark: openMarks[path]),
            isSelected: selected == path,
            isOnSelectionPath: onPath))
        continue
      }
      // 連なりでないフォルダ（ほとんどの行）は、連なりの列を作らず、一覧の名前をそのまま使う。
      let chain = chain(from: path, source)
      let deepest = chain.last ?? path
      let isExpanded = source.isExpanded(deepest)
      let name = chain.isEmpty ? entry.name : Self.name(of: deepest)
      let holds = { (target: String) in chain.isEmpty ? target == path : chain.contains(target) }
      if let input = source.input, input.renamedPath.map(holds) == true {
        out.append(
          Self.row(input, depth: depth, name: name, isExpanded: isExpanded, badge: nil))
      } else {
        out.append(
          Row(
            id: path, depth: depth, name: name, chain: chain,
            kind: .directory(isExpanded: isExpanded),
            isSelected: selected.map(holds) ?? false, isOnSelectionPath: onPath))
      }
      if isExpanded { append(directory: deepest, depth: depth + 1, source: source, into: &out) }
    }
  }

  /// 行内入力の行。
  private static func row(
    _ input: InlineInput, depth: Int, name: String, isExpanded: Bool, badge: GitStatus.Badge?
  ) -> Row {
    Row(
      id: inputRowID(input), depth: depth, name: name, chain: [],
      kind: .input(
        isDirectory: input.isDirectory, isExpanded: isExpanded, badge: badge,
        generation: input.generation),
      isSelected: false, isOnSelectionPath: false)
  }

  /// `head` から覚えをたどった連なり（先頭からいちばん深いフォルダまで）。連なりでなければ空。行内入力の挿し先で止める（入力行
  /// はその中身）。
  private func chain(from head: String, _ source: RowSource) -> [String] {
    guard head != source.insertion, source.onlyChild[head] != nil else { return [] }
    var chain = [head]
    var path = head
    while path != source.insertion, let child = source.onlyChild[path] {
      path = Self.join(path, child)
      chain.append(path)
    }
    return chain
  }

  private func isOnSelectionPath(_ path: String) -> Bool {
    guard let selected else { return false }
    return selected == path || selected.hasPrefix(path + "/")
  }
}
