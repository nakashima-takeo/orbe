import AppKit
import OrbeEditorCore

/// 制御チャネル（外部 → Orbe）の domain 操作。列挙は internal getter 越しに読み、
/// タブを起こす動詞（spawn / spawn_agent / resume_agent）は GUI と共有する `openTab` へ委譲する。
extension WindowController: ControlTarget {
  func controlListWorkspaces() -> [[String: Any]] {
    workspaces.enumerated().map { i, ws in
      [
        "id": ws.id.uuidString, "name": ws.name, "rootPath": ws.rootPath,
        "active": i == activeWorkspace, "tabCount": ws.tabs.count, "activated": ws.activated,
        "dormantAgentCount": ws.dormantAgentCount(), "hasBoard": store.hasBoard(ws),
      ]
    }
  }

  /// タブを列挙する（list_tabs）。workspaceId 指定でその workspace のタブだけ（未知 id は -32004）。`active` は「その
  /// workspace で選択中のタブ」——背景 workspace でも 1 枚 true（ボードを選んでいる workspace ではどれも false）で、前面かは
  /// `list_workspaces` の `active` で分かる。
  func controlListTabs(workspaceId: UUID?) -> Result<[[String: Any]], ControlError> {
    if let workspaceId, !workspaces.contains(where: { $0.id == workspaceId }) {
      return .failure(ControlError(code: -32004, message: "workspace not found"))
    }
    let refs = store.allTabs().filter { ref in
      workspaceId.map { workspaces[ref.workspaceIndex].id == $0 } ?? true
    }
    return .success(
      refs.map { ref in
        let ws = workspaces[ref.workspaceIndex]
        let tab = ref.tab
        return [
          "tabId": tab.id, "workspaceId": ws.id.uuidString, "workspaceName": ws.name,
          "kind": tab.kind.rawValue,
          "title": tab.reportedTitle,
          "cwd": tab.cwd,
          "agentState": tab.agentState.map { $0 as Any } ?? NSNull(),
          "agentSessionId": tab.terminalBody?.agentSlot.session?.sessionId.map { $0 as Any }
            ?? NSNull(),
          "active": ref.tab === ws.selectedTab,
        ]
      })
  }

  /// 対象 workspace（省略時はアクティブ WS）で利用可能なエージェントを列挙する（制御 API の list_agents）。
  /// PATH 検出 ∪ その workspace の実効カスタム起動コマンドで解決する。未知 workspaceId は -32004。
  func controlListAgents(workspaceId: UUID?) -> Result<[[String: Any]], ControlError> {
    let target: Workspace
    if let workspaceId {
      guard let ws = workspaces.first(where: { $0.id == workspaceId }) else {
        return .failure(ControlError(code: -32004, message: "workspace not found"))
      }
      target = ws
    } else {
      target = current
    }
    return .success(Self.agentRows(availableAgents(in: target)))
  }

  /// ResolvedAgent を list_agents の JSON 行（command・path・launchCommand?）へ写す純関数。
  static func agentRows(_ agents: [ResolvedAgent]) -> [[String: Any]] {
    agents.map(\.controlDict)
  }

  /// タブを id で解決する（全 workspace の tabs を走査）。
  func controlResolveTab(_ id: Int) -> WorkspaceTab? {
    for ws in workspaces {
      for tab in ws.tabs where tab.id == id { return tab }
    }
    return nil
  }

  /// エージェント hook の状態報告を発信元タブへ適用する。
  /// 遷移表と同一性の寿命の判断はタブ（`TerminalTabBody.applyReport`）が持ち、ここは waiting / done への実変化を 1 つの通知
  /// （`agentNotification`）として成立させ、メニューバーの一過性表示と通知音という 2 つの面へ流す
  /// （成立条件——見ているタブ・未activatedタブでは通知しない——は通知側が 1 回だけ解く）。
  func controlReportAgent(tab: WorkspaceTab, terminal: TerminalTabBody, report: AgentHookReport) {
    let changed = terminal.applyReport(report)
    guard changed, report.state == "waiting" || report.state == "done",
      let notification = agentNotification(for: tab)
    else { return }
    deliver(notification)
  }

