import AppKit

@MainActor
final class MenuTargetMark<Target>: NSObject, NSMenuDelegate {
  private let mark: (Target?) -> Void
  private var attached: (menu: NSMenu, target: Target)?
  private weak var opened: NSMenu?

  init(_ mark: @escaping (Target?) -> Void) {
    self.mark = mark
  }

  func attach(_ target: Target, to menu: NSMenu) {
    menu.delegate = self
    attached = (menu, target)
  }

  func menuWillOpen(_ menu: NSMenu) {
    guard let attached, attached.menu === menu else { return }
    opened = menu
    mark(attached.target)
  }

  func menuDidClose(_ menu: NSMenu) {
    guard opened === menu else { return }
    opened = nil
    mark(nil)
  }
}
