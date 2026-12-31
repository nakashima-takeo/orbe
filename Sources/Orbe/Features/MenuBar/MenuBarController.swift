import AppKit
import Observation
import SwiftUI

final class MenuBarController: NSObject {
  private let store: AttentionStore
  private unowned let windowController: WindowController
  private let localization: LocalizationStore
  private let preferences: any PreferenceStoring
  private let quitAll: () -> Void
  private let statusItem: NSStatusItem
  private let iconResolver: AgentIconResolver
  private let fontResolver: ChromeFontResolver
  private let host: MenuBarItemHostingView
  private let ui = MenuBarUIState()
  private let driver = MenuBarArrivalDriver()
  private var dropdown: MenuBarDropdown?
  private var transientTimer: Timer?
  private var ticker: Timer?
  private var lastArrivedAt: Date?

  init(
    store: AttentionStore, windowController: WindowController, localization: LocalizationStore,
    preferences: any PreferenceStoring = AppPreferences.current, quitAll: @escaping () -> Void
  ) {
    self.store = store
    self.windowController = windowController
    self.localization = localization
    self.preferences = preferences
    self.quitAll = quitAll
    iconResolver = windowController.agentIconResolver
    fontResolver = windowController.fontResolver
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    host = MenuBarItemHostingView(
      rootView: MenuBarStatusView(
        store: store, ui: ui, phase: .closed, iconResolver: windowController.agentIconResolver))
    super.init()

    host.sizingOptions = .intrinsicContentSize
    if let button = statusItem.button {
      button.target = self
      button.action = #selector(statusItemClicked)
      button.addSubview(host)
      host.onIntrinsicSizeChange = { [weak self] in
        DispatchQueue.main.async { self?.syncItemSize() }
      }
      syncItemSize()
    }
    syncSystemAppearance()
    DistributedNotificationCenter.default().addObserver(
      self, selector: #selector(systemAppearanceChanged),
      name: NSNotification.Name("AppleInterfaceThemeChangedNotification"), object: nil)
    syncReduceMotion()
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(reduceMotionChanged),
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    observeTransient()
  }

  deinit {
    DistributedNotificationCenter.default().removeObserver(self)
    NSWorkspace.shared.notificationCenter.removeObserver(self)
    transientTimer?.invalidate()
    ticker?.invalidate()
  }

  private func syncItemSize() {
    let width = max(host.intrinsicContentSize.width, 1)
    statusItem.length = width
    let height = statusItem.button?.bounds.height ?? NSStatusBar.system.thickness
    host.frame = NSRect(x: 0, y: 0, width: width, height: max(height, 1))
  }

  @objc private func systemAppearanceChanged() {
    DispatchQueue.main.async { [weak self] in self?.syncSystemAppearance() }
  }

  private func syncSystemAppearance() {
    let dark = preferences.string(forKey: "AppleInterfaceStyle") == "Dark"
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
  }

  @objc private func reduceMotionChanged() {
    DispatchQueue.main.async { [weak self] in self?.syncReduceMotion() }
  }

  private func syncReduceMotion() {
    driver.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }

  @objc private func statusItemClicked() {
    if let transient = store.transient, !transient.retracted {
      driver.dismissed(at: Date())
      store.transientClicked()
      advance()
      windowController.window.bringToFront()
      switch transient.content {
      case .tab(let row): windowController.focusAttentionRow(row)
      case .job(let notice, _, _): windowController.openConversation(of: notice)
      }
      closeDropdown()
      return
    }
    if dropdown == nil { showDropdown() } else { closeDropdown() }
  }

  var isDropdownOpen: Bool { dropdown != nil }