  /// タブの端末エージェントへ text＋Enter を送る（`prompt_agent`）。working / waiting・未 mount は -32000。
  func controlPromptAgent(tab: WorkspaceTab, terminal: TerminalTabBody, text: String)
    -> ControlError?
  {
    if let state = terminal.agentState, state == "working" || state == "waiting" {
      return ControlError(
        code: -32000,
        message: "agent busy (state: \(state); answer a waiting agent with send_key)")
    }
    guard terminal.surface.surfacePtr != nil else {
      return ControlError(code: -32000, message: "tab not mounted")
    }
    terminal.surface.controlSendText(text)
    terminal.surface.controlSendKey(ControlKey.enter)
    return nil
  }

  /// 指定 workspace（省略はアクティブ）に新タブを開き、新タブ ID を返す（制御 API の spawn）。未知 workspaceId は -32004。
  func controlSpawn(workspaceId: UUID?, cwd: String?, command: String?, selects: Bool = true)
    -> Result<Int, ControlError>
  {
    var index = activeWorkspace
    if let workspaceId {
      guard let found = workspaces.firstIndex(where: { $0.id == workspaceId }) else {
        return .failure(ControlError(code: -32004, message: "workspace not found"))
      }
      index = found
    }
    guard
      let opened = openTab(
        workspaceIndex: index, cwd: cwd, command: command,
        selection: selects ? .tab : .unselected)
    else { return .failure(ControlError(code: -32000, message: "spawn failed")) }
    return .success(opened.tabId)
  }

