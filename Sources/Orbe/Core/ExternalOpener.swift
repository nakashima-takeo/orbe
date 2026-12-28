import AppKit
import UniformTypeIdentifiers

enum ExternalOpener {
  enum Target: Equatable {
    case url(URL)
    case typed(URL, UTType)
    case folder(URL)
  }

  nonisolated(unsafe) static var current: (Target) -> Bool = live

  static func open(_ url: URL) {
    _ = current(.url(url))
  }

  @discardableResult
  static func open(_ url: URL, for type: UTType) -> Bool {
    current(.typed(url, type))
  }

  static func openFolder(_ url: URL) {
    _ = current(.folder(url))
  }

  private static func live(_ target: Target) -> Bool {
    let workspace = NSWorkspace.shared
    switch target {
    case .url(let url):
      return workspace.open(url)
    case .typed(let url, let type):
      guard let app = workspace.urlForApplication(toOpen: type) else { return false }
      workspace.open(
        [url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
      return true
    case .folder(let url):
      return workspace.selectFile(nil, inFileViewerRootedAtPath: url.path)
    }
  }
}
