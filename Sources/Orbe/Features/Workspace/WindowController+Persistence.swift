import AppKit

/// 構成変化のデバウンス保存・終了時 flush と、保存ファイル／休眠チケットからの復元。
/// WindowController 本体から永続化の読み書き両面を分離する。
extension WindowController {
  /// 保存ファイルから workspaces/タブ/ウィンドウサイズを起こす（起動時に init から 1 回）。
  func restore(from file: WorkspacesFile) {
    restoreWindowSize(file.windowSize)
    var restored: [Workspace] = []
    var seenIds = Set<UUID>()
    for state in file.workspaces {
      // ID は制御の宛先なので一意でなければならない。重なった 2 個目以降には新しく振る（先の方が元の ID を保つ）。
      let id = seenIds.insert(state.id).inserted ? state.id : UUID()
      let ws = Workspace(name: state.name, rootPath: state.rootPath, id: id)
      ws.lastUsedAt = state.lastUsedAt  // MRU 並べ替えキーを読み戻す（旧データは nil）
      ws.settingsOverride = state.settingsOverride  // 設定上書きを読み戻す（旧データは nil＝global 継承）
      ws.lastWorktreeBase = state.lastWorktreeBase
      ws.boardWidgets = state.boardWidgets  // 重なりは下の store.load が落とす
      // 連はキー（cwd の根）ごとに 1 つ作り、その連の保存状態で起こす。隣接の正規化は下の store.load。
      let keys = state.tabs.map { GitWorktreeRoot.root(of: $0.cwd) }
      let groupStates = state.groupStates(keys: keys)
      for (tab, key) in zip(state.tabs, keys) {
        let group =
          group(forKey: key, in: ws) ?? makeGroup(key: key, state: groupStates[key]?.editor)
        ws.tabs.append(makeTab(from: tab, group: group, in: ws))
      }
      // 0タブ（休眠）workspace はそのまま残す。アクティブ化（切替・下の activateCurrent）はボードか空表示
      // で、シェルは自動起動しない。背景の休眠 workspace も空のまま keep する。ボードを持つかは Home を知る
      // store.load が決め、そこで選択も不変条件へそろえる。
      if state.boardSelected {
        ws.selection = .board
      } else if !ws.tabs.isEmpty {
        ws.selection = .tab(ws.tabs[min(max(0, state.activeTab), ws.tabs.count - 1)])
      }
      restored.append(ws)
    }
    // workspaces 非空は load() が保証する（空 workspaces のファイルは load が nil を返す）。
    store.load(
      workspaces: restored,
      activeWorkspace: min(max(0, file.activeWorkspace), restored.count - 1),
      homeWorkspaceId: file.homeWorkspaceId)
    activateCurrent()  // 復元アクティブが0タブ（休眠保存）ならボードか空表示（シェルは起こさない）
  }

  /// TabState 1 枚から、所属の連 `group` のタブを起こして配線する。起動時復元（restore）・`restoreDormantTab`・`openResumedTab` の共通経路
  /// ——agent 付きは休眠チケットのまま起こし、resume 解決（と解決不能時の素シェル化）は
  /// タブ起床時に走る（`TerminalTab.recordMaterializationStarted`）。起床時点で所属 workspace の最新実効設定から
  /// カスタム起動コマンドを引いて渡す。会話の再開の組み立てはすべてこの resolver を通る。
  func makeTab(from state: TabState, group: TabGroup, in workspace: Workspace) -> TerminalTab {
    let resume: TerminalTab.ResumeSpawn = { [weak self, weak workspace] session, input in
      guard let self else { return nil }
      let custom = self.settingsStore.effective(override: workspace?.settingsOverride)
        .agentLaunchCommand(for: session.command)
      return self.agentLauncher.resumeSpawn(
        for: session, customCommand: custom, firstInput: input)
    }
    return wire(TerminalTab(restoring: state, group: group, resumeSpawn: resume), in: workspace)
  }

  /// 休眠チケット 1 枚を workspace へ足す。`restore_sessions` と ⇧⌘T が共有する復元単位。
  /// 起動時復元と `makeTab` を共有するが、閉じたセッションの復元が持ち込むのは cwd と同一性だけ
  /// （明示タイトルは付かない）。位置は新規タブと同じ規則——同じ worktree の連の右端、無ければ末尾。
  /// 選択・mount はしない（起床は既存の mount 規律に従う）。ただし前面の workspace の選択がそのタブになったら
  /// （空表示だった workspace に足したタブ）、隠すと「選んでいるタブが見えない」状態になるので、`wakeUnselected` と
  /// 同じく描いて見せる。
  func restoreDormantTab(_ state: TabState, intoWorkspaceAt index: Int) -> TabRef {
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
          boardSelected: ws.selection == .board,
          tabs: ws.tabs.map { $0.tabState() }, groups: ws.groups.compactMap { $0.groupState() },
          lastUsedAt: ws.lastUsedAt, settingsOverride: ws.settingsOverride,
          lastWorktreeBase: ws.lastWorktreeBase, id: ws.id,
          boardWidgets: ws.boardWidgets)
      },
      windowSize: rememberedWindowSize, homeWorkspaceId: store.homeWorkspaceId)
  }
}
