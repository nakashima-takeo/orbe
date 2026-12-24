import AppKit

extension NSMenu {
  /// 開く直前に AppKit が足した AutoFill の項目を取り除く（公開された識別子が無いので、AppKit が付ける識別子とアクション名で見分ける）。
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
