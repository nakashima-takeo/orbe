import Foundation
import OrbeEditorCore

/// 結果の平らな行（まとまりの見出しと一致の 2 種）と、選択・折りたたみ・キーボードの移動。行は結果か折りたたみが変わる
/// たびに数え直し、面は番号で引いて読むだけ（エクスプローラーのツリーと同じ分担）。行は最大で約 2 万になるので、行の列は
/// 作らず、まとまりの見出しの位置の表から番号で引く——結果が届くたびの手間はまとまりの数に比例し、一致の数に依らない。
///
/// 選択は位置で持つ（`Anchor`）——行の番号は編集・取り直し・開いた文書への写し替えで一致が落ちるとずれるので、番号で持つと
/// 別の一致を指す。選んだ一致が落ちたら、その位置の直前にいる扱いになり（行は選ばない）、F4 / ⇧F4 はそこから次・前へ進む。
/// 見せる選択（`selection`）は行を作り直すたびに位置から導く。
extension ProjectSearch {
  /// 行の同一性。見出しは `match` が nil。
  struct RowID: Hashable {
    let path: String
    let match: Int?
  }

  enum Row {
    case file(SearchFileMatches, isCollapsed: Bool)
    case match(path: String, index: Int, SearchMatch)

    var id: RowID {
      switch self {
      case .file(let file, _): RowID(path: file.path, match: nil)
      case .match(let path, let index, _): RowID(path: path, match: index)
      }
    }
  }

  /// 一致の位置——開いている文書のまとまりは文書の区間の位置（編集に合わせてずらす）、ディスクのまとまりは行と行の中の位置。
  enum MatchPosition: Equatable {
    case offset(Int)
    case line(Int, column: Int)
  }

  /// 選択の実体。
  enum Anchor: Equatable {
    case file(String)
    case match(String, MatchPosition)
    /// 選んでいた一致が落ちた位置の直前。
    case gap(String, MatchPosition)

    var path: String {
      switch self {
      case .file(let path), .match(let path, _), .gap(let path, _): path
      }
    }

    func moved(to path: String) -> Anchor {
      switch self {
      case .file: .file(path)
      case .match(_, let position): .match(path, position)
      case .gap(_, let position): .gap(path, position)
      }
    }
  }

  /// 平らな行を数え直す（まとまりの見出しの位置の表と行の数）。
  func indexRows() {
    var starts: [Int] = []
    starts.reserveCapacity(results.files.count)
    var count = 0
    for file in results.files {
      starts.append(count)
      count += collapsed.contains(file.path) ? 1 : 1 + file.count
    }
    fileRowStarts = starts
    rowCount = count
    rowsVersion &+= 1
    reanchor()
  }

  /// `index` 番目の行（`0..<rowCount`）。
  func row(at index: Int) -> Row {
    let file = fileIndex(ofRow: index)
    let matches = results.files[file]
    let offset = index - fileRowStarts[file]
    guard offset > 0 else {
      return .file(matches, isCollapsed: collapsed.contains(matches.path))
    }
    return .match(path: matches.path, index: offset - 1, matches.matches[offset - 1])
  }

  /// `index` 番目の行が属するまとまり（見出しの位置が `index` 以下の最後のもの）。
  private func fileIndex(ofRow index: Int) -> Int {
    var low = 0
    var high = fileRowStarts.count
    while high - low > 1 {
      let mid = (low + high) / 2
      if fileRowStarts[mid] <= index { low = mid } else { high = mid }
    }
    return low
  }

  /// 行の位置（まとまりの見出しの位置 ＋ 一致の番号。畳まれた一致・無い行は nil）。
  func rowIndex(of id: RowID) -> Int? {
    guard let file = results.index(of: id.path), file < fileRowStarts.count else { return nil }
    guard let match = id.match else { return fileRowStarts[file] }
    guard !collapsed.contains(id.path), match < results.files[file].count else { return nil }
    return fileRowStarts[file] + 1 + match
  }

  /// 引いてあった行 `row` の今の位置。一致は、まとまりの中の番号が変わっていても中身で引く。
  func rowIndex(of row: Row) -> Int? {
    guard case .match(let path, _, let match) = row else { return rowIndex(of: row.id) }
    guard let file = results[path] else { return nil }
    let index = lowerBound(.line(match.line, column: match.column.location), in: file)
    guard index < file.count, file.matches[index] == match else { return nil }
    return rowIndex(of: RowID(path: path, match: index))
  }

