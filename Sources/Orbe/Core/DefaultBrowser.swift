import AppKit

enum DefaultBrowser {
  typealias Failure = @MainActor (any Error) -> Void

  nonisolated(unsafe) static var current: (URL, @escaping Failure) -> Void = { file, onFailure in
    let workspace = NSWorkspace.shared
    guard let scheme = URL(string: "https:"), let app = workspace.urlForApplication(toOpen: scheme)
    else {
      Task { await onFailure(CocoaError(.fileNoSuchFile)) }
      return
    }
    workspace.open(
      [file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()
    ) { _, error in
      guard let error else { return }
      Task { await onFailure(error) }
    }
  }

  @MainActor
  static func open(_ file: URL, onFailure: @escaping Failure) {
    do {
      _ = try file.checkResourceIsReachable()
    } catch {
      return onFailure(error)
    }
    current(file, onFailure)
  }
}
