import AppKit
import OrbeEditorCore

extension WindowController: ControlTarget {
  func controlListWorkspaces() -> [[String: Any]] {
    workspaces.enumerated().map { i, ws in
      [
        "id": ws.id.uuidString, "name": ws.name, "rootPath": ws.rootPath,
        "active": i == activeWorkspace, "tabCount": ws.tabs.count, "activated": ws.activated,
        "dormantAgentCount": ws.dormantAgentCount(),
      ]
    }
  }

  func controlListTabs(workspaceId: UUID?) -> Result<[[String: Any]], ControlError> {
    if let workspaceId, !workspaces.contains(where: { $0.id == workspaceId }) {
      return .failure(ControlError(code: -32004, message: "workspace not found"))
    }
    let refs = store.listedTabs().filter { ref in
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
          "active": ref.tab === store.screen.selectedTab(in: ws),
        ]
      })
  }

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
    return .success(Self.agentRows(session.availableAgents(in: target)))
  }

  static func agentRows(_ agents: [ResolvedAgent]) -> [[String: Any]] {
    agents.map(\.controlDict)
  }

  func surfaceView(ofTab id: Int) -> SurfaceView? {
    controlResolveTab(id).flatMap(surfaceView(of:))
  }

  func controlResolveTab(_ id: Int) -> WorkspaceTab? {
    for ws in workspaces {
      for tab in ws.tabs where tab.id == id { return tab }
    }
    return nil
  }

  func controlPromptAgent(tab: WorkspaceTab, terminal body: TerminalTabBody, text: String)
    -> ControlError?
  {
    guard !body.terminal.isCatchingUp else {
      return ControlError(
        code: -32000, message: "tab reconnecting (agent state not up to date; retry in a moment)")
    }
    if let state = body.agentState, state == "working" || state == "waiting" {
      return ControlError(
        code: -32000,
        message: "agent busy (state: \(state); answer a waiting agent with send_key)")
    }
    guard body.terminal.acceptsInput else {
      return ControlError(code: -32000, message: "tab not mounted")
    }
    guard body.terminal.hasRunningShell else {
      return ControlError(
        code: -32000, message: "tab starting (shell not running yet; retry in a moment)")
    }
    body.paste(text)
    body.press(ControlKey.enter)
    return nil
  }

  func controlSpawn(
    workspaceId: UUID?, cwd: String?, command: String?, selects: Bool = true, openedByJob: Bool
  ) -> Result<Int, ControlError> {
    if let rejection = ControlDirectory.rejection("cwd", cwd) { return .failure(rejection) }
    var index = activeWorkspace
    if let workspaceId {
      guard let found = workspaces.firstIndex(where: { $0.id == workspaceId }) else {
        return .failure(ControlError(code: -32004, message: "workspace not found"))
      }
      index = found
    }
    if let refusal = startRefusal { return .failure(refusal) }
    guard
      let opened = session.openTab(
        workspaceIndex: index, cwd: cwd, command: command,
        selection: selects ? .tab : .unselected, openedByJob: openedByJob)
    else { return .failure(ControlError(code: -32000, message: "spawn failed")) }
    return .success(opened.tabId)
  }

  // 起動できない間に開くと、動かないタブだけが残る。
  var startRefusal: ControlError? {
    guard !terminals.canStartTerminals else { return nil }
    return ControlError(
      code: -32000,
      message: "terminal host not available (no tab opened; restarting, or reopen it in Orbe)")
  }

  func controlActivateWorkspace(workspaceId: UUID) -> (activeWorkspaceId: UUID, tabIds: [Int])? {
    guard let index = workspaces.firstIndex(where: { $0.id == workspaceId }) else { return nil }
    session.switchWorkspace(to: index)
    let ws = workspaces[index]
    return (ws.id, ws.tabs.map(\.id))
  }

  func controlFocusTab(tabId: Int) -> Result<Any, ControlError> {
    guard let tab = controlResolveTab(tabId), let index = store.workspaceIndex(of: tab) else {
      return .failure(ControlError(code: -32004, message: "tab not found"))
    }
    session.select(.tab(tab), inWorkspaceAt: index)
    return .success(["ok": true])
  }

  func controlCloseTab(tabId: Int) -> Result<Any, ControlError> {
    guard let tab = controlResolveTab(tabId) else {
      return .failure(ControlError(code: -32004, message: "tab not found"))
    }
    guard !isTerminatingHarness else {
      return .failure(ControlServer.applicationTerminating)
    }
    session.closeTab(tab, origin: .controlAPI)
    return .success(["ok": true])
  }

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

  func controlOpenDiff(tabId: Int, path: String, kind: EditorDiff.Kind) -> Result<Any, ControlError>
  {
    guard !path.utf8.contains(0) else {
      return .failure(ControlError(code: -32602, message: "invalid path: must not contain NUL"))
    }
    guard let tab = controlResolveTab(tabId), let wsIndex = store.workspaceIndex(of: tab) else {
      return .failure(ControlError(code: -32004, message: "tab not found"))
    }
    let location = resolveControlLocation(for: tab)
    let url = Self.controlURL(path, cwd: location.cwd).standardizedFileURL
    let directory = GitWorktreeRoot.normalizedPath(
      evenIfMissing: url.deletingLastPathComponent().path)
    guard let root = GitWorktreeRoot.locate(cwd: directory),
      let relative = Self.worktreeRelativePath(
        directory: directory, root: root, lastComponent: (url.path as NSString).lastPathComponent)
    else {
      return .failure(ControlError(code: -32000, message: "not in a git worktree: \(url.path)"))
    }
    guard root == location.groupKey else {
      return .failure(ControlError(code: -32000, message: "not in the tab's worktree: \(url.path)"))
    }
    guard GitWorktreeRoot.isValidWorktreeRelativePath(relative) else {
      return .failure(ControlError(code: -32602, message: "invalid path: \(relative)"))
    }
    let diffKey = EditorDiff.Key(root: root, path: relative, kind: kind)
    do {
      try openInControlEditor(for: tab, in: workspaces[wsIndex], location: location, diff: diffKey)
    } catch {
      return .failure(ControlError(code: -32000, message: "no Metal device: \(url.path)"))
    }
    return .success(["ok": true])
  }

  static func worktreeRelativePath(
    directory: String, root: String, lastComponent: String
  ) -> String? {
    guard directory.utf8.first == UInt8(ascii: "/"), root.utf8.first == UInt8(ascii: "/")
    else { return nil }
    let rootParts = root.unicodeScalars.split(separator: "/").map(String.init)
    let dirParts = directory.unicodeScalars.split(separator: "/").map(String.init)
    guard !rootParts.isEmpty, dirParts.count >= rootParts.count,
      zip(dirParts, rootParts).allSatisfy(==)
    else { return nil }
    return (Array(dirParts[rootParts.count...]) + [lastComponent]).joined(separator: "/")
  }

  private static func controlURL(_ path: String, cwd: String) -> URL {
    let expanded = (path as NSString).expandingTildeInPath
    return expanded.hasPrefix("/")
      ? URL(fileURLWithPath: expanded)
      : URL(fileURLWithPath: expanded, relativeTo: URL(fileURLWithPath: cwd, isDirectory: true))
  }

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
    let available = session.availableGUIAgents(in: targetWorkspace).map(\.command)
    let rows = SettingsRegistry.all.map {
      Self.configRow(
        descriptor: $0, global: global, override: targetWorkspace.settingsOverride,
        availableAgents: available)
    }
    return .success(["settings": rows])
  }

  static func configRow(
    descriptor d: SettingDescriptor, global: SettingsLayer, override: SettingsLayer?,
    availableAgents: [String]
  ) -> [String: Any] {
    let overrideVal = d.allowsWorkspaceOverride ? override?.value(d.id) : nil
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

  private static func jsonValue(_ v: SettingValue?) -> Any {
    switch v {
    case .int(let n): return n
    case .bool(let b): return b
    case .string(let s): return s
    case .stringMap(let m): return m
    case nil: return NSNull()
    }
  }

  private static func domainJSON(_ d: SettingDescriptor, availableAgents: [String])
    -> [String: Any]
  {
    switch d.domain {
    case .intRange(let range, let step, let unit):
      return [
        "min": range.lowerBound, "max": range.upperBound, "step": step, "unit": unit,
      ]
    case .intChoices(let values, let unit): return ["values": values, "unit": unit]
    case .toggle:
      return ["values": [true, false]]
    case .enumeration(let values):
      return ["values": d.id == .defaultAgent ? availableAgents : values]
    case .fontFamily:
      return ["values": FontCatalog.names()]
    case .openEnumeration:
      return ["values": [String]()]
    case .customSoundSource:
      return ["keys": CustomSoundSource.jsonKeys]
    case .stringMap(let allowedKeys):
      var json: [String: Any] = ["keys": allowedKeys]
      if d.id == .agentStateIcons {
        json["symbols"] = Dictionary(
          uniqueKeysWithValues: AgentStateIcon.curatedSymbols.map { ($0.key.state, $0.value) })
      }
      return json
    case .pathTemplate:
      return ["placeholders": WorktreePathTemplate.placeholders]
    case .launchCommand(let defaultCommand):
      return ["default": defaultCommand]
    }
  }

  func controlConfigSet(key: String, value: Any, scope: String, workspaceId: UUID?) -> Result<
    Any, ControlError
  > {
    guard scope == "global" || scope == "workspace" else {
      return .failure(ControlError(code: -32602, message: "invalid scope: \(scope)"))
    }
    if scope == "global", workspaceId != nil {
      return .failure(
        ControlError(
          code: -32602, message: "invalid workspaceId: scope global takes no workspaceId"))
    }
    guard let descriptor = SettingsRegistry.all.first(where: { $0.key == key }) else {
      return .failure(ControlError(code: -32602, message: "invalid key or value for \(key)"))
    }
    guard scope == "global" || descriptor.allowsWorkspaceOverride else {
      return .failure(
        ControlError(
          code: -32602,
          message: "invalid scope: \(key) is global-only and cannot be overridden per workspace"))
    }
    guard let change = SettingChange(key: key, jsonValue: value) else {
      return .failure(ControlError(code: -32602, message: "invalid key or value for \(key)"))
    }
    var target: Workspace?
    if let workspaceId {
      guard let ws = workspaces.first(where: { $0.id == workspaceId }) else {
        return .failure(ControlError(code: -32004, message: "workspace not found"))
      }
      target = ws
    }
    session.applySetting(change, scope: scope == "workspace" ? .workspace : .global, target: target)
    return .success(["ok": true, "key": key, "value": Self.jsonValue(change.value), "scope": scope])
  }

  func controlCreateWorkspace(name: String, rootPath: String?, openedByJob: Bool)
    -> Result<Any, ControlError>
  {
    if let rejection = ControlDirectory.rejection("rootPath", rootPath) {
      return .failure(rejection)
    }
    let root = rootPath ?? SessionStore.defaultNewWorkspaceRoot
    guard let id = session.createWorkspace(name: name, rootPath: root, openedByJob: openedByJob)
    else {
      return .failure(ControlError(code: -32602, message: "workspace name is empty"))
    }
    let ws = current
    return .success(["workspaceId": id.uuidString, "name": ws.name, "rootPath": ws.rootPath])
  }

  func controlRenameWorkspace(workspaceId: UUID, name: String) -> Result<Any, ControlError> {
    guard let index = workspaces.firstIndex(where: { $0.id == workspaceId }) else {
      return .failure(ControlError(code: -32004, message: "workspace not found"))
    }
    guard !name.trimmingCharacters(in: .whitespaces).isEmpty else {
      return .failure(ControlError(code: -32602, message: "workspace name is empty"))
    }
    session.renameWorkspace(index, to: name)
    return .success(["ok": true])
  }

  func controlSetWorkspaceRoot(workspaceId: UUID, rootPath: String) -> Result<Any, ControlError> {
    if let rejection = ControlDirectory.rejection("rootPath", rootPath) {
      return .failure(rejection)
    }
    guard let index = workspaces.firstIndex(where: { $0.id == workspaceId }) else {
      return .failure(ControlError(code: -32004, message: "workspace not found"))
    }
    guard store.canChangeDir(index) else {
      return .failure(
        ControlError(code: -32000, message: "cannot change Home's directory"))
    }
    session.setWorkspaceDir(index, to: rootPath)
    return .success(["ok": true])
  }

  func controlRemoveWorkspace(workspaceId: UUID) -> Result<Any, ControlError> {
    guard let index = workspaces.firstIndex(where: { $0.id == workspaceId }) else {
      return .failure(ControlError(code: -32004, message: "workspace not found"))
    }
    guard !isTerminatingHarness else {
      return .failure(ControlServer.applicationTerminating)
    }
    switch store.removalBlocker(index) {
    case .home:
      return .failure(ControlError(code: -32000, message: "cannot remove Home"))
    case .lastRegularWorkspace:
      return .failure(
        ControlError(code: -32000, message: "cannot remove the last regular workspace"))
    case nil:
      break
    }
    session.closeWorkspace(index, origin: .controlAPI)
    return .success(["ok": true])
  }
}
