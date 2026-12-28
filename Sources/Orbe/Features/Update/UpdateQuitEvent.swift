import AppKit
import Sparkle

enum UpdateQuitEvent {
  // Sparkle は、別のプロセスの Updater.app から終了を頼む。
  private static let updater = Bundle(
    url: Bundle(for: SPUUpdater.self).bundleURL.appendingPathComponent(
      "Updater.app", isDirectory: true))?.bundleIdentifier

  static var isCurrent: Bool { isFromUpdater(NSAppleEventManager.shared().currentAppleEvent) }

  static func isFromUpdater(_ event: NSAppleEventDescriptor?) -> Bool {
    guard let updater,
      let sender = event?.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value
    else { return false }
    return NSRunningApplication(processIdentifier: sender)?.bundleIdentifier == updater
  }
}
