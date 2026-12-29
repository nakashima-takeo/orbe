import AppKit

enum ActionMenu {
  struct Item {
    let title: String
    let isEnabled: Bool
    let action: () -> Void

    init(_ title: String, _ isEnabled: Bool, _ action: @escaping () -> Void) {
      self.title = title
      self.isEnabled = isEnabled
      self.action = action
    }
  }

  static func make(_ sections: [[Item]]) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    for section in sections where !section.isEmpty {
      if menu.numberOfItems > 0 { menu.addItem(.separator()) }
      for item in section {
        let entry = ActionItem(title: item.title, action: item.action)
        entry.isEnabled = item.isEnabled
        menu.addItem(entry)
      }
    }
    return menu
  }

  private final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, action: @escaping () -> Void) {
      handler = action
      super.init(title: title, action: #selector(fire), keyEquivalent: "")
      target = self
    }
    required init(coder: NSCoder) { fatalError("not supported") }

    @objc private func fire() { handler() }
  }
}
