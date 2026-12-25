import Foundation

extension FileTree {
  enum RowKind: Equatable {
    case directory(isExpanded: Bool)
    case file(url: URL, badge: GitStatus.Badge?, mark: EditorItemListRow.Mark?)
    case input(isDirectory: Bool, isExpanded: Bool, badge: GitStatus.Badge?, generation: Int)
  }

  struct Row: Identifiable, Equatable {
    let id: String
    let depth: Int
    let name: String
    let chain: [String]
    let kind: RowKind
    let isSelected: Bool
    let isOnSelectionPath: Bool
  }

  func deepest(from head: String) -> String {
    var path = head
    while let child = onlyChild[path] { path = Self.join(path, child) }
    return path
  }

  static func inputRowID(_ input: InlineInput) -> String { "\0input:\(input.generation)" }

  var selectedDirectory: String {
    guard let selection else { return "" }
    return selection.isDirectory ? deepest(from: selection.path) : Self.parent(of: selection.path)
  }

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

  private struct RowSource {
    let children: [String: [RootFiles.Entry]]
    let onlyChild: [String: String]
    let isExpanded: (String) -> Bool
    let input: InlineInput?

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
