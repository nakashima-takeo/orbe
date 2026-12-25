import GhosttyKit

extension SurfaceView {
  func pasteText(_ text: String) {
    guard let surface = surfacePtr else { return }
    text.withCString { ghostty_surface_text(surface, $0, UInt(text.utf8.count)) }
  }
}
