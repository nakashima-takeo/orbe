import AppKit

/// 構成変化のデバウンス保存・終了時 flush と、保存ファイル／休眠チケットからの復元。
/// WindowController 本体から永続化の読み書き両面を分離する。
extension WindowController {
  /// 保存ファイルから workspaces/タブ/ウィンドウサイズを起こす（起動時に init から 1 回）。
  func restore(from file: WorkspacesFile) {
    restoreWindowSize(file.windowSize)
    var restored: [Workspace] = []
    var home: SessionStore.Home?
    var seenIds = Set<UUID>()
    var seenConversationIds = Set<UUID>()
    for state in file.workspaces {
      // ID は制御の宛先なので一意でなければならない。重なった 2 個目以降には新しく振る（先の方が元の ID を保つ）。
      let id = seenIds.insert(state.id).inserted ? state.id : UUID()
      let ws = Workspace(name: state.name, rootPath: state.rootPath, id: id)
      ws.lastUsedAt = state.lastUsedAt
      ws.settingsOverride = state.settingsOverride
      ws.lastWorktreeBase = state.lastWorktreeBase
      // 全 workspace 横断でハーネス conversationId の重複（2 個目以降）を除去し、activeTab を写像する。
      let (filteredTabs, activeIndex) = Self.deduplicateHarnessTabs(
        state.tabs, activeTab: state.activeTab, seen: &seenConversationIds)
      let keys = filteredTabs.map { GitWorktreeRoot.root(of: $0.cwd) }
      let homeKey =
        id == file.homeWorkspaceId ? GitWorktreeRoot.root(of: HomeFolder.url.path) : nil
      let groupStates = state.groupStates(keys: keys + [homeKey].compactMap { $0 })
      for (tab, key) in zip(filteredTabs, keys) {
        let group =
          group(forKey: key, in: ws) ?? makeGroup(key: key, state: groupStates[key]?.editor)
        ws.tabs.append(makeTab(from: tab, group: group, in: ws))
      }
      if let activeIndex, ws.tabs.indices.contains(activeIndex) {
        ws.selection = .tab(ws.tabs[activeIndex])
      }
      if let homeKey {
        let group =
          group(forKey: homeKey, in: ws)
          ?? makeGroup(key: homeKey, state: groupStates[homeKey]?.editor)
        let tab = makeHomeTab(in: ws, group: group)
        if file.homeSelected == true { ws.selection = .tab(tab) }
        home = SessionStore.Home(workspaceId: id, tab: tab)
      }
      restored.append(ws)
    }
    // workspaces 非空は load() が保証する（空 workspaces のファイルは load が nil を返す）。
    store.load(
      workspaces: restored,
      activeWorkspace: min(max(0, file.activeWorkspace), restored.count - 1),
      home: home)
    activateCurrent()  // 復元アクティブが0タブ（休眠保存）なら空表示（シェルは起こさない）
  }

  private static func deduplicateHarnessTabs(
    _ tabs: [TabState], activeTab: Int, seen: inout Set<UUID>
  ) -> (tabs: [TabState], activeIndex: Int?) {
    var filtered: [TabState] = []
    var mappedActive: Int?
    var keptBeforeActive = 0
    for (index, tab) in tabs.enumerated() {
      if case .harness(let id) = tab.payload, !seen.insert(id).inserted {
        continue
      }
      if index == activeTab { mappedActive = filtered.count }
      if index < activeTab { keptBeforeActive += 1 }
      filtered.append(tab)
    }
    guard !filtered.isEmpty else { return ([], nil) }
    let target = mappedActive ?? keptBeforeActive
    return (filtered, min(max(0, target), filtered.count - 1))
  }

  /// TabState 1 枚から所属の連 `group` のタブを起こして配線する。
  func makeTab(from state: TabState, group: TabGroup, in workspace: Workspace) -> WorkspaceTab {
    switch state.payload {
    case .terminal(let agent):
      let resume: WorkspaceTab.ResumeSpawn = { [weak self, weak workspace] session in
        guard let self else { return nil }
        let custom = self.settingsStore.effective(override: workspace?.settingsOverride)
          .agentLaunchCommand(for: session.command)
        return self.agentLauncher.resumeSpawn(for: session, customCommand: custom)
      }
      return wire(
        WorkspaceTab(
          restoringTerminalCwd: state.cwd, agent: agent, explicitTitle: state.explicitTitle,
          group: group, resumeSpawn: resume))
    case .harness(let conversationId):
      return makeDormantHarnessTab(
        conversationId: conversationId, cwd: state.cwd, explicitTitle: state.explicitTitle,
        group: group, in: workspace)
    }
  }

