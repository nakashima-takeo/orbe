import Foundation

struct WorktreeSource: Identifiable, Hashable, Sendable {
  enum Kind: CaseIterable, Sendable {
    case branch, issue, pullRequest
  }

  let id: String
  let kind: Kind
  var number: Int?
  var title: String
  var hasWorktree = false
  var prompt: String?
}

struct WorktreeSources: Equatable, Sendable {
  struct Group: Equatable, Sendable {
    var items: [WorktreeSource] = []
    var message: String?
  }

  var newBranch: WorktreeSource.ID?
  var groups: [WorktreeSource.Kind: Group] = [:]

  subscript(kind: WorktreeSource.Kind) -> Group { groups[kind] ?? Group() }

  var isEmpty: Bool { newBranch == nil && groups.values.allSatisfy(\.items.isEmpty) }

  func search(_ word: String) -> [(kind: WorktreeSource.Kind, group: Group)] {
    let found = WorktreeSource.Kind.allCases.map { kind in
      let group = self[kind]
      let items = group.items.filter { $0.matches(word) }
      return (
        kind: kind,
        group: Group(items: items.movingFirst { $0.isNumbered(word) }, message: group.message)
      )
    }
    return found.movingFirst { $0.group.items.first?.isNumbered(word) == true }
  }
}

extension WorktreeSource {
  fileprivate func matches(_ word: String) -> Bool {
    title.range(of: word, options: .caseInsensitive) != nil
      || number.map { "#\($0)".contains(word) } == true
  }

  fileprivate func isNumbered(_ word: String) -> Bool {
    number.map { ["\($0)", "#\($0)"].contains(word) } == true
  }
}

extension Array {
  fileprivate func movingFirst(_ isFirst: (Element) -> Bool) -> [Element] {
    filter(isFirst) + filter { !isFirst($0) }
  }
}
