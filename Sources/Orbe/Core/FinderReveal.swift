import AppKit

/// ファイルとフォルダを Finder で選んで見せる窓口。
/// テスト隔離では `TestIsolation.beginCase()` が、記録するだけの実装へ差し替える。
enum FinderReveal {
  nonisolated(unsafe) static var current: (URL) -> Void = {
    NSWorkspace.shared.activateFileViewerSelecting([$0])
  }

  static func show(_ url: URL) {
    current(url)
  }
}
