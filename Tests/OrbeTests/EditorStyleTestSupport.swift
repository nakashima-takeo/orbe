import OrbeEditorCore

@testable import Orbe

extension EditorStyle {
  /// 折り返す字の量の上限が 0 の見え方——どの本文も折り返さず、横にスクロールする面（上限を超えた文書と同じ面）を、
  /// 小さい本文で作る。
  @MainActor static func unwrapped() -> TextSurfaceStyle {
    var style = make()
    style.wrapLimit = 0
    return style
  }
}
