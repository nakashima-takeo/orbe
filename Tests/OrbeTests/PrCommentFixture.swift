import Foundation

@testable import Orbe

extension GitHubPullRequestReview.Comment {
  /// URL を確かめないテストのコメント（URL は `id` ごとに違う）。
  init(
    id: String, author: String?, body: String, createdAt: Date, isPending: Bool,
    canEdit: Bool = false, canDelete: Bool = false
  ) {
    self.init(
      id: id, url: "https://github.com/o/r/pull/7#discussion_\(id)", author: author, body: body,
      createdAt: createdAt, isPending: isPending, canEdit: canEdit, canDelete: canDelete)
  }
}
