import Foundation

extension HarnessPluginsSubpaletteController {
  var currentSelection: PendingSelection? {
    switch page {
    case .list: selectedListRow.map(PendingSelection.list)
    case .detail: selectedDetailRow.map(PendingSelection.detail)
    case .registration: selectedRegistrationRow.map(PendingSelection.registration)
    case .selection: selectedSelectionRow.map(PendingSelection.selection)
    case .repositoryTrust: nil
    }
  }

  private var selectedListRow: HarnessPluginRows.ListRowKind? {
    listRows.indices.contains(host.selectedIndex) ? listRows[host.selectedIndex] : nil
  }

  var selectedDetailRow: HarnessPluginRows.DetailRowKind? {
    detailRows.indices.contains(host.selectedIndex) ? detailRows[host.selectedIndex] : nil
  }

  func handleActivate() {
    switch page {
    case .list:
      activateListRow()
    case .detail(let name):
      activateDetailRow(name: name)
    case .registration:
      activateRegistrationRow()
    case .selection:
      activateSelectionRow()
    case .repositoryTrust:
      trustRepository()
    }
  }

  func handleRight() -> Bool {
    switch page {
    case .list:
      switch selectedListRow {
      case .untrustedGuide, .plugin, .register: break
      default: return false
      }
      activateListRow()
      return true
    case .detail(let name):
      switch selectedDetailRow {
      case .untrustedGuide, .globalEnablement, .workspaceEnablement, .autoUpdate: break
      default: return false
      }
      activateDetailRow(name: name)
      return true
    case .registration, .selection, .repositoryTrust:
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
    case .registration, .selection:
      returnFromRegistration()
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
    case .list, .registration, .selection:
      break
    }
  }

  func handleQueryChange() {
    switch page {
    case .list: pendingSelection = .firstEnabled
    case .registration:
      errorMessage = nil
      pendingSelection = .registration(.remote)
    case .selection: pendingSelection = .firstSelectableItem
    case .detail, .repositoryTrust: return
    }
    host.requestRebuild(refocus: false)
  }

  private func activateListRow() {
    switch selectedListRow {
    case .untrustedGuide:
      show(.repositoryTrust(.list))
    case .plugin(let name):
      show(.detail(name))
    case .register:
      openRegistration()
    case .errorBanner, .layerDiagnostics, .empty, nil:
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
    case .autoUpdate:
      guard let gitHub = registeredPlugin(name)?.gitHub else { return }
      write(selecting: .detail(.autoUpdate)) {
        try context.pluginCoordinator.setAutoUpdate(name, !gitHub.autoUpdate)
      }
    case .update:
      activateUpdateRow(name)
    case .unregister:
      write(selecting: .detail(.unregister)) {
        try context.pluginCoordinator.unregister(name)
      }
    case .errorBanner, .enablementHeader, .sourceHeader, .autoUpdateFailure:
      break
    }
  }
}
