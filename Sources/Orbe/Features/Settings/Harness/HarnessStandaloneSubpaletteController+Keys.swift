import Foundation

extension HarnessStandaloneSubpaletteController {
  private var selectedRow: HarnessStandaloneRows.RowKind? {
    rows.indices.contains(host.selectedIndex) ? rows[host.selectedIndex] : nil
  }

  func handleActivate() {
    switch page {
    case .overview: activateRow()
    case .repositoryTrust: trustRepository()
    }
  }

  func handleRight() -> Bool {
    guard page == .overview, selectedRow == .untrustedGuide else { return false }
    activateRow()
    return true
  }

  func handleLeft() {
    if !handleEscape() { host.returnToRoot() }
  }

  func handleEscape() -> Bool {
    guard page == .repositoryTrust else { return false }
    show(.overview, selecting: .row(.untrustedGuide))
    return true
  }

  func handleDelete() {
    if page == .repositoryTrust { revokeRepository() }
  }

  private func activateRow() {
    guard selectedRow == .untrustedGuide, host.isRowEnabled(at: host.selectedIndex) else { return }
    show(.repositoryTrust)
  }
}
