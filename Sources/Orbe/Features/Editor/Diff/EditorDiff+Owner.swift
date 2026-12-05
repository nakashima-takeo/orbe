import Foundation
import OrbeEditorCore

/// 持ち主（セッションと差分の並び）からの知らせ——新しい側の文書の付け替え（cd で連が畳まれた）・未保存の変化・見えている
/// 間の始まりと終わり・積んだ作り直し。
extension EditorDiff {
  /// 新しい側を、同じ実体の文書 `next` にする（セッションが勝ち負けを決めた勝者。文書を持っていなければ、作業ツリーの
  /// 姿より未保存の `next` が先に立つ）。前の文書は手放さない（結線の後始末はセッションがまとめてする）。作り直しは
  /// 積むだけで、見せていれば `settle` で行う。新しい側に文書を使わない diff では何もしない。
  func replaceDocument(with next: EditorDocument) {
    let previous = document
    guard source.replaceDocument(with: next) else { return }
    documentDidSwitch(from: previous)
    stale = true
  }

  /// 新しい側の文書の未保存が変わった（セッションが配る）。未保存の間に保留した作業ツリーの読み直しを、未保存でなくなった
  /// 時点で行う。
  func documentDirtyDidChange() {
    source.documentDirtyDidChange()
  }

  /// 本体に出ていて面が見えている間の始まりと終わり（pane が対で呼ぶ。→ `EditorDiffSource.beginWatching`）。
  func beginWatching() { source.beginWatching() }
  func endWatching() { source.endWatching() }

  /// 積んだ作り直しを、見せていれば今行う。
  func settle() {
    guard stale, presented != nil else { return }
    refresh()
  }
}
