import Foundation

enum GitHubItemFilter: Hashable {
  case assigned, authored, reviewRequested
}

extension GitHubOpenItem {
  func passes(_ filter: GitHubItemFilter, login: String?, reviewRequests: Set<Int>?) -> Bool {
    switch filter {
    case .assigned: assignees.contains { Self.isSameLogin($0, login) }
    case .authored: Self.isSameLogin(author, login)
    case .reviewRequested: kind == .pr && reviewRequests?.contains(number) == true
    }
  }

  static func isSameLogin(_ a: String?, _ b: String?) -> Bool {
    guard let a, let b else { return false }
    return a.lowercased() == b.lowercased()
  }

  static func byRecentUpdate(_ items: [GitHubOpenItem]) -> [GitHubOpenItem] {
    items.enumerated().sorted {
      ($0.element.updatedAt, -$0.offset) > ($1.element.updatedAt, -$1.offset)
    }.map(\.element)
  }
}