  var isAnyExpanded: Bool { results.files.contains { !collapsed.contains($0.path) } }

  func toggleCollapse(_ path: String) {
    if collapsed.contains(path) { collapsed.remove(path) } else { collapsed.insert(path) }
    indexRows()
  }

  /// ヘッダーの「すべて折りたたむ／すべて展開」。
  func toggleCollapseAll() {
    if isAnyExpanded { return collapseAll() }
    collapsed = []
    indexRows()
  }

  func collapseAll() {
    collapsed = Set(results.files.map(\.path))
    indexRows()
  }

  // MARK: - 選択

  /// 行を選ぶ（nil で外す）。
  func select(_ id: RowID?) {
    anchor = id.map(anchor(for:))
    selection = id
  }

  private func anchor(for id: RowID) -> Anchor {
    guard let match = id.match, let file = results[id.path], match < file.count else {
      return .file(id.path)
    }
    return .match(id.path, position(ofMatch: match, in: file))
  }

  private func position(ofMatch index: Int, in file: SearchFileMatches) -> MatchPosition {
    if let span = file.document { return .offset(span.ranges[index].location) }
    let match = file.matches[index]
    return .line(match.line, column: match.column.location)
  }

  /// 位置から見せる選択を導く。選んだ一致が無くなっていればその位置の直前にいる扱いにし、畳まれていれば見出しを選ぶ。
  private func reanchor() {
    guard let anchor, let file = results[anchor.path] else {
      anchor = nil
      selection = nil
      return
    }
    switch anchor {
    case .file(let path):
      selection = RowID(path: path, match: nil)
    case .gap:
      selection = nil
    case .match(let path, let position):
      let index = lowerBound(position, in: file)
      guard index < file.count,
        self.position(ofMatch: index, in: file) == position
          || matchesLine(position, index, in: file)
      else {
        self.anchor = .gap(path, position)
        selection = nil
        return
      }
      if collapsed.contains(path) {
        select(RowID(path: path, match: nil))
      } else {
        self.anchor = .match(path, self.position(ofMatch: index, in: file))
        selection = RowID(path: path, match: index)
      }
    }
  }

  /// ディスクの位置（行と行の中の位置）が、開いた文書に写した一致を指しているか（写したまとまりの一致は行と位置を保つ）。
  private func matchesLine(_ position: MatchPosition, _ index: Int, in file: SearchFileMatches)
    -> Bool
  {
    guard case .line(let line, let column) = position else { return false }
    let match = file.matches[index]
    return match.line == line && match.column.location == column
  }

  /// `position` 以降に始まる最初の一致の番号（無ければ件数）。まとまりの一致は位置の順。
  private func lowerBound(_ position: MatchPosition, in file: SearchFileMatches) -> Int {
    var low = 0
    var high = file.count
    while low < high {
      let mid = (low + high) / 2
      if precedes(mid, position, in: file) { low = mid + 1 } else { high = mid }
    }
    return low
  }

  private func precedes(_ index: Int, _ position: MatchPosition, in file: SearchFileMatches)
    -> Bool
  {
    switch position {
    case .offset(let offset):
      guard let span = file.document else { return false }
      return span.ranges[index].location < offset
    case .line(let line, let column):
      let match = file.matches[index]
      return (match.line, match.column.location) < (line, column)
    }
  }

  /// 焦点の文書の編集（当てた順）に選択の位置を追従させる（`results.track` の前に呼ぶ）。選んだ一致が編集に掛かれば、その
  /// 位置の直前にいる扱いにする。
  func trackAnchor(_ path: String, _ edits: [TextEdit]) {
    guard let anchor, anchor.path == path else { return }
    enum Place {
      case match(NSRange)
      case gap(Int)
    }
    var place: Place
    switch anchor {
    case .match(_, .offset(let offset)):
      guard let range = results[path]?.document?.ranges.first(where: { $0.location == offset })
      else { return }
      place = .match(range)
    case .gap(_, .offset(let offset)):
      place = .gap(offset)
    default:
      return
    }
    for edit in edits {
      switch place {
      case .match(let range):
        place =
          edit.track([range]).first.map { .match($0) }
          ?? .gap(min(range.location, edit.range.location))
      case .gap(let offset):
        place = .gap(
          offset <= edit.range.location
            ? offset : offset >= NSMaxRange(edit.range) ? offset + edit.change : edit.range.location
        )
      }
    }
    switch place {
    case .match(let range): self.anchor = .match(path, .offset(range.location))
    case .gap(let offset): self.anchor = .gap(path, .offset(offset))
    }
  }

