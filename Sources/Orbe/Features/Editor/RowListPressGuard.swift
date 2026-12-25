import AppKit

@MainActor
final class RowListPressGuard {
  private weak var window: NSWindow?
  private let frame: NSRect
  private let admits: (NSEvent) -> Bool
  private var monitor: Any?
  private var resignObserver: NSObjectProtocol?

  init(window: NSWindow, frame: NSRect, admits: @escaping (NSEvent) -> Bool) {
    self.window = window
    self.frame = frame
    self.admits = admits
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: [
        .leftMouseDown, .mouseMoved, .leftMouseDragged, .mouseEntered, .mouseExited, .keyDown,
        .scrollWheel,
      ]
    ) { [weak self] event in
      MainActor.assumeIsolated { self.map { $0.filter(event) } ?? event }
    }
    resignObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didResignKeyNotification, object: window, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.end() }
    }
  }

  deinit {
    MainActor.assumeIsolated { end() }
  }

  func end() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    resignObserver = nil
  }

  private func filter(_ event: NSEvent) -> NSEvent? {
    guard let window, event.window === window else { return event }
    switch event.type {
    case .leftMouseDown:
      guard frame.contains(event.locationInWindow) else {
        end()
        return event
      }
      return admits(event) ? event : nil
    case .keyDown, .scrollWheel:
      end()
    default:
      if !frame.contains(event.locationInWindow) { end() }
    }
    return event
  }
}