  /// 背景/休眠 workspace を前面化し、選択タブを即時 mount／再結合したうえで隠れ端末タブを順次 mount する
  /// （隠れハーネスタブは休眠維持。制御 API の activate_workspace）。
  /// 切替実体は `switchWorkspace(to:)` に委譲（既アクティブ no-op・0タブはボードか空表示〔自動起動なし〕・mount・
  /// フォーカス・保存を既存経路が担う）。
  func controlActivateWorkspace(workspaceId: UUID) -> (activeWorkspaceId: UUID, tabIds: [Int])? {
    guard let index = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return nil }
    switchWorkspace(to: index)
    let ws = workspaces[index]
    return (ws.id, ws.tabs.map(\.id))
  }

  // MARK: - タブ操作（focus・close）

  /// 指定タブへフォーカスする（focus_tab）。別 WS ならその WS をアクティブにし（途中の画面は描かない）、タブを選んで
  /// （ボードを選んでいてもタブへ移り、エディターを開いていれば閉じる）その端末へ first responder を移す（既フォーカスでも
  /// 成功＝冪等）。Attention / メニューバーの「そのタブへ移動」も同じ経路を通る。
  func controlFocusTab(tabId: Int) -> Result<Any, ControlError> {
    guard let tab = controlResolveTab(tabId), let index = store.workspaceIndex(of: tab) else {
      return .failure(ControlError(code: -32004, message: "tab not found"))
    }
    select(.tab(tab), inWorkspaceAt: index)
    focusSelection()
    return .success(["ok": true])
  }

  /// 指定タブを閉じる（`close_tab`）。未解決は -32004、終了確定後は -32000。
  func controlCloseTab(tabId: Int) -> Result<Any, ControlError> {
    guard let tab = controlResolveTab(tabId) else {
      return .failure(ControlError(code: -32004, message: "tab not found"))
    }
    guard !isTerminatingHarness else {
      return .failure(ControlServer.applicationTerminating)
    }
    closeTab(tab, origin: .controlAPI)
    return .success(["ok": true])
  }

  /// 指定タブの連のエディターでファイルを開き、Files の画面で見せる（open_file）。`path` は絶対か、`~` 展開の上でタブの
  /// 実効 cwd からの相対。開けたらタブを選んでエディターで見せ（別 WS ならその WS へ移る）、first responder を移す。
  func controlOpenFile(tabId: Int, path: String) -> Result<Any, ControlError> {
    guard let tab = controlResolveTab(tabId), let wsIndex = store.workspaceIndex(of: tab) else {
      return .failure(ControlError(code: -32004, message: "tab not found"))
    }
    let location = resolveControlLocation(for: tab)
    let url = Self.controlURL(path, cwd: location.cwd)
    do {
      try openInControlEditor(for: tab, in: workspaces[wsIndex], location: location, file: url)
    } catch EditorDocumentError.notUTF8 {
      return .failure(ControlError(code: -32000, message: "not UTF-8: \(url.path)"))
    } catch EditorSurfaceError.noMetalDevice {
      return .failure(ControlError(code: -32000, message: "no Metal device: \(url.path)"))
    } catch {
      return .failure(ControlError(code: -32000, message: "cannot read: \(url.path)"))
    }
    return .success(["ok": true])
  }

  /// 指定タブの連のエディターで diff を開き、Changes の画面で見せる（open_diff）。`path` は `open_file` と同じ解き方で、それを含む worktree の根と根から
  /// の相対パスにする（ファイル自体の symlink は解かない——diff は git の座標の上のもの）。根がタブの連の根と違えば断る
  /// （Changes の diff は連の根のもので、左の列の選択と見出しは連の根の一覧から引く）。開けたら `open_file` と同じく
  /// タブを選んでエディターで見せ、本体へ焦点を移す。
  func controlOpenDiff(tabId: Int, path: String, kind: EditorDiff.Kind) -> Result<Any, ControlError>
  {
    guard let tab = controlResolveTab(tabId), let wsIndex = store.workspaceIndex(of: tab) else {
      return .failure(ControlError(code: -32004, message: "tab not found"))
    }
    let location = resolveControlLocation(for: tab)
    let url = Self.controlURL(path, cwd: location.cwd).standardizedFileURL
    // 消したファイルは親ごと消えていることもあるので、実在する祖先まで解く（根は実在するので正準形で返る）。
    let directory = GitWorktreeRoot.normalizedPath(
      evenIfMissing: url.deletingLastPathComponent().path)
    guard let root = GitWorktreeRoot.locate(cwd: directory),
      directory == root || directory.hasPrefix(root + "/")
    else {
      return .failure(ControlError(code: -32000, message: "not in a git worktree: \(url.path)"))
    }
    guard root == location.groupKey else {
      return .failure(ControlError(code: -32000, message: "not in the tab's worktree: \(url.path)"))
    }
    let relative = String((directory + "/" + url.lastPathComponent).dropFirst(root.count + 1))
    let diffKey = EditorDiff.Key(root: root, path: relative, kind: kind)
    do {
      try openInControlEditor(for: tab, in: workspaces[wsIndex], location: location, diff: diffKey)
    } catch {
      return .failure(ControlError(code: -32000, message: "no Metal device: \(url.path)"))
    }
    return .success(["ok": true])
  }

  /// 制御 API のパス——絶対か、`~` 展開の上でタブの実効 cwd からの相対。
  private static func controlURL(_ path: String, cwd: String) -> URL {
    let expanded = (path as NSString).expandingTildeInPath
    return expanded.hasPrefix("/")
      ? URL(fileURLWithPath: expanded)
      : URL(fileURLWithPath: expanded, relativeTo: URL(fileURLWithPath: cwd, isDirectory: true))
  }

  // MARK: - config（設定の列挙・設定）

  /// 全設定項目の実効値・由来 scope・型・値域（domain）を列挙する（config CLI）。実効値は global 層に
  /// 対象 workspace 上書き層を重ねて解決する（全設定 WS 可）。default-agent の domain は検出済み一覧を動的に差す。
  /// workspaceId 指定でその WS の上書きを、未指定はアクティブ WS の上書きを重ねる。未知 id は -32004。
  func controlConfigList(workspaceId: UUID?) -> Result<Any, ControlError> {
    let targetWorkspace: Workspace
    if let workspaceId {
      guard let ws = workspaces.first(where: { $0.id == workspaceId }) else {
        return .failure(ControlError(code: -32004, message: "workspace not found"))
      }
      targetWorkspace = ws
    } else {
      targetWorkspace = current
    }
    let global = settingsStore.global
    let available = availableGUIAgents(in: targetWorkspace).map(\.command)
    let rows = SettingsRegistry.all.map {
      Self.configRow(
        descriptor: $0, global: global, override: targetWorkspace.settingsOverride,
        availableAgents: available)
    }
    return .success(["settings": rows])
  }

  /// 設定項目 1 件の実効値・scope・type・domain を組む純関数（registry 走査の generic 1 実装）。
  /// scope は「override があれば workspace／global が持てば global／どちらも無ければ default（既定値）」。
  static func configRow(
    descriptor d: SettingDescriptor, global: SettingsLayer, override: SettingsLayer?,
    availableAgents: [String]
  ) -> [String: Any] {
    let overrideVal = override?.value(d.id)
    let globalVal = global.value(d.id)
    let effective = overrideVal ?? globalVal ?? d.defaultValue()
    let scope = overrideVal != nil ? "workspace" : (globalVal != nil ? "global" : "default")
    return [
      "key": d.key,
      "value": jsonValue(effective),
      "scope": scope,
      "type": d.domain.typeName,
      "domain": domainJSON(d, availableAgents: availableAgents),
    ]
  }

  /// `SettingValue?` を JSON 露出値へ（nil＝NSNull）。
  private static func jsonValue(_ v: SettingValue?) -> Any {
    switch v {
    case .int(let n): return n
    case .bool(let b): return b
    case .string(let s): return s
    case .stringMap(let m): return m
    case nil: return NSNull()
    }
  }

  /// descriptor の domain を control の domain JSON へ。enum の値域は defaultAgent だけ対象 workspace の利用可能一覧を動的に差す。
  private static func domainJSON(_ d: SettingDescriptor, availableAgents: [String])
    -> [String: Any]
  {
    switch d.domain {
    case .intRange(let range, let step, let unit):
      return [
        "min": range.lowerBound, "max": range.upperBound, "step": step, "unit": unit,
      ]
    case .toggle:
      return ["values": [true, false]]
    case .enumeration(let values, _):
      return ["values": d.id == .defaultAgent ? availableAgents : values()]
    case .stringMap(let allowedKeys):
      // map の key は descriptor が名乗る（住人が agentStateIcons 1 つだった頃の固定応答にしない）。
      // curated symbol は状態アイコンだけの語彙なので、その項目のときにだけ添える。
      var json: [String: Any] = ["keys": allowedKeys()]
      if d.id == .agentStateIcons {
        json["symbols"] = Dictionary(
          uniqueKeysWithValues: AgentStateIcon.curatedSymbols.map { ($0.key.state, $0.value) })
      }
      return json
    case .pathTemplate:
      return ["placeholders": WorktreePathTemplate.placeholders]
    case .launchCommand(let defaultCommand):
      return ["default": defaultCommand]
    case .modelName: return ["maxScalars": HarnessCatalogIdentifier.maxModelScalars]
    }
  }

  /// 設定 1 項目を global / workspace スコープへ設定しライブ反映する（config CLI）。全設定が同じ 1 経路で、
  /// 値検証は `SettingChange(key:jsonValue:)`（domain 駆動）が担う。value: null は「解除（継承へ）」として受理。
  /// workspace スコープ＋workspaceId 指定でその WS（未指定はアクティブ WS）の上書きへ書く。未知 id は -32004。
  func controlConfigSet(key: String, value: Any, scope: String, workspaceId: UUID?) -> Result<
    Any, ControlError
  > {
    guard scope == "global" || scope == "workspace" else {
      return .failure(ControlError(code: -32602, message: "invalid scope: \(scope)"))
    }
    // global の層は workspace に属さないので、添えた workspaceId を読まずに捨てない（指定と違う層を書いて成功しない）。
    if scope == "global", workspaceId != nil {
      return .failure(
        ControlError(
          code: -32602, message: "invalid workspaceId: scope global takes no workspaceId"))
    }
    guard let change = SettingChange(key: key, jsonValue: value) else {
      return .failure(ControlError(code: -32602, message: "invalid key or value for \(key)"))
    }
    // workspace スコープで workspaceId 指定時はその WS を対象に（未指定はアクティブ WS）。
    var target: Workspace?
    if let workspaceId {
      guard let ws = workspaces.first(where: { $0.id == workspaceId }) else {
        return .failure(ControlError(code: -32004, message: "workspace not found"))
      }
      target = ws
    }
    applySetting(change, scope: scope == "workspace" ? .workspace : .global, target: target)
    return .success(["ok": true, "key": key, "value": Self.jsonValue(change.value), "scope": scope])
  }

  // MARK: - workspace（作成・改名・削除）

  /// workspace を新規作成しアクティブ化する（config CLI `ws new`）。name 空は -32602。
  func controlCreateWorkspace(name: String, rootPath: String?) -> Result<Any, ControlError> {
    // rootPath を渡すなら中身が要る。省略（nil）は既定（ホーム）だが、空白だけの文字列は非 nil として
    // 採られ、その WS の全タブの cwd と worktree の基点が空のまま作られてしまう。
    // `set_workspace_root` / `rename_workspace` と同じ形で弾く。
    if let rootPath, rootPath.trimmingCharacters(in: .whitespaces).isEmpty {
      return .failure(ControlError(code: -32602, message: "workspace rootPath is empty"))
    }
    let root = rootPath ?? SessionStore.defaultNewWorkspaceRoot
    guard let id = createWorkspace(name: name, rootPath: root) else {
      return .failure(ControlError(code: -32602, message: "workspace name is empty"))
    }
    let ws = current
    return .success(["workspaceId": id.uuidString, "name": ws.name, "rootPath": ws.rootPath])
  }

  /// workspace を改名する（`ws rename`）。id 未発見 -32004・name 空 -32602。
  func controlRenameWorkspace(workspaceId: UUID, name: String) -> Result<Any, ControlError> {
    guard let index = workspaces.firstIndex(where: { $0.id == workspaceId }) else {
      return .failure(ControlError(code: -32004, message: "workspace not found"))
    }
    guard !name.trimmingCharacters(in: .whitespaces).isEmpty else {
      return .failure(ControlError(code: -32602, message: "workspace name is empty"))
    }
    renameWorkspace(index, to: name)
    return .success(["ok": true])
  }

  /// workspace の rootPath を変更する（`ws dir`）。id 未発見 -32004・Home -32000・rootPath 空 -32602。
  /// 意味論は GUI（パレットのディレクトリ変更）と同一: trim・`~` ホーム展開・実在チェックなし。
  func controlSetWorkspaceRoot(workspaceId: UUID, rootPath: String) -> Result<Any, ControlError> {
    guard let index = workspaces.firstIndex(where: { $0.id == workspaceId }) else {
      return .failure(ControlError(code: -32004, message: "workspace not found"))
    }
    guard store.canChangeDir(index) else {
      return .failure(
        ControlError(code: -32000, message: "cannot change Home's directory"))
    }
    guard !rootPath.trimmingCharacters(in: .whitespaces).isEmpty else {
      return .failure(ControlError(code: -32602, message: "workspace rootPath is empty"))
    }
    setWorkspaceDir(index, to: rootPath)
    return .success(["ok": true])
  }

  /// workspace を削除する（`ws rm`）。id 未発見 -32004・消せない workspace -32000（理由はメッセージ）。
  func controlRemoveWorkspace(workspaceId: UUID) -> Result<Any, ControlError> {
    guard let index = workspaces.firstIndex(where: { $0.id == workspaceId }) else {
      return .failure(ControlError(code: -32004, message: "workspace not found"))
    }
    guard !isTerminatingHarness else {
      return .failure(ControlServer.applicationTerminating)
    }
    // closeWorkspace は消せない workspace を no-op で握るため、CLI へ明示エラーを返すべく事前に理由を引く。
    switch store.removalBlocker(index) {
    case .home:
      return .failure(ControlError(code: -32000, message: "cannot remove Home"))
    case .lastRegularWorkspace:
      return .failure(
        ControlError(code: -32000, message: "cannot remove the last regular workspace"))
    case nil:
      break
    }
    closeWorkspace(index, origin: .controlAPI)
    return .success(["ok": true])
  }
}