  // MARK: - キーボード（結果の列に焦点があるとき）

  /// ⌘↓（入力欄から）: 結果へ。未選択なら先頭を選ぶ。
  func focusResults() {
    guard rowCount > 0 else { return }
    if selection == nil { select(row(at: 0).id) }
    requestFocus(.results)
  }

  /// ⌘↑: 先頭（か未選択）なら入力欄へ戻る。戻ったら true。
  func returnToFieldIfAtTop() -> Bool {
    guard selection == nil || (rowCount > 0 && selection == row(at: 0).id) else { return false }
    requestFocus(.field)
    return true
  }

  /// ↑↓: 選択を動かし、一致へ動けば仮で開く（間引く）。未選択なら先頭。`isRepeat` はキーリピートの押下。
  func moveSelection(by delta: Int, isRepeat: Bool) {
    guard rowCount > 0 else { return }
    let before = selection
    if let selection, let index = rowIndex(of: selection) {
      select(row(at: min(max(0, index + delta), rowCount - 1)).id)
    } else {
      select(row(at: 0).id)
    }
    if selection != before { navigation.didNavigate(isRepeat: isRepeat) }
  }

  /// ←: 一致なら親の見出しへ、見出しなら畳む。
  func moveLeft() {
    guard let selection else { return }
    if selection.match != nil {
      select(RowID(path: selection.path, match: nil))
    } else if !collapsed.contains(selection.path) {
      toggleCollapse(selection.path)
    }
  }

  /// →: 畳んだ見出しなら開き、開いた見出しなら最初の一致へ動いて仮で開く（間引く）。
  func moveRight(isRepeat: Bool) {
    guard let selection, selection.match == nil else { return }
    if collapsed.contains(selection.path) {
      toggleCollapse(selection.path)
    } else {
      select(RowID(path: selection.path, match: 0))
      navigation.didNavigate(isRepeat: isRepeat)
    }
  }

  /// Enter: 普通に開いてテキスト面へ焦点。見出しならそのまとまりの最後の一致を開く（VS Code と同じ。開閉は ← → と
  /// 見出しのクリック）。
  func activateSelection() {
    guard let selection, let file = results[selection.path] else { return }
    let target = selection.match == nil ? RowID(path: file.path, match: file.count - 1) : selection
    select(target)
    open(target, .commit)
  }

  /// F4 / ⇧F4: 選択の次・前の一致を選んで仮で開き、テキスト面へ焦点を移す。畳まれたまとまりは開き、端では先頭・末尾へ
  /// 回る。結果が無ければ false。
  @discardableResult
  func step(forward: Bool) -> Bool {
    let files = results.files
    guard !files.isEmpty else { return false }
    let target = neighbor(of: anchor, forward: forward, in: files)
    if collapsed.remove(target.path) != nil { indexRows() }
    select(target)
    open(target, .step)
    return true
  }

  private func neighbor(
    of anchor: Anchor?, forward: Bool, in files: [SearchFileMatches]
  ) -> RowID {
    let first = RowID(path: files[0].path, match: 0)
    let last = RowID(path: files[files.count - 1].path, match: files[files.count - 1].count - 1)
    guard let anchor, let fileIndex = results.index(of: anchor.path) else {
      return forward ? first : last
    }
    let file = files[fileIndex]
    switch anchor {
    case .file:
      if forward { return RowID(path: file.path, match: 0) }
    case .match(_, let position):
      let next = lowerBound(position, in: file) + (forward ? 1 : -1)
      if next >= 0, next < file.count { return RowID(path: file.path, match: next) }
    case .gap(_, let position):
      let next = lowerBound(position, in: file) - (forward ? 0 : 1)
      if next >= 0, next < file.count { return RowID(path: file.path, match: next) }
    }
    let nextFile = fileIndex + (forward ? 1 : -1)
    guard nextFile >= 0, nextFile < files.count else { return forward ? first : last }
    let neighbor = files[nextFile]
    return RowID(path: neighbor.path, match: forward ? 0 : neighbor.count - 1)
  }
}
