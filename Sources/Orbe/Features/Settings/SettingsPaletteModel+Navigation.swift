import Foundation

/// 設定パレットのドリル遷移（root ⇄ サブパレット、状態一覧 ⇄ アイコン候補、委譲サブパレット）。
/// mode の切替そのものは `setMode` が担い、ここは遷移先と選択復元識別子の管理だけを持つ。
extension SettingsPaletteModel {
  /// SettingID（App 層）→ サブモード（Layout 内部）の semantic マップ。
  private func drillMode(for id: SettingID) -> Mode {
    switch id {
    case .fontFamily: return .font
    case .tabTitleFontFamily: return .tabTitleFont
    case .emojiFont: return .emojiFont
    case .theme: return .theme
    case .defaultAgent: return .agent
    case .harnessDefaultAgent: return .harnessDefaultAgent
    case .harnessApprovalPolicy: return .harnessApprovalPolicy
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
      .agentCommandClaude, .agentCommandCodex, .agentCommandAgy,
      .harnessAdapterCommandClaude, .harnessAdapterCommandCodex, .harnessAdapterCommandAgy,
      .harnessDefaultModelClaude, .harnessDefaultModelCodex, .harnessDefaultModelAgy:
      // root に行を持たない（`SettingsRegistry.nonRootIDs`）。
      return .root
    }
  }

  /// 全行 `rootRows` の中で指定した識別子の index を返す。
  func rootRowIndex(for identity: RootRowIdentity) -> Int? {
    rootRows.firstIndex { $0.identity == identity }
  }

  /// 全行 `rootRows` の中で指定した設定項目の index を返す。
  func rootRowIndex(for id: SettingID) -> Int? {
    rootRowIndex(for: .setting(id))
  }

  /// root 設定行からサブパレットへ潜る。戻り時の選択復元用に設定 ID を記憶する。
  func drillIn(_ id: SettingID) {
    rootRowBeforeDrill = .setting(id)
    setMode(drillMode(for: id))
  }

  /// root の「エージェントの起動コマンド」行から編集画面へ潜る。
  func drillIntoAgentLaunchCommands() {
    rootRowBeforeDrill = .agentLaunchCommands
    prepareAgentLaunchCommandEditor()
    setMode(.agentLaunchCommands)
  }

  /// root の「ハーネスの既定モデル」行から 1 段目（3 CLI 一覧）へ潜る。
  func drillIntoHarnessDefaultModels() {
    rootRowBeforeDrill = .harnessDefaultModels
    captureHarnessModelCatalogSnapshot()
    setMode(.harnessDefaultModels, select: 0)
  }

  /// 1 段目の CLI 一覧から 2 段目（CLI 別モデル選択・自由入力面）へ潜る。
  func drillIntoHarnessDefaultModel(_ kind: HarnessAgentKind) {
    if harnessModelCatalogSnapshot == nil {
      captureHarnessModelCatalogSnapshot()
    }
    setMode(.harnessDefaultModel(kind))
  }

  /// 2 段目（CLI 別モデル選択面）から 1 段目（3 CLI 一覧）へ戻る。編集した CLI 行へ選択を復元する。
  func returnToHarnessDefaultModels(selecting kind: HarnessAgentKind) {
    let index = HarnessAgentKind.allCases.firstIndex(of: kind) ?? 0
    setMode(.harnessDefaultModels, select: index)
  }

  /// 指定 ID のハーネス系委譲サブパレットへ直接遷移する（ルート行および外部導線の共通口）。
  func openSubpalette(_ id: SettingsSubpaletteID) {
    guard let entry = harnessEntries.first(where: { $0.id == id }) else { return }
    leaveActiveSubpalette()
    rootRowBeforeDrill = .subpalette(id)
    let controller: any SettingsSubpaletteController = MainActor.assumeIsolated {
      entry.makeController(subpaletteHost)
    }
    activeSubpalette = controller
    setMode(.subpalette)
  }

  /// ACP アダプタ設定サブパレットへ直接遷移する（`nil` は一覧先頭、`.some(kind)` は該当 CLI 詳細）。
  func openHarnessAdapters(focusing kind: HarnessAgentKind?) {
    if case .subpalette = mode,
      let controller = activeSubpalette as? HarnessAdaptersSubpaletteController
    {
      MainActor.assumeIsolated { controller.focus(kind: kind) }
      return
    }
    openSubpalette(.harnessAdapters)
    if let controller = activeSubpalette as? HarnessAdaptersSubpaletteController {
      MainActor.assumeIsolated { controller.focus(kind: kind) }
    }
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
    setMode(.root, select: rootRowIndex(for: rootRowBeforeDrill))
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

  /// root の言語行から言語サブパレットへ潜る。戻り時の選択復元用に識別子を記憶する。
  func drillIntoLanguage() {
    rootRowBeforeDrill = .language
    setMode(.language)
  }

  /// root のアップデート行からアップデートサブパレットへ潜る。
  func drillIntoUpdate() {
    rootRowBeforeDrill = .update
    setMode(.update)
  }
}
