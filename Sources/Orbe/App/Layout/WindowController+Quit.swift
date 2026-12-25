import AppKit

extension WindowController {
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    RunLoop.main.perform { NSApp.terminate(nil) }
    return false
  }
}
