import OrbeEditorCore

extension ScrollMotion {
  /// エディターでなめらかに送る送り方（デザインシステムのモーションの `slow` と標準の曲線）。
  static let editorSmooth = ScrollMotion.smooth(
    ScrollGlide(
      duration: Theme.Motion.slow, control1: Theme.Motion.easing.p1,
      control2: Theme.Motion.easing.p2))
}
