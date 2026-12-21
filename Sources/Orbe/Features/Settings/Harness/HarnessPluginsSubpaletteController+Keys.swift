import Foundation

/// 「プラグイン」サブパレットのキー操作。役割の優先順編集面では `HarnessRolePriorityPage` へ委ねる。
extension HarnessPluginsSubpaletteController {
  private var selectedListRow: HarnessPluginRows.ListRowKind? {
    listRows.indices.contains(host.selectedIndex) ? listRows[host.selectedIndex] : nil
  }

  private var selectedDetailRow: HarnessPluginRows.DetailRowKind? {
    detailRows.indices.contains(host.selectedIndex) ? detailRows[host.selectedIndex] : nil
  }

  func handleActivate() {
    switch page {
    case .list:
      activateListRow()
    case .detail(let name):
      activateDetailRow(name: name)
    case .repositoryTrust:
      trustRepository()
    case .rolePriority:
      rolePriority?.activate()
    }
  }

  func handleRight() -> Bool {
    switch page {
    case .list:
      switch selectedListRow {
      case .untrustedGuide, .plugin: break
      default: return false
      }
      activateListRow()
      return true
    case .detail(let name):
      switch selectedDetailRow {
      case .untrustedGuide, .globalEnablement, .workspaceEnablement, .role: break
      default: return false
      }
      activateDetailRow(name: name)
      return true
    case .repositoryTrust:
      return false
    case .rolePriority:
      return rolePriority?.right() ?? false
    }
  }

  func handleLeft() {
    switch page {
    case .list:
      host.returnToRoot()
    default:
      _ = goBack()
    }
  }

  func handleEscape() -> Bool {
    page == .list ? false : goBack()
  }

  /// 1 段上の画面へ戻る。ピッカーを開いた優先順編集では `Esc` だけがピッカーを閉じる。
  private func goBack() -> Bool {
    switch page {
    case .list:
      return false
    case .detail(let name):
      show(.list, selecting: .list(.plugin(name)))
    case .repositoryTrust(let target):
      returnFromTrust(target)
    case .rolePriority(let plugin, let role):
      if rolePriority?.closePicker() != true {
        show(.detail(plugin), selecting: .detail(.role(role)))
      }
    }
    return true
  }

  func handleDelete() {
    switch page {
    case .detail(let name):
      guard selectedDetailRow == .workspaceEnablement, context.configStore.isAvailable,
        config.resolvePluginEnablement(for: name, workspaceId: context.workspaceId)
          .workspaceOverride != nil
      else { return }
      let workspaceId = context.workspaceId
      write(selecting: .detail(.workspaceEnablement)) {
        _ = try context.configStore.removeWorkspacePluginOverride(
          for: name, workspaceId: workspaceId)
      }
    case .repositoryTrust:
      revokeRepository()
    case .rolePriority:
      rolePriority?.delete()
    case .list:
      break
    }
  }

  func handleTab(forward: Bool) -> Bool {
    guard case .rolePriority = page else { return false }
    return rolePriority?.toggleScope() ?? false
  }

  func handleTapSegment(_ index: Int) {
    guard case .rolePriority = page else { return }
    rolePriority?.tapSegment(index)
  }

  func handleOptionUp() -> Bool { moveRolePriorityRow(up: true) }
  func handleOptionDown() -> Bool { moveRolePriorityRow(up: false) }

  private func moveRolePriorityRow(up: Bool) -> Bool {
    guard case .rolePriority = page else { return false }
    return rolePriority?.move(up: up) ?? false
  }

  func handleQueryChange() {
    switch page {
    case .list:
      pendingSelection = .firstEnabled
      host.requestRebuild(refocus: false)
    case .rolePriority:
      rolePriority?.queryChanged()
    case .detail, .repositoryTrust:
      break
    }
  }

  private func activateListRow() {
    switch selectedListRow {
    case .untrustedGuide:
      show(.repositoryTrust(.list))
    case .plugin(let name):
      show(.detail(name))
    case .errorBanner, .collisions, .layerDiagnostics, .empty, nil:
      break
    }
  }

  private func activateDetailRow(name: String) {
    guard let row = selectedDetailRow, host.isRowEnabled(at: host.selectedIndex) else { return }
    switch row {
    case .untrustedGuide:
      show(.repositoryTrust(.detail(name)))
    case .globalEnablement:
      let current = config.resolvePluginEnablement(for: name, workspaceId: context.workspaceId)
      write(selecting: .detail(.globalEnablement)) {
        try context.configStore.setPluginEnabled(
          !current.isGloballyEnabled, for: name, scope: .global)
      }
    case .workspaceEnablement:
      let current = config.resolvePluginEnablement(for: name, workspaceId: context.workspaceId)
      let workspaceId = context.workspaceId
      write(selecting: .detail(.workspaceEnablement)) {
        try context.configStore.setPluginEnabled(
          !current.isEnabled, for: name, scope: .workspace(workspaceId))
      }
    case .role(let role):
      openRolePriority(plugin: name, role: role)
    case .errorBanner, .enablementHeader, .rolesHeader, .rolesHidden:
      break
    }
  }
}
