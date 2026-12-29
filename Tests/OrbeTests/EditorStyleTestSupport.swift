import OrbeEditorCore

@testable import Orbe

extension EditorStyle {
  @MainActor static func unwrapped() -> TextSurfaceStyle {
    var style = make()
    style.wrapLimit = 0
    return style
  }
}
