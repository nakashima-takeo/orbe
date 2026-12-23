import AppKit

/// 既定のブラウザ（`https` を開くアプリ）でファイルを開く窓口。HTML ファイルの既定のアプリは、エディターのこともあるので使わない。
/// テスト隔離では `TestIsolation.beginCase()` が、記録するだけの実装へ差し替える。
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

  /// `file` を開く。ファイルが無い・ブラウザが無いなどで開けなければ、`onFailure` に理由を渡す。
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
