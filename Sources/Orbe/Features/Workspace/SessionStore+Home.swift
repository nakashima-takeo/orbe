import Foundation

/// Home の導出（どの workspace か・固定のタブを含めた走査・してよい操作）。値の書き換えは本体側が持つ。
extension SessionStore {
  /// Home（リポジトリに依らない、消せない workspace）と、その固定のタブ。
  struct Home {
    let workspaceId: UUID
    /// まだ何も送っていないハーネスの会話。タブ行の並び（`Workspace.tabs`）には入らず、閉じる・動かす・外から操作する
    /// 対象にならない。
    let tab: WorkspaceTab
  }

  /// Home の位置。無ければ nil。
  var homeIndex: Int? {
    guard let home else { return nil }
    return workspaces.firstIndex { $0.id == home.workspaceId }
  }

  func isHome(_ index: Int) -> Bool { index == homeIndex }

  /// 起源（パレットで Home の次に固定する workspace）＝配列で最初の通常 workspace。
  var originWorkspaceIndex: Int? { workspaces.indices.first { !isHome($0) } }

  func isHomeTab(_ tab: WorkspaceTab) -> Bool { home?.tab === tab }

  /// Home の選択が固定のタブか（前面の workspace が Home かは問わない）。
  var isHomeTabSelected: Bool {
    guard let home, let homeIndex else { return false }
    return workspaces[homeIndex].selectedTab === home.tab
  }

  // MARK: - 走査

  /// `ws` のタブすべて（固定のタブが先頭、続けてタブ行の並び）。
  func allTabs(in ws: Workspace) -> [WorkspaceTab] {
    guard let home, home.workspaceId == ws.id else { return ws.tabs }
    return [home.tab] + ws.tabs
  }

  /// 全 workspace のタブすべて（固定のタブと、休眠 workspace のタブを含む）。居るタブすべてに効かせる処理が使う。
  /// 休眠タブは `currentPwd` を持たないが `initialCwd`（復元値）は持つので、cwd を扱う処理では必ず含める。
  func allTabs() -> [TabRef] {
    workspaces.enumerated().flatMap { wi, ws in
      allTabs(in: ws).map { TabRef(workspaceIndex: wi, tab: $0) }
    }
  }

  /// 全 workspace のタブ行に並ぶタブ（固定のタブは入らない）。タブの一覧を外へ見せる処理が使う。
  func listedTabs() -> [TabRef] {
    workspaces.enumerated().flatMap { wi, ws in
      ws.tabs.map { TabRef(workspaceIndex: wi, tab: $0) }
    }
  }

  /// `ws` のタブすべてが属する連（重複なし・`allTabs(in:)` の順）。
  func groups(in ws: Workspace) -> [TabGroup] {
    var seen = Set<ObjectIdentifier>()
    return allTabs(in: ws).compactMap {
      seen.insert(ObjectIdentifier($0.group)).inserted ? $0.group : nil
    }
  }

  // MARK: - してよい操作

  /// workspace の削除を妨げる理由。
  enum RemovalBlocker {
    case home
    case lastRegularWorkspace
  }

  /// 指定 workspace を消せない理由。消せるなら nil。workspace index の妥当性は呼び出し側が保証する。
  /// 通常の workspace を 1 つは残す——Home だけになると、新しく開くタブが Home の
  /// root（リポジトリに属さない場所）で起動する。
  func removalBlocker(_ index: Int) -> RemovalBlocker? {
    if isHome(index) { return .home }
    let regularCount = workspaces.count - (homeIndex == nil ? 0 : 1)
    return regularCount <= 1 ? .lastRegularWorkspace : nil
  }

  /// ディレクトリ（rootPath）を変えられるか。Home の root は毎起動導く値なので変えない。
  func canChangeDir(_ index: Int) -> Bool { !isHome(index) }

  /// 閉じられるタブか。固定のタブは閉じない。
  func canClose(_ tab: WorkspaceTab) -> Bool { !isHomeTab(tab) }
}
