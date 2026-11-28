import OrbeEditorCore

/// 面に載せる見え方——表示の構成・並び（差し込みの出どころを含む）・文書の行差分の上限を 1 つの値にしたもの。コードの
/// 見え方（`code`）と diff の見え方があり、見え方は丸ごと置き換える（付け外しを 1 つずつ行わない——古い並びの残りを
/// 構造で無くす）。載せるのは、面を見せる側（文書を本体に見せる pane・並びを置く diff）で、見せる前に自分の見え方を
/// 載せる——見せるのをやめる側は、見え方を戻さない。編集できるかは見え方に含めない——文書の種類が決める（ファイルの文書の面は編集でき、git の版の本文の
/// 面は読むだけ）。スクロールの共有も見え方に含めない——並列の相手の面は diff が持ち、diff がその面を閉じれば共有が外れる。
struct SurfaceLook {
  var presentation: SurfacePresentation
  var rows: SurfaceRows
  var hunkLimit: LineDiff.Limit

  /// コードの見え方（文書の本体）——コードの構成・並びなし・ガターの上限。
  static let code = SurfaceLook(
    presentation: .code, rows: SurfaceRows(), hunkLimit: LineDiff.gutter)

  /// 面 `surface`（と、それを持つ文書 `document`）に載せる。同じ値の押し直しは面と文書が何もしない。
  @MainActor
  func apply(to surface: any TextSurface, document: EditorDocument?) {
    surface.setPresentation(presentation, rows: rows)
    document?.hunkLimit = hunkLimit
  }
}
