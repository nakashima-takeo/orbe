import Foundation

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
      case .untrustedGuide, .globalEnablement, .workspaceEnablement: break
      default: return false
      }
      activateDetailRow(name: name)
      return true
    case .repositoryTrust:
      return false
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

  private func goBack() -> Bool {
    switch page {
    case .list:
      return false
    case .detail(let name):
      show(.list, selecting: .list(.plugin(name)))
    case .repositoryTrust(let target):
      returnFromTrust(target)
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
    case .list:
      break
    }
  }

  func handleQueryChange() {
    guard page == .list else { return }
    pendingSelection = .firstEnabled
    host.requestRebuild(refocus: false)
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
    case .errorBanner, .enablementHeader:
      break
    }
  }
}
