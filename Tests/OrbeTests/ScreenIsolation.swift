import AppKit

@MainActor
final class ScreenIsolation {
  struct State {
    var isActive: Bool
    var windowsOnDisplays: [ObjectIdentifier: String]

    @MainActor
    static func current() -> State {
      let app = NSApplication.shared
      var windows: [ObjectIdentifier: String] = [:]
      for window in app.windows where window.isShownOnADisplay {
        windows[ObjectIdentifier(window)] = "\(type(of: window)) \(window.frame)"
      }
      return State(isActive: app.isActive, windowsOnDisplays: windows)
    }

    func breaches(since start: State) -> [String] {
      var breaches: [String] = []
      if isActive, !start.isActive { breaches.append("アプリが前面になった") }
      let added = windowsOnDisplays.filter { start.windowsOnDisplays[$0.key] == nil }
      for window in added.values.sorted() {
        breaches.append(
          "窓がディスプレイの範囲と重なって並んだ（\(window)）。窓は並べない。マウスの配送が要るテストだけ placeOffscreen を通す")
      }
      return breaches
    }
  }

  private let startPolicy = NSApplication.shared.activationPolicy()
  private let start = State.current()
  private var breaches: [String] = []
  private var sheetObserver: NSObjectProtocol?
  private var runLoopObserver: CFRunLoopObserver?

  init() {
    sheetObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willBeginSheetNotification, object: nil, queue: nil
    ) { [weak self] notification in
      let parent = String(describing: type(of: notification.object as AnyObject))
      MainActor.assumeIsolated {
        guard let self else { return }
        self.note(
          "本物のシートが出た（親の窓: \(parent)）。確認を出すコードを通るテストは、エディターの面を OrbeWindowFake に載せ、"
            + "WindowController には OrbeWindowFake を渡す")
      }
    }
    let onPass: (CFRunLoopObserver?, CFRunLoopActivity) -> Void = { [weak self] _, _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.note(breachesOf: State.current())
      }
    }
    let activities: CFRunLoopActivity = [.beforeWaiting, .exit]
    runLoopObserver = CFRunLoopObserverCreateWithHandler(nil, activities.rawValue, true, 0, onPass)
    CFRunLoopAddObserver(CFRunLoopGetMain(), runLoopObserver, .commonModes)
  }

  private func note(_ breach: String) {
    if !breaches.contains(breach) { breaches.append(breach) }
  }

  private func note(breachesOf now: State) {
    for breach in now.breaches(since: start) { note(breach) }
  }

  func finish(recording record: (String) -> Void) {
    if let sheetObserver { NotificationCenter.default.removeObserver(sheetObserver) }
    if let runLoopObserver { CFRunLoopObserverInvalidate(runLoopObserver) }
    let app = NSApplication.shared
    let policy = app.activationPolicy()
    if policy != startPolicy {
      note("アクティベーションポリシーが変わった（\(startPolicy.name) → \(policy.name)）")
    }
    let end = State.current()
    note(breachesOf: end)
    if policy != startPolicy { app.setActivationPolicy(startPolicy) }
    if end.isActive { app.deactivate() }
    for window in app.windows
    where window.isShownOnADisplay && start.windowsOnDisplays[ObjectIdentifier(window)] == nil {
      window.orderOut(nil)
    }
    for breach in breaches { record("画面と前面の隔離: \(breach)") }
  }
}

extension NSWindow {
  var isShownOnADisplay: Bool {
    isVisible
      && NSScreen.screens.contains { screen in
        let common = screen.frame.intersection(frame)
        return common.width > 0 && common.height > 0
      }
  }
}

extension NSApplication.ActivationPolicy {
  fileprivate var name: String {
    switch self {
    case .regular: "regular"
    case .accessory: "accessory"
    case .prohibited: "prohibited"
    @unknown default: "rawValue \(rawValue)"
    }
  }
}