  func showDropdown() {
    guard dropdown == nil, statusItem.isVisible else { return }
    guard let buttonWindow = statusItem.button?.window else { return }
    let d = MenuBarDropdown(
      store: store, localization: localization,
      permissionGranted: CmdDoubleTapMonitor.globalMonitoringPermitted,
      iconResolver: iconResolver, fontResolver: fontResolver)
    d.onSelectRow = { [weak self] row in
      guard let self else { return }
      self.closeDropdown()
      self.windowController.window.bringToFront()
      self.windowController.focusAttentionRow(row)
    }
    d.onSelectJobWait = { [weak self] row in
      guard let self else { return }
      self.closeDropdown()
      self.windowController.window.bringToFront()
      self.windowController.openConversation(of: row.notice)
    }
    d.onOpenOrbe = { [weak self] in
      guard let self else { return }
      self.closeDropdown()
      self.windowController.window.bringToFront()
    }
    d.onPermissionHint = { [weak self] in
      guard let self else { return }
      self.closeDropdown()
      self.windowController.window.bringToFront()
      self.windowController.showSettingsPalette()
    }
    d.onQuitAll = { [weak self] in
      guard let self else { return }
      self.closeDropdown()
      self.quitAll()
    }
    d.onClose = { [weak self] in
      self?.dropdown = nil
      self?.ui.dropdownOpen = false
    }
    dropdown = d
    ui.dropdownOpen = true
    d.show(anchoredTo: buttonWindow.frame, on: buttonWindow.screen)
  }

  func closeDropdown() {
    dropdown?.close()
  }

  private func observeTransient() {
    withObservationTracking {
      _ = store.transient?.content
      _ = store.transient?.arrivedAt
      _ = store.transient?.expiresAt
      _ = store.transient?.retracted
      _ = store.count
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        guard let self else { return }
        self.syncTransient()
        DispatchQueue.main.async { self.syncItemSize() }
        self.observeTransient()
      }
    }
    scheduleTransientExpiry()
  }

  private func syncTransient() {
    let arrivedAt = store.transient?.arrivedAt
    if arrivedAt != lastArrivedAt {
      lastArrivedAt = arrivedAt
      if let arrivedAt {
        driver.arrived(at: arrivedAt)
      } else {
        driver.closedOut()
      }
    } else if store.transient?.retracted == true, !driver.isCollapsing {
      driver.dismissed(at: Date())
    }
    scheduleTransientExpiry()
    render()
    syncTicker()
  }

  private func render() {
    host.rootView = MenuBarStatusView(
      store: store, ui: ui, phase: driver.phase, iconResolver: iconResolver)
    host.layoutSubtreeIfNeeded()
    syncItemSize()
  }

  private func startTicker() {
    guard ticker == nil else { return }
    let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
      self?.advance()
    }
    RunLoop.main.add(timer, forMode: .common)
    ticker = timer
  }

  private func stopTicker() {
    ticker?.invalidate()
    ticker = nil
  }

  private func syncTicker() {
    if driver.isAnimating { startTicker() } else { stopTicker() }
  }

  private func advance() {
    let collapsed = driver.tick(now: Date())
    if collapsed, store.transient?.arrivedAt == lastArrivedAt { store.transient = nil }
    render()
    syncTicker()
  }

  private func scheduleTransientExpiry() {
    transientTimer?.invalidate()
    transientTimer = nil
    guard let transient = store.transient, !transient.retracted, !driver.isCollapsing
    else { return }
    let interval = max(0.1, transient.expiresAt.timeIntervalSinceNow)
    let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
      self?.transientExpired()
    }
    RunLoop.main.add(timer, forMode: .common)
    transientTimer = timer
  }

  private func transientExpired() {
    guard let transient = store.transient, !transient.retracted else { return }
    if ui.itemHovered {
      store.transient?.expiresAt = Date().addingTimeInterval(2)
      return
    }
    driver.expired(at: Date())
    advance()
  }
}

@Observable final class MenuBarUIState {
  var dropdownOpen = false
  var itemHovered = false
}

private final class MenuBarItemHostingView: NSHostingView<MenuBarStatusView> {
  var onIntrinsicSizeChange: (() -> Void)?

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func invalidateIntrinsicContentSize() {
    super.invalidateIntrinsicContentSize()
    onIntrinsicSizeChange?()
  }
}
