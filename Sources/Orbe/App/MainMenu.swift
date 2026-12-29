import AppKit

enum MainMenu {
  static func build(appName: String, language: Language) -> NSMenu {
    let main = NSMenu()
    main.addItem(appMenuItem(appName: appName, language: language))
    main.addItem(editMenuItem(language: language))
    return main
  }

  private static let servicesIdentifier = NSUserInterfaceItemIdentifier("services")

  static func servicesMenu(of main: NSMenu) -> NSMenu? {
    main.items.first?.submenu?.items.first { $0.identifier == servicesIdentifier }?.submenu
  }

  private static func appMenuItem(appName: String, language: Language) -> NSMenuItem {
    let item = NSMenuItem()
    let menu = NSMenu(title: appName)
    menu.addItem(
      withTitle: L10n.string(.menuCheckForUpdates, language),
      action: #selector(AppDelegate.checkForUpdates(_:)),
      keyEquivalent: "")
    menu.addItem(.separator())
    let services = menu.addItem(
      withTitle: L10n.string(.menuServices, language), action: nil, keyEquivalent: "")
    services.identifier = servicesIdentifier
    services.submenu = NSMenu(title: L10n.string(.menuServices, language))
    menu.addItem(.separator())
    menu.addItem(
      withTitle: L10n.format(.menuHide, language, appName),
      action: #selector(NSApplication.hide(_:)),
      keyEquivalent: "")
    let hideOthers = menu.addItem(
      withTitle: L10n.string(.menuHideOthers, language),
      action: #selector(NSApplication.hideOtherApplications(_:)),
      keyEquivalent: "h")
    hideOthers.keyEquivalentModifierMask = [.command, .option]
    menu.addItem(
      withTitle: L10n.string(.menuShowAll, language),
      action: #selector(NSApplication.unhideAllApplications(_:)),
      keyEquivalent: "")
    menu.addItem(.separator())
    menu.addItem(
      withTitle: L10n.format(.menuQuit, language, appName),
      action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q")
    item.submenu = menu
    return item
  }

  private static func editMenuItem(language: Language) -> NSMenuItem {
    let item = NSMenuItem()
    let menu = NSMenu(title: L10n.string(.menuEdit, language))
    menu.addItem(
      withTitle: L10n.string(.menuUndo, language), action: Selector(("undo:")), keyEquivalent: "z")
    let redo = menu.addItem(
      withTitle: L10n.string(.menuRedo, language), action: Selector(("redo:")), keyEquivalent: "z")
    redo.keyEquivalentModifierMask = [.command, .shift]
    menu.addItem(.separator())
    menu.addItem(
      withTitle: L10n.string(.menuCut, language), action: #selector(NSText.cut(_:)),
      keyEquivalent: "x")
    menu.addItem(
      withTitle: L10n.string(.menuCopy, language), action: #selector(NSText.copy(_:)),
      keyEquivalent: "c")
    menu.addItem(
      withTitle: L10n.string(.menuPaste, language), action: #selector(NSText.paste(_:)),
      keyEquivalent: "v")
    menu.addItem(NSMenuItem.separator())
    menu.addItem(
      withTitle: L10n.string(.menuSelectAll, language),
      action: #selector(NSResponder.selectAll(_:)),
      keyEquivalent: "a")
    item.submenu = menu
    return item
  }
}
