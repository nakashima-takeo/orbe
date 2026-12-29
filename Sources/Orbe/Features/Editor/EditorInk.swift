import SwiftUI

struct EditorInk {
  private let dark: Bool

  init(_ scheme: ColorScheme) { dark = scheme == .dark }

  func sunk(_ alpha: Double) -> Color {
    Color.theme.sunkInk.opacity(dark ? alpha : alpha * Theme.Opacity.editorSunkLight)
  }

  func fill(_ alpha: Double) -> Color {
    Color.theme.surfaceInk.opacity(Self.fillAlpha(alpha, dark: dark))
  }

  static func fillAlpha(_ alpha: Double, dark: Bool) -> Double {
    dark ? alpha : alpha * Theme.Opacity.editorFillLight
  }

  func hairline(_ alpha: Double) -> Color {
    Color.theme.borderInk.opacity(dark ? alpha : alpha * Theme.Opacity.editorHairlineLight)
  }
}
