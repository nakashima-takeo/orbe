import Foundation

/// open な Issue・PR を、自分との関係で絞り込む札。
enum GitHubItemFilter: Hashable {
  case assigned, authored, reviewRequested
}

extension GitHubOpenItem {
  /// 自分との関係が札に当たるか。`login` は自分の login、`reviewRequests` は自分（所属チームを含む）にレビューを頼んで
  /// いる PR の番号。まだ分からない値（nil）に依る札には当たらない。
  func passes(_ filter: GitHubItemFilter, login: String?, reviewRequests: Set<Int>?) -> Bool {
    switch filter {
    case .assigned: assignees.contains { Self.isSameLogin($0, login) }
    case .authored: Self.isSameLogin(author, login)
    case .reviewRequested: kind == .pr && reviewRequests?.contains(number) == true
    }
  }

  /// GitHub の login は大小文字を区別しない。どちらかが分からなければ false。
  static func isSameLogin(_ a: String?, _ b: String?) -> Bool {
    guard let a, let b else { return false }
    return a.lowercased() == b.lowercased()
  }

  /// 更新の新しい順。更新日時が同じなら元の並び（置き場の並び＝作成の新しい順）を保つ。
  static func byRecentUpdate(_ items: [GitHubOpenItem]) -> [GitHubOpenItem] {
    items.enumerated().sorted {
      ($0.element.updatedAt, -$0.offset) > ($1.element.updatedAt, -$1.offset)
    }.map(\.element)
  }
}
