import Foundation

/// ローカルブランチの upstream との同期（提示時の `fetch --prune` が着地した後の値）。
/// 立つのは**信頼する remote（origin）を追跡するブランチだけ**——リポジトリの事実の層は prune も到達性も origin
/// だけを信頼しており、他 remote の upstream は裏 fetch で鮮度が担保されない。
struct WorktreeBranchSync: Equatable {
  let name: String
  /// 表示は `short`、最新化の実行は `remote` / `remoteRef` / `ref`。
  let upstream: GitUpstream
  let ahead: Int
  let behind: Int

  /// 最新化の選択画面に入る唯一の条件。分岐（↑↓）・↑ だけ・同期済みは即作成。
  var isFastForwardable: Bool { ahead == 0 && behind > 0 }

  /// 鮮度を信頼する remote（提示時に fetch する唯一の remote）。
  static let trustedRemote = "origin"

  /// 信頼する remote を追跡しているか。track は問わない——着地前に「着地を待つべき行か」を決める述語で、
  /// ピル・選択画面の条件（`init?`）もここを読む。
  static func tracksTrustedRemote(_ branch: GitBranch) -> Bool {
    branch.upstream?.remote == trustedRemote
  }

  /// 同期済み（差が無い）・`[gone]`・信頼しない remote の行は nil。
  init?(_ branch: GitBranch) {
    guard Self.tracksTrustedRemote(branch), let upstream = branch.upstream,
      case .counts(let ahead, let behind) = upstream.track
    else { return nil }
    name = branch.name
    self.upstream = upstream
    self.ahead = ahead
    self.behind = behind
  }
}
