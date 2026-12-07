import Foundation

/// 設定パレットのドリル遷移（root ⇄ サブパレット、状態一覧 ⇄ アイコン候補）。本体（状態機械）から分離する。
/// mode の切替そのものは `setMode` が担い、ここは「どこへ潜り・どこへ戻るか」と選択復元 index の管理だけを持つ。
extension SettingsPaletteModel {
  /// SettingID（App 層）→ サブモード（Layout 内部）の semantic マップ。
  private func drillMode(for id: SettingID) -> Mode {
    switch id {
    case .fontFamily: return .font
    case .tabTitleFontFamily: return .tabTitleFont
    case .emojiFont: return .emojiFont
    case .theme: return .theme
    case .defaultAgent: return .agent
    case .agentStateIcons: return .agentStates
    case .worktreeDir: return .worktreeDirPresets
    case .notificationSound: return .notificationSound
    case .fontSize, .backgroundOpacity, .backgroundBlur, .cursorStyleBlink,
      .notificationSoundVolume, .notificationSoundEnabled,
      .notificationSoundCustomWaitingSameAsDone, .menuBarNotificationDuration, .scmAutoFetch,
      .browserLiveAutoOpen,
      .automationRunRetentionCount, .automationRunRetentionDays, .automationEventRetentionDays:
      return .root  // stepper/toggle であって drillIn でない
    case .notificationSoundCustomDone, .notificationSoundCustomWaiting,
      .harnessDefaultAgent,
      .agentCommandClaude, .agentCommandCodex, .agentCommandAgy,
      .harnessAdapterCommandClaude, .harnessAdapterCommandCodex, .harnessAdapterCommandAgy:
      // root に行を持たない（`SettingsRegistry.nonRootIDs`）。
      return .root
    }
  }

  /// 全行 `rootRows` の中で指定した設定項目の index を返す。
  func rootRowIndex(for id: SettingID) -> Int? {
    rootRows.firstIndex {
      if case .setting(let d) = $0 { return d.id == id }
      return false
    }
  }

  /// root 設定行からサブパレットへ潜る。戻り時に選択を復元するため、
  /// 潜った設定の全行 `rootRows` 上の index を行の同一性（SettingID）から引く。
  func drillIn(_ id: SettingID) {
    rootRowBeforeDrill = rootRowIndex(for: id) ?? rootRowBeforeDrill
    setMode(drillMode(for: id))
  }

  /// root の「エージェントの起動コマンド」行から編集画面へ潜る。
  func drillIntoAgentLaunchCommands() {
    rootRowBeforeDrill =
      rootRows.firstIndex {
        if case .agentLaunchCommands = $0 { return true }
        return false
      } ?? rootRowBeforeDrill
    prepareAgentLaunchCommandEditor()
    setMode(.agentLaunchCommands)
  }

  /// worktreeDir のプリセット一覧から「カスタム…」でテキスト入力へ潜る（テキスト入力は最終手段）。
  /// そのスコープの実効テンプレートをプリフィルとして渡す——注意行は query から repo を区別する語の
  /// 有無を導くため、入場直後の行がプリフィル値を見ていないと最も警告が要る現在値でだけ黙る。
  func drillIntoWorktreeDirCustom() {
    worktreeDirError = nil  // 前回の不正理由を持ち越さない
    setMode(.worktreeDirCustom, prefill: values.effWorktreeDir)
  }

  /// 通知音サブから「カスタム」行でカスタム設定サブへ潜る。前回の取り込み失敗は持ち越さない。
  func drillIntoNotificationSoundCustom() {
    customSoundError = nil
    setMode(.notificationSoundCustom)
  }

  /// カスタム設定サブから通知音サブへ 1 段戻る。潜った「カスタム」行（末尾）へ選択を復元する。
  func returnToNotificationSound() {
    customSoundError = nil
    setMode(.notificationSound, select: notificationSoundCustomRow)
  }

  /// カスタム入力からプリセット一覧へ戻る（`Esc`。入力欄の `←` はカーソル移動でここへ届かない）。
  /// 潜った「カスタム…」行（末尾）へ選択を復元する。
  func returnToWorktreeDirPresets() {
    setMode(.worktreeDirPresets, select: worktreeDirCustomRow)
  }

  /// サブパレットから root へ戻る（`←`・`Esc`・確定のいずれでも）。潜った行へ選択を復元する。
  func returnToRoot() {
    setMode(.root, select: rootRowBeforeDrill)
  }

  /// 状態一覧からその状態のアイコン候補へ潜る。戻り時に状態行の選択を復元するため index を覚える。
  func drillIntoState(_ kind: AgentStateIcon.Kind) {
    stateRowBeforeDrill = render.selected
    setMode(.agentIcon(kind))
  }

  /// アイコン候補から状態一覧へ戻る（`←`・`Esc`・確定のいずれでも）。潜った状態行へ選択を復元する。
  func returnToStates() {
    setMode(.agentStates, select: stateRowBeforeDrill)
  }

  /// root の言語行（末尾固定）から言語サブパレットへ潜る。戻り時の選択復元用に index を覚える。
  /// `drillIn` と同じく行の同一性から全行 index を引く（`rootRows` は scope 込みなので +1 は不要）。
  func drillIntoLanguage() {
    rootRowBeforeDrill =
      rootRows.firstIndex { if case .language = $0 { return true } else { return false } }
      ?? rootRowBeforeDrill
    setMode(.language)
  }

  /// root のアップデート行（言語の次・末尾固定）からアップデートサブパレットへ潜る。
  func drillIntoUpdate() {
    rootRowBeforeDrill =
      rootRows.firstIndex { if case .update = $0 { return true } else { return false } }
      ?? rootRowBeforeDrill
    setMode(.update)
  }
}
