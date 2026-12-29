import AppKit

extension NSMenu {
  public func removeAutoFillItems() {
    for item in items.reversed() where item.isAutoFill {
      removeItem(item)
    }
  }
}

extension NSMenuItem {
  fileprivate var isAutoFill: Bool {
    let names = [identifier?.rawValue, action.map(NSStringFromSelector)].compactMap { $0 }
    return names.contains { $0.localizedCaseInsensitiveContains("autofill") }
  }
}
