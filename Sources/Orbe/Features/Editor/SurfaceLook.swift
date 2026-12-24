import OrbeEditorCore

/// 面に載せる見え方——表示の構成と並び（差し込みの出どころを含む）を 1 つの値にしたもの。コードの見え方（`code`）と
/// diff の見え方があり、見え方は丸ごと置き換える（付け外しを 1 つずつ行わない——古い並びの残りを構造で無くす）。載せる
/// のは、面を見せる側（文書を本体に見せる pane・並びを置く diff）で、見せる前に自分の見え方を載せる——見せるのをやめる
/// 側は、見え方を戻さない。次のものは見え方に含めない。
/// - 編集できるか: 文書の種類が決める（ファイルの文書の面は編集でき、git の版の本文の面は読むだけ）。
/// - スクロールの共有: 並列の相手の面は diff が持ち、diff がその面を閉じれば共有が外れる。
/// - 文書がハンクを取る比べ方: diff がその文書のハンクを追っている間だけ diff のための比べ方で、diff が切り替える。
struct SurfaceLook {
  var presentation: SurfacePresentation
  var rows: SurfaceRows

  /// コードの見え方（文書の本体）——コードの構成（`showsMinimap` が偽ならミニマップだけを除く）で、並びは持たない。
  static func code(showsMinimap: Bool) -> SurfaceLook {
    var presentation = SurfacePresentation.code
    presentation.showsMinimap = showsMinimap
    return SurfaceLook(presentation: presentation, rows: SurfaceRows())
  }

  /// 面 `surface` に載せる。同じ値の押し直しは面が何もしない。
  @MainActor
  func apply(to surface: any TextSurface) {
    surface.setPresentation(presentation, rows: rows)
  }
}
