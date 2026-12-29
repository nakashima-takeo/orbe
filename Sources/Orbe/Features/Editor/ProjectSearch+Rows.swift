import Foundation
import OrbeEditorCore

extension ProjectSearch {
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

  enum MatchPosition: Equatable {
    case offset(Int)
    case line(Int, column: Int)
  }

  enum Anchor: Equatable {
    case file(String)
    case match(String, MatchPosition)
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

  func row(at index: Int) -> Row {
    let file = fileIndex(ofRow: index)
    let matches = results.files[file]
    let offset = index - fileRowStarts[file]
    guard offset > 0 else {
      return .file(matches, isCollapsed: collapsed.contains(matches.path))
    }
    return .match(path: matches.path, index: offset - 1, matches.matches[offset - 1])
  }

  private func fileIndex(ofRow index: Int) -> Int {
    var low = 0
    var high = fileRowStarts.count
    while high - low > 1 {
      let mid = (low + high) / 2
      if fileRowStarts[mid] <= index { low = mid } else { high = mid }
    }
    return low
  }

  func rowIndex(of id: RowID) -> Int? {
    guard let file = results.index(of: id.path), file < fileRowStarts.count else { return nil }
    guard let match = id.match else { return fileRowStarts[file] }
    guard !collapsed.contains(id.path), match < results.files[file].count else { return nil }
    return fileRowStarts[file] + 1 + match
  }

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

  func toggleCollapseAll() {
    if isAnyExpanded { return collapseAll() }
    collapsed = []
    indexRows()
  }

  func collapseAll() {
    collapsed = Set(results.files.map(\.path))
    indexRows()
  }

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

  private func matchesLine(_ position: MatchPosition, _ index: Int, in file: SearchFileMatches)
    -> Bool
  {
    guard case .line(let line, let column) = position else { return false }
    let match = file.matches[index]
    return match.line == line && match.column.location == column
  }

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

  func focusResults() {
    guard rowCount > 0 else { return }
    if selection == nil { select(row(at: 0).id) }
    requestFocus(.results)
  }

  func returnToFieldIfAtTop() -> Bool {
    guard selection == nil || (rowCount > 0 && selection == row(at: 0).id) else { return false }
    requestFocus(.field)
    return true
  }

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

  func moveLeft() {
    guard let selection else { return }
    if selection.match != nil {
      select(RowID(path: selection.path, match: nil))
    } else if !collapsed.contains(selection.path) {
      toggleCollapse(selection.path)
    }
  }

  func moveRight(isRepeat: Bool) {
    guard let selection, selection.match == nil else { return }
    if collapsed.contains(selection.path) {
      toggleCollapse(selection.path)
    } else {
      select(RowID(path: selection.path, match: 0))
      navigation.didNavigate(isRepeat: isRepeat)
    }
  }

  func activateSelection() {
    guard let selection, let file = results[selection.path] else { return }
    let target = selection.match == nil ? RowID(path: file.path, match: file.count - 1) : selection
    select(target)
    open(target, .commit)
  }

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
