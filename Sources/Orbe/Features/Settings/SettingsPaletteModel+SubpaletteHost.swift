import Foundation

/// 委譲型サブパレット（`SettingsSubpaletteController`）のホスト配線と離脱フラッシュ保証。
extension SettingsPaletteModel {
  var subpaletteSelectedIndex: Int { render.selected }

  func isSubpaletteRowEnabled(at index: Int) -> Bool {
    render.rows.indices.contains(index) && render.rows[index].enabled
  }

  /// 明示スコープを指定して単一代入を `values` へ反映し、提示元へ通知する。
  func assign(_ change: SettingChange, scope targetScope: SettingsScope) {
    values.apply(change, scope: targetScope)
    onApply(change, targetScope)
  }

  /// 委譲サブパレットの全体再投影。返却された初期選択を `currentRowIndex` へ渡す。
  func rebuildSubpalette() {
    guard let controller = activeSubpalette else {
      render.rows = []
      return
    }
    currentRowIndex = MainActor.assumeIsolated {
      controller.render(into: render)
    }
  }

  /// コントローラからの再描画要求。必要な場合のみ選択再配置とフォーカス確定を行う。
  func rebuildFromSubpalette(refocus: Bool) {
    guard case .subpalette = mode, activeSubpalette != nil else { return }
    rebuild()
    if let preferred = currentRowIndex {
      render.place(preferred)
      render.clampSelection()
    }
    if refocus {
      focus()
    }
  }

  /// `customBody` を維持したままセグメント・ピル・ヒントだけを同期する。
  func syncSubpaletteChrome() {
    guard case .subpalette = mode, let controller = activeSubpalette else { return }
    MainActor.assumeIsolated {
      controller.syncChrome(into: render)
    }
  }

  /// 内部遷移時にアクティブな委譲サブパレットを同期フラッシュして解放する。
  func leaveActiveSubpalette() {
    render.clearScrollEdgeRequest()
    guard let controller = activeSubpalette else { return }
    activeSubpalette = nil
    MainActor.assumeIsolated {
      controller.willLeave()
    }
  }

  /// 外部離脱・別オーバーレイ差し替え・アプリ終了向けの冪等な同期フラッシュ口。
  /// 拡張カタログの走査と設定 DB の変更監視もここで止める。
  func settleSubpalette() {
    leaveActiveSubpalette()
    MainActor.assumeIsolated { harnessSession?.extensionSummary.cancel() }
  }

  /// 開封時の拡張カタログ集計をメインスレッド外で始める（root の補足は完了後に差し替わる）。
  func startHarnessExtensionScan() {
    MainActor.assumeIsolated { harnessSession?.extensionSummary.startInitialLoadIfNeeded() }
  }

  /// 要約・優先順の更新で root を組み直す（選択位置と絞り込み語は保つ）。サブパレット表示中は次の root 描画に任せる。
  func bindHarnessExtensionSummary() {
    MainActor.assumeIsolated {
      harnessSession?.extensionSummary.onChange = { [weak self] in
        guard let self, case .root = self.mode else { return }
        self.rebuild()
      }
    }
  }

  /// 委譲サブパレットから root へ戻る（`setMode` 冒頭で `leaveActiveSubpalette()` が走る）。
  func leaveSubpaletteToRoot() {
    setMode(.root, select: rootRowIndex(for: rootRowBeforeDrill))
  }

  /// パレット全体の閉鎖（scrim・Esc・サブ画面からの閉鎖要求）前に同期フラッシュを完了させる。
  func dismissFromSubpalette() {
    settleSubpalette()
    onDismiss()
  }

  func activateSubpalette() {
    guard let controller = activeSubpalette else { return }
    MainActor.assumeIsolated { controller.handleActivate() }
  }

  func leftArrowSubpalette() {
    guard let controller = activeSubpalette else { return }
    MainActor.assumeIsolated { controller.handleLeft() }
  }

  func rightArrowSubpalette() -> Bool {
    guard let controller = activeSubpalette else { return false }
    return MainActor.assumeIsolated { controller.handleRight() }
  }

  func deleteKeySubpalette() {
    guard let controller = activeSubpalette else { return }
    MainActor.assumeIsolated { controller.handleDelete() }
  }

  func optionArrowSubpalette(up: Bool) -> Bool {
    guard let controller = activeSubpalette else { return false }
    return MainActor.assumeIsolated {
      up ? controller.handleOptionUp() : controller.handleOptionDown()
    }
  }

  /// 委譲サブパレットからの編集スコープ反転。root と同じ `values.scope` を反転し、面を組み直す。
  func toggleScopeFromSubpalette() {
    values.toggleScope()
    rebuildFromSubpalette(refocus: false)
  }

  func handleTabSubpalette(forward: Bool) -> Bool {
    guard let controller = activeSubpalette else { return false }
    return MainActor.assumeIsolated { controller.handleTab(forward: forward) }
  }

  func tapSubpaletteSegment(_ index: Int) {
    guard let controller = activeSubpalette else { return }
    MainActor.assumeIsolated { controller.handleTapSegment(index) }
  }

  func escapeSubpalette() -> Bool {
    guard let controller = activeSubpalette else { return false }
    return MainActor.assumeIsolated { controller.handleEscape() }
  }

  func queryChangedSubpalette() {
    guard let controller = activeSubpalette else { return }
    MainActor.assumeIsolated { controller.handleQueryChange() }
  }
}
