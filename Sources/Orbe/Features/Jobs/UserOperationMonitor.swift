import AppKit

final class UserOperationMonitor {
  var isActive = false {
    didSet { if isActive != oldValue { updateMonitor() } }
  }
  var onOperation: () -> Void = {}
  private weak var window: NSWindow?
  private var monitor: Any?

  init(window: NSWindow) { self.window = window }

  deinit { monitor.map(NSEvent.removeMonitor) }

  private func updateMonitor() {
    monitor.map(NSEvent.removeMonitor)
    monitor = nil
    guard isActive else { return }
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
    ) { [weak self] event in
      if let self, let window, event.window === window { onOperation() }
      return event
    }
  }
}
