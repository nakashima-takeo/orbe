import AppKit
import OrbeEditorCore

/// 未保存の関門——閉じれば失われる文書を集め、捨てる前の確認を出す。タブを閉じる・workspace を閉じるの
/// 2 入口が sheet で共有し、終了の関門（`AppDelegate`）は集める側だけを使ってモーダルで確認する。
/// 解決の規則は `UnsavedGate`。
extension WindowController {
  /// 全 workspace の全連で、閉じれば失われる文書（未保存の列）。終了の関門と、worktree の掃除の使用中の判定が読む。
  func unsavedDocuments() -> [EditorDocument] {
    workspaces.flatMap(store.groups(in:)).flatMap { $0.unsavedDocuments() }
  }

  /// 未保存の確認を sheet で出し、保存／保存しないで進んでよければ `proceed` を呼ぶ（保存が外部変更で
  /// 失敗すれば呼ばない）。応答時に終了確定済みまたは対象消滅（`currentUnsaved() == nil`）なら保存せず
  /// `onCancel` を呼び、成立時も提示文書のうち現在も対象に属する未保存文書のみを解決へ渡す。タブを閉じる・
  /// workspace を閉じるの 2 入口が共有する。sheet は非同期に確定する——`tab.close` は main-queue の
  /// ブロックから届き、その中のモーダルは端末描画と制御 API を止める（`windowShouldClose` の注記）。
  func confirmDiscard(
    _ unsaved: [EditorDocument],
    currentUnsaved: @escaping () -> [EditorDocument]?,
    then proceed: @escaping () -> Void,
    onCancel: @escaping () -> Void = {}
  ) {
    MainActor.assumeIsolated {
      UnsavedGate.alert(count: unsaved.count, language: localization.language).beginSheetModal(
        for: window
      ) { [weak self] response in
        guard let self, !self.isTerminatingHarness, let current = currentUnsaved() else {
          onCancel()
          return
        }
        let currentIds = Set(current.map(ObjectIdentifier.init))
        let discarding = unsaved.filter { $0.isDirty && currentIds.contains(ObjectIdentifier($0)) }
        if UnsavedGate.proceed(response, discarding: discarding) {
          proceed()
        } else {
          onCancel()
        }
      }
    }
  }
}
