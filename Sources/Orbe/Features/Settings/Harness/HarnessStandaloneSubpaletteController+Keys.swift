import Foundation

/// 「ローカル単発」サブパレットのキー操作。役割の優先順編集面では `HarnessRolePriorityPage` へ委ねる。
extension HarnessStandaloneSubpaletteController {
  private var selectedRow: HarnessStandaloneRows.RowKind? {
    rows.indices.contains(host.selectedIndex) ? rows[host.selectedIndex] : nil
  }

  func handleActivate() {
    switch page {
    case .overview: activateRow()
    case .repositoryTrust: trustRepository()
    case .rolePriority: rolePriority?.activate()
    }
  }

  func handleRight() -> Bool {
    switch page {
    case .overview:
      switch selectedRow {
      case .untrustedGuide, .role: break
      default: return false
      }
      activateRow()
      return true
    case .repositoryTrust:
      return false
    case .rolePriority:
      return rolePriority?.right() ?? false
    }
  }

  func handleLeft() {
    if page == .overview {
      host.returnToRoot()
    } else {
      goBack()
    }
  }

  func handleEscape() -> Bool {
    guard page != .overview else { return false }
    goBack()
    return true
  }

  /// 1 段上の画面へ戻る。ピッカーを開いた優先順編集では、まずピッカーだけを閉じる。
  private func goBack() {
    switch page {
    case .overview:
      break
    case .repositoryTrust:
      show(.overview, selecting: .row(.untrustedGuide))
    case .rolePriority(let role):
      if rolePriority?.closePicker() != true {
        show(.overview, selecting: .row(.role(role)))
      }
    }
  }

  func handleDelete() {
    switch page {
    case .overview: break
    case .repositoryTrust: revokeRepository()
    case .rolePriority: rolePriority?.delete()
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
    guard case .rolePriority = page else { return }
    rolePriority?.queryChanged()
  }

  private func activateRow() {
    guard let row = selectedRow, host.isRowEnabled(at: host.selectedIndex) else { return }
    switch row {
    case .untrustedGuide:
      show(.repositoryTrust)
    case .role(let role):
      openRolePriority(role)
    case .errorBanner, .rolesHeader, .noRoles:
      break
    }
  }
}