  /// 休眠チケット 1 枚を workspace へ足す。`restore_sessions` と ⇧⌘T が共有する復元単位。
  /// 起動時復元と `makeTab` を共有するが、閉じたセッションの復元が持ち込むのは cwd と同一性だけ
  /// （明示タイトルは付かない）。位置は新規タブと同じ規則——同じ worktree の連の右端、無ければ末尾。
  /// 選択・mount はしない（起床は既存の mount 規律に従う）。ただし前面の workspace の選択がそのタブになったら
  /// （空表示だった workspace に足したタブ）、隠すと「選んでいるタブが見えない」状態になるので、`wakeUnselected` と
  /// 同じく描いて見せる。
  @discardableResult
  func restoreDormantTab(_ state: TabState, intoWorkspaceAt index: Int) -> TabRef? {
    guard !isTerminatingHarness, workspaces.indices.contains(index) else { return nil }
    let ws = workspaces[index]
    let tab = makeTab(from: state, group: group(for: state.cwd, in: ws), in: ws)
    _ = store.insertTabUnselected(tab, intoWorkspaceAt: index)
    if index == activeWorkspace, ws.selectedTab === tab {
      renderSelection()
    } else {
      refreshChrome()
    }
    scheduleSave()
    return TabRef(workspaceIndex: index, tab: tab)
  }

  // ユーザーのリサイズ確定で意図サイズを記憶し、保存を予約する（高頻度なドラッグはデバウンスでまとまる）。
  // 復元時の programmatic な setFrame による発火はフラグで弾く（クランプ縮小値を拾わない）。
  func windowDidResize(_ notification: Notification) {
    pinAuraController?.syncFrame()
    DispatchQueue.main.async { [weak self] in self?.refreshHarnessPopoverAnchor() }
    guard !isApplyingRestoredSize else { return }
    rememberedWindowSize = WindowSize(
      width: Double(window.frame.size.width), height: Double(window.frame.size.height))
    scheduleSave()
  }

  /// 記憶サイズ（クランプ前の意図サイズ）を保持しつつ、起動時画面（visibleFrame）にクランプして
  /// 適用する。位置は触らない（init 末尾の center() が毎回中央化する）。保存値が無ければ init 生成の
  /// 800×500 を残す。クランプは表示用で記憶は元サイズのまま——小画面で開いても次回大画面で元に戻せる。
  func restoreWindowSize(_ size: WindowSize?) {
    guard let size else { return }
    rememberedWindowSize = size
    let visible = (window.screen ?? NSScreen.main)?.visibleFrame.size
    let width = min(size.width, Double(visible?.width ?? .greatestFiniteMagnitude))
    let height = min(size.height, Double(visible?.height ?? .greatestFiniteMagnitude))
    isApplyingRestoredSize = true
    window.setFrame(
      NSRect(x: window.frame.origin.x, y: window.frame.origin.y, width: width, height: height),
      display: false)
    isApplyingRestoredSize = false
  }

  /// worktree パレットで新しいブランチを作れたときのベースを、その workspace の「前回」として覚える
  /// （実行時にこの値を書く唯一の窓口。パレットとデータ供給には触らせない）。workspace が既に
  /// 閉じられていたら書かない。
  func rememberWorktreeBase(_ base: String, in workspace: Workspace) {
    guard workspaces.contains(where: { $0 === workspace }) else { return }
    workspace.lastWorktreeBase = base
    scheduleSave()
  }

  /// 構成が変わったら 1 秒のデバウンス後に 1 回保存する（高頻度な cwd 報告をまとめる）。
  func scheduleSave() {
    MainActor.assumeIsolated {
      saveDelay.run(after: 1.0) { [weak self] in self?.saveNow() }
    }
  }

  /// 終了時などにデバウンス待ちを取りこぼさず確定保存する。
  func flushSave() {
    MainActor.assumeIsolated { saveDelay.cancel() }
    saveNow()
  }

  private func saveNow() {
    WorkspacePersistence.save(snapshotFile())
  }

  private func snapshotFile() -> WorkspacesFile {
    WorkspacesFile(
      version: WorkspacePersistence.version,
      activeWorkspace: activeWorkspace,
      workspaces: workspaces.map { ws in
        WorkspaceState(
          name: ws.name, rootPath: ws.rootPath, activeTab: ws.selectedTabIndex ?? 0,
          tabs: ws.tabs.map { $0.tabState() },
          groups: store.groups(in: ws).compactMap { $0.groupState() },
          lastUsedAt: ws.lastUsedAt, settingsOverride: ws.settingsOverride,
          lastWorktreeBase: ws.lastWorktreeBase, id: ws.id)
      },
      windowSize: rememberedWindowSize, homeWorkspaceId: store.home?.workspaceId,
      homeSelected: store.isHomeTabSelected ? true : nil)
  }
}
