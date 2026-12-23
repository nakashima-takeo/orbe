import AppKit

/// 右クリックのメニューの対象に、メニューを開いている間だけ印を付ける。`NSMenu` は delegate を弱く持つので、メニューを
/// 返す側が持ち続ける。
@MainActor
final class MenuTargetMark<Target>: NSObject, NSMenuDelegate {
  /// 印を付ける（nil なら外す）。
  private let mark: (Target?) -> Void
  private var attached: (menu: NSMenu, target: Target)?
  private weak var opened: NSMenu?

  init(_ mark: @escaping (Target?) -> Void) {
    self.mark = mark
  }

  /// `menu` を開いている間、`target` に印を付ける。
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
