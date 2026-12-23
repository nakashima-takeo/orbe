import GhosttyKit

extension SurfaceView {
  /// テキストを貼り付けとして入れる（⌘V と同じく、端末の中のプログラムが対応していればブラケットペーストの囲みが付く）。
  /// surface が無ければ何もしない。
  func pasteText(_ text: String) {
    guard let surface = surfacePtr else { return }
    text.withCString { ghostty_surface_text(surface, $0, UInt(text.utf8.count)) }
  }
}
