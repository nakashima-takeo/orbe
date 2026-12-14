import Foundation

/// パレットを開いた時点のタブ 1 枚（`SessionStore` を worktree パレットから見せないための値型）。
/// 掃除の画面（clean）が読むタブの占有（`TabOccupancy`）はこの射影。
struct WorktreeTabSnapshot: Equatable {
  /// タブの実効 cwd。
  let cwd: String
  /// タブの表示名。
  let title: String
  /// agent の状態（`working` / `waiting` / `done` / `idle`）。素のシェルなら nil。
  let agentState: String?
  /// アクティブな workspace で選ばれているタブか。
  let isActive: Bool

  /// タブグリフに出す状態種別。
  var agentStateKind: AgentStateIcon.Kind? { AgentStateIcon.tabKind(state: agentState) }

  var occupancy: TabOccupancy { TabOccupancy(cwd: cwd, agentState: agentState) }
}

/// タブを worktree へ割り当てる規則。掃除の画面（clean）の「使用中」と Branches の一覧の「タブの占有あり」は
/// 同じ割り当てを読む——規則が 2 つあると、一覧ではタブが居る worktree を掃除の画面が消せる（またはその逆）。
///
/// - worktree のパスとタブの cwd を `GitWorktreeRoot.normalizedPath` で正準形に揃える（macOS では `/tmp` `/var` が symlink で、OSC 7 の
///   pwd と `git worktree list` のパスが素では一致しない）。
/// - タブ行のセグメント所属（`WorkspaceTab.groupKey`＝`.git` を祖先方向へ探す同期判定）とは別の割り当て。
///   こちらは `git worktree list` への最長前方一致なので、submodule や入れ子 repo にいるタブは親 worktree に
///   割り当てつつ、タブ行では自身のキーで別セグメントになりうる。
/// - 子ディレクトリにいるタブも割り当てる。判定は**パス構成要素単位**の前方一致で、文字列 prefix ではない
///   （`/a/foo` が `/a/foobar` に誤ヒットする）。
/// - worktree が入れ子になっている構成があるので**最も長く一致した worktree に割り当てる**（1 つのタブを親と
///   子の両方に数えない）。
enum WorktreeTabAssignment {
  /// worktree のパス → そこに居るタブの列（タブの順を保つ）。どこにも割り当たらないタブは除外する。
  static func assign<Tab>(_ tabs: [Tab], cwd: (Tab) -> String, to worktreePaths: [String])
    -> [String: [Tab]]
  {
    let normalized = worktreePaths.map { ($0, components($0)) }
    var out: [String: [Tab]] = [:]
    for tab in tabs {
      let tabComponents = components(cwd(tab))
      let owner =
        normalized
        .filter { isPrefix($0.1, of: tabComponents) }
        .max { $0.1.count < $1.1.count }
      guard let owner else { continue }
      out[owner.0, default: []].append(tab)
    }
    return out
  }

  /// 同じ worktree に居るタブのうち、状態を代表する 1 枚（`AgentRollup.priorityOrder` で waiting > working >
  /// done > その他。同順位なら先のタブ）。
  static func foremost<Tab>(_ tabs: [Tab], state: (Tab) -> String?) -> Tab? {
    tabs.min { priority(state($0)) < priority(state($1)) }
  }

  private static func priority(_ state: String?) -> Int {
    guard let state, let index = AgentRollup.priorityOrder.firstIndex(of: state) else {
      return AgentRollup.priorityOrder.count
    }
    return index
  }

  private static func components(_ path: String) -> [String] {
    GitWorktreeRoot.normalizedPath(path).split(separator: "/").map(String.init)
  }

  private static func isPrefix(_ prefix: [String], of path: [String]) -> Bool {
    prefix.count <= path.count && Array(path.prefix(prefix.count)) == prefix
  }
}
