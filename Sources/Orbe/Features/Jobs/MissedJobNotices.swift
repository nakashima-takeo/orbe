import AppKit

final class MissedJobNotices {
  var notices: [JobNotice] = [] { didSet { updateMonitor() } }
  var onOperation: ((NSEvent) -> Void)?
  private var monitor: Any?

  deinit { monitor.map(NSEvent.removeMonitor) }

  func add(_ notice: JobNotice) { notices = notices.filter { $0 != notice } + [notice] }

  private func updateMonitor() {
    if notices.isEmpty {
      monitor.map(NSEvent.removeMonitor)
      monitor = nil
    } else if monitor == nil {
      monitor = NSEvent.addLocalMonitorForEvents(
        matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
      ) { [weak self] event in
        self?.onOperation?(event)
        return event
      }
    }
  }
}
