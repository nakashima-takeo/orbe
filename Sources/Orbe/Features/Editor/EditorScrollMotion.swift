import OrbeEditorCore

extension ScrollMotion {
  static let editorSmooth = ScrollMotion.smooth(
    ScrollGlide(
      duration: Theme.Motion.slow, control1: Theme.Motion.easing.p1,
      control2: Theme.Motion.easing.p2))
}
