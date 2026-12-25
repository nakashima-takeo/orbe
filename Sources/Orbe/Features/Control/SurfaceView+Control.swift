extension SurfaceView {
  func controlReadText(scrollback: Bool) -> String? {
    surface?.readText(scrollback: scrollback)
  }

  func controlSendKey(_ input: SurfaceKeyInput) {
    surface?.press(input)
  }
}
