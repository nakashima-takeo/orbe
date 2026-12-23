import OrbeEditorCore
import SwiftUI

/// エディター面の本体が空のときの SwiftUI ルート——Files と Changes の空・使えないときの表示（→ `EditorEmptyView`）。器の中の
/// 別 root なので環境は明示注入する。押下は面が受ける（器の中身は静止していて、押せる物を持たない）。
struct EditorFaceRoot: View {
  let localization: LocalizationStore
  var screen = EditorEmptyView.Screen.files
  /// 空・使えないときの表示が読む、ソース管理パネルの状態（根が替われば pane が root ごと作り直す）。
  let scm: ScmPanel
  /// エディター面の直下に重なるタブ面の種別（端末／ハーネス）。
  var underlayKind = EditorUnderlayKind.terminal

  var body: some View {
    EditorEmptyView(screen: screen, scm: scm, underlayKind: underlayKind)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .environment(\.localization, localization)
  }
}

/// pane の本体の種類——文書のコード表示（文書の並び）・文書の整形表示・差分の並び（面の並び）・PR の案内（PR の画面で差分の並びが無いとき）・空状態（Files と
/// Changes）。本体の矩形・焦点の行き先・当たり・ファイル内検索の欄はこの種類で分かれる。
enum EditorBody {
  case document(DocumentStack)
  case rendered(RenderedDocument)
  case diff(EditorDiffList)
  case pullRequestNotice
  case empty

  /// `other` と同じ本体か（同じ文書の同じ見せ方・同じ差分の並び・どちらも PR の案内・どちらも空）。
  func isSame(as other: EditorBody) -> Bool {
    switch (self, other) {
    case (.document(let x), .document(let y)): x === y
    case (.rendered(let x), .rendered(let y)): x === y
    case (.diff(let x), .diff(let y)): x === y
    case (.pullRequestNotice, .pullRequestNotice), (.empty, .empty): true
    default: false
    }
  }
}
