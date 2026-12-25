import Foundation

/// ある時点のタブ 1 枚（`SessionStore` を worktree パレットから見せないための値型）。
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

  var occupancy: WorktreeOccupancy { .tab(cwd: cwd, agentState: agentState) }
}

/// ある時点の worktree の使われ方。
struct WorktreeUsage: Equatable {
  /// 全 workspace の全タブ。
  var tabs: [WorktreeTabSnapshot] = []
  /// 全 workspace のエディターの未保存の文書の実体パス。
  var unsavedDocuments: [String] = []
  /// ジョブの使っているフォルダ。
  var jobs: [String] = []

  /// 掃除の画面（clean）が読む占有。同順位では先のものが代表になる（`WorktreeTabAssignment.foremost`）ので、
  /// タブ、未保存の文書、ジョブの順に並べる。
  var occupancies: [WorktreeOccupancy] {
    tabs.map(\.occupancy) + unsavedDocuments.map { .unsavedDocument(path: $0) }
      + jobs.map { .job(path: $0) }
  }
}

/// タブや文書と worktree を、パスで突き合わせる規則。問いは 2 つある。
/// - `assign`: そのタブをどの worktree の行に出すか（Branches の一覧の「タブの占有あり」）。1 つのタブは 1 つの worktree にだけ付く。
/// - `contained`: そのディレクトリを消すと何が巻き込まれるか（掃除の画面（clean）の「使用中」）。入れ子の worktree では、内側にあるものは
///   外側にも内側にも付く。`assign` の割り当て先を必ず含むので、一覧でタブが居る worktree を掃除の画面が消せることは無い。
///
/// - worktree のパスと、タブの cwd・文書のパスを `GitWorktreeRoot.normalizedPath(evenIfMissing:)` で正準形に揃える（macOS では `/tmp` `/var` が
///   symlink で、OSC 7 の pwd と `git worktree list` のパスが素では一致しない）。文書のファイルや cwd は、もう無いことがある。
/// - タブ行のセグメント所属（`WorkspaceTab.groupKey`＝`.git` を祖先方向へ探す同期判定）とは別の規則。
///   こちらは `git worktree list` のパスへの前方一致なので、submodule や入れ子 repo にいるタブは親 worktree に
///   割り当てつつ、タブ行では自身のキーで別セグメントになりうる。
/// - 子ディレクトリにあるものも数える。判定は**パス構成要素単位**の前方一致で、文字列 prefix ではない
///   （`/a/foo` が `/a/foobar` に誤ヒットする）。
enum WorktreeTabAssignment {
  /// worktree のパス → そこに居るタブの列（タブの順を保つ）。**最も長く一致した worktree に割り当てる**。どこにも
  /// 割り当たらないタブは除外する。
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

  /// worktree のパス → そのディレクトリの中にあるものの列（渡した順を保つ）。中に何も無い worktree は除外する。
  static func contained<Item>(_ items: [Item], path: (Item) -> String, in worktreePaths: [String])
    -> [String: [Item]]
  {
    let located = items.map { ($0, components(path($0))) }
    var out: [String: [Item]] = [:]
    for worktreePath in worktreePaths {
      let root = components(worktreePath)
      let inside = located.filter { isPrefix(root, of: $0.1) }.map(\.0)
      if !inside.isEmpty { out[worktreePath] = inside }
    }
    return out
  }

  /// 同じ worktree に付いたもののうち、状態を代表する 1 つ（`AgentRollup.priorityOrder` で waiting > working >
  /// done > その他。同順位なら先のもの）。
  static func foremost<Item>(_ items: [Item], state: (Item) -> String?) -> Item? {
    items.min { priority(state($0)) < priority(state($1)) }
  }

  private static func priority(_ state: String?) -> Int {
    guard let state, let index = AgentRollup.priorityOrder.firstIndex(of: state) else {
      return AgentRollup.priorityOrder.count
    }
    return index
  }

  private static func components(_ path: String) -> [String] {
    GitWorktreeRoot.normalizedPath(evenIfMissing: path).split(separator: "/").map(String.init)
  }

  private static func isPrefix(_ prefix: [String], of path: [String]) -> Bool {
    prefix.count <= path.count && Array(path.prefix(prefix.count)) == prefix
  }
}
