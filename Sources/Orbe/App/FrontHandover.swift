import AppKit

enum FrontHandover {
  static func isPossible(
    from front: NSRunningApplication?, among apps: [NSRunningApplication]
  ) -> Bool {
    guard let front, front.activationPolicy == .regular else { return false }
    return front != .current
      || apps.contains {
        $0 != .current && $0.activationPolicy == .regular && $0.isFinishedLaunching && !$0.isHidden
      }
  }

  static func observe(_ onChange: @escaping () -> Void) -> [NSObjectProtocol] {
    [
      NSWorkspace.shared.observe(\.frontmostApplication) { _, _ in onChange() },
      NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: nil
      ) { _ in onChange() },
    ]
  }
}
