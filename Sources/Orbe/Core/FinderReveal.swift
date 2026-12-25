import AppKit

enum FinderReveal {
  nonisolated(unsafe) static var current: (URL) -> Void = {
    NSWorkspace.shared.activateFileViewerSelecting([$0])
  }

  static func show(_ url: URL) {
    current(url)
  }
}
