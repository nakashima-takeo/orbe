import Foundation

/// キー意図の分岐（↵ / ← / → / ⌫ / esc / 入力欄の編集）。本体（状態・配線・モード遷移）から分離する。
///
/// `PaletteModel` の `on*` クロージャとテストの両方がここを駆動する。値を書く操作（スコープ反転・
/// stepper・toggle）は必ず `assign` の漏斗を通り、面ごとの確定は各サブパレットのファイルが持つ。
extension SettingsPaletteModel {
  func activate() {
    switch mode {
    case .root: activateRootRow()
    case .font:
      confirmFilter(rows: fontRows, defaultRowVisible: fontDefaultRowVisible) {
        SettingChange(SettingKeys.fontFamily, $0)
      }
    case .tabTitleFont:
      confirmFilter(rows: fontRows, defaultRowVisible: fontDefaultRowVisible) {
        SettingChange(SettingKeys.tabTitleFontFamily, $0)
      }
    case .emojiFont:
      guard Self.emojiFontModes.indices.contains(render.selected) else { return }
      assign(SettingChange(SettingKeys.emojiFont, Self.emojiFontModes[render.selected]))
      returnToRoot()
    case .theme:
      guard Self.themeModes.indices.contains(render.selected) else { return }
      assign(SettingChange(SettingKeys.theme, Self.themeModes[render.selected]))
      returnToRoot()
    case .agent:
      guard !isDetectingAgent, agents.indices.contains(render.selected) else { return }
      assign(SettingChange(SettingKeys.defaultAgent, agents[render.selected]))
      returnToRoot()
    case .harnessDefaultAgent:
      confirmHarnessDefaultAgent()
    case .harnessDefaultModels:
      guard HarnessAgentKind.allCases.indices.contains(render.selected) else { return }
      drillIntoHarnessDefaultModel(HarnessAgentKind.allCases[render.selected])
    case .harnessDefaultModel(let kind):
      confirmHarnessDefaultModel(for: kind)
    case .harnessApprovalPolicy:
      confirmHarnessApprovalPolicy()
    case .agentLaunchCommands:
      agentLaunchCommandEditor?.confirm()
    case .agentStates:
      guard AgentStateIcon.Kind.allCases.indices.contains(render.selected) else { return }
      drillIntoState(AgentStateIcon.Kind.allCases[render.selected])
    case .agentIcon(let kind):
      let symbols = AgentStateIcon.curatedSymbols[kind] ?? []
      // 行 0＝Glass（既定・nil）、以降は curated symbol。範囲外は no-op。
      guard (0...symbols.count).contains(render.selected) else { return }
      let symbol = render.selected == 0 ? nil : symbols[render.selected - 1]
      assign(values.agentStateIconChange(kind: kind, symbol: symbol))
      returnToStates()
    case .worktreeDirPresets:
      activateWorktreeDirPresetRow()
    case .worktreeDirCustom:
      confirmWorktreeDir()
    case .language:
      guard Language.allCases.indices.contains(render.selected) else { return }
      onSelectLanguage(Language.allCases[render.selected])  // ストア更新はここで反映される
      returnToRoot()  // 新言語で root を組み直す
    case .update:
      activateUpdateRow()
    case .notificationSound:
      activateNotificationSoundRow()
    case .notificationSoundCustom:
      activateNotificationSoundCustomRow()
    case .subpalette:
      activateSubpalette()
    }
  }

  /// root 行の ↵。スコープ行は反転、toggle 行は反転、drillIn 行は潜る、stepper 行は no-op。
  private func activateRootRow() {
    guard visibleRootRows.indices.contains(render.selected) else { return }
    switch visibleRootRows[render.selected] {
    case .scope: toggleScope()
    case .sectionHeader: break
    case .setting(let d):
      switch d.activation {
      case .stepper: break  // stepper 行の Enter は no-op（現状維持）
      case .toggle: toggleValue(d)
      case .drillIn: drillIn(d.id)
      }
    case .agentLaunchCommands: drillIntoAgentLaunchCommands()
    case .harnessDefaultModels: drillIntoHarnessDefaultModels()
    case .subpalette(let entry): openSubpalette(entry.id)
    case .language: drillIntoLanguage()
    case .update: drillIntoUpdate()
    case .cmdTapPermission: onOpenAccessibilitySettings()  // 権限あり時も System Settings を開くだけ
    }
  }

  /// filter モード（font）の ↵ 確定。先頭の既定行は nil 代入（＝既定チェーンへ戻す）、名前行はその値を
  /// 代入し root へ戻る。空状態の情報行では何もしない。`change` は選択値（or nil）を単一代入へ橋渡す。
  private func confirmFilter(
    rows: [String], defaultRowVisible: Bool, change: (String?) -> SettingChange
  ) {
    if defaultRowVisible && render.selected == 0 {  // 既定行 → 上書き/global を解除し既定チェーンへ
      assign(change(nil))
      returnToRoot()
      return
    }
    let i = render.selected - (defaultRowVisible ? 1 : 0)
    guard rows.indices.contains(i) else { return }  // 空状態の情報行では何もしない
    assign(change(rows[i]))
    returnToRoot()
  }

  /// ← ＝戻る/減算/反転。root のスコープ行/toggle 行は反転、stepper 行は減算、サブモードでは root へ戻る。
  func leftArrow() {
    switch mode {
    case .root:
      guard visibleRootRows.indices.contains(render.selected) else { return }
      switch visibleRootRows[render.selected] {
      case .scope: toggleScope()
      case .setting(let d):
        switch d.activation {
        case .stepper: adjustStepper(d, -1)
        case .toggle: toggleValue(d)
        case .drillIn: break
        }
      case .sectionHeader, .agentLaunchCommands, .harnessDefaultModels, .subpalette, .language,
        .update, .cmdTapPermission:
        break
      }
    case .font, .tabTitleFont, .emojiFont, .theme, .agent, .harnessDefaultAgent,
      .harnessDefaultModels, .harnessApprovalPolicy, .agentStates,
      .worktreeDirPresets, .language, .update, .notificationSound:
      returnToRoot()
    case .worktreeDirCustom, .agentLaunchCommands, .harnessDefaultModel:
      break  // editor 入力欄の ← はカーソル移動（ここへは届かない）。戻るは esc
    case .agentIcon: returnToStates()  // 1 段ずつ浅く（アイコン候補→状態一覧）
    case .notificationSoundCustom: returnToNotificationSound()  // 同上（カスタム設定→通知音一覧）
    case .subpalette:
      leftArrowSubpalette()
    }
  }

  /// → の意味。true を返すとキーを消費。root のスコープ行/toggle 行は反転、stepper 行は増算、drillIn 行は潜る。
  func rightArrow() -> Bool {
    if case .subpalette = mode {
      return rightArrowSubpalette()
    }
    if case .agentStates = mode {
      activate()  // → は状態一覧からアイコン候補へ潜る（↵ と同義）
      return true
    }
    if case .harnessDefaultModels = mode {
      activate()
      return true
    }
    if case .update = mode {
      rightArrowUpdateRow()  // トグル行は反転、他は no-op（↵ と同じ意味の部分集合）
      return true
    }
    if case .notificationSound = mode {
      // → は「潜る」意味だけを持つ。1 段深いのは chevron のある「カスタム」行だけ。
      guard render.selected == notificationSoundCustomRow else { return false }
      drillIntoNotificationSoundCustom()
      return true
    }
    if case .notificationSoundCustom = mode {
      activate()  // → は ↵ と同義（音源行は選び直し、トグル行は反転）
      return true
    }
    if case .worktreeDirPresets = mode {
      // → は「潜る」意味だけを持つ。1 段深いのは chevron のある「カスタム…」行だけ。
      guard render.selected == worktreeDirCustomRow else { return false }
      drillIntoWorktreeDirCustom()
      return true
    }
    guard case .root = mode, visibleRootRows.indices.contains(render.selected) else { return false }
    switch visibleRootRows[render.selected] {
    case .scope: toggleScope()
    case .sectionHeader: return false
    case .setting(let d):
      switch d.activation {
      case .stepper: adjustStepper(d, 1)
      case .toggle: toggleValue(d)
      case .drillIn: drillIn(d.id)
      }
    case .agentLaunchCommands: drillIntoAgentLaunchCommands()
    case .harnessDefaultModels: drillIntoHarnessDefaultModels()
    case .subpalette(let entry): openSubpalette(entry.id)
    case .language: drillIntoLanguage()
    case .update: drillIntoUpdate()
    case .cmdTapPermission: onOpenAccessibilitySettings()
    }
    return true
  }

  /// ⌫＝workspace スコープの上書き行を解除して global 継承へ戻す（root）、または委譲サブパレットの削除操作。
  /// 「エージェントの起動コマンド」行では、その workspace で上書き中の全エージェントを一括解除する。
  func deleteKey() {
    if case .subpalette = mode {
      deleteKeySubpalette()
      return
    }
    if case .harnessDefaultModels = mode {
      clearSelectedHarnessDefaultModelOverride()
      return
    }
    guard case .root = mode, values.scope == .workspace,
      visibleRootRows.indices.contains(render.selected)
    else { return }
    switch visibleRootRows[render.selected] {
    case .setting(let d):
      guard values.isOverriddenByWorkspace(d.id) else { return }
      assign(values.clearChange(for: d.id))
      rebuild()
    case .agentLaunchCommands:
      let overridden = values.workspaceOverriddenAgentLaunchCommands
      guard !overridden.isEmpty else { return }
      for command in overridden {
        if let key = SettingKeys.agentLaunchCommand(for: command) {
          assign(SettingChange(key, nil))
        }
      }
      rebuild()
    case .harnessDefaultModels:
      let overridden = values.workspaceOverriddenHarnessDefaultModels
      guard !overridden.isEmpty else { return }
      for kind in overridden {
        assign(SettingChange(SettingKeys.harnessDefaultModel(for: kind), nil))
      }
      rebuild()
    case .scope, .sectionHeader, .subpalette, .language, .update, .cmdTapPermission:
      break
    }
  }

  /// ⇥ / ⇧⇥ の分岐（通知音サブの試聴対象反転・エージェント起動コマンド編集・委譲サブパレット）。
  func handleTab(forward: Bool) -> Bool {
    switch mode {
    case .notificationSound:
      return forward ? togglePreviewEvent() : false
    case .agentLaunchCommands:
      agentLaunchCommandEditor?.cycleTab(forward: forward)
      return true
    case .subpalette:
      return handleTabSubpalette(forward: forward)
    default:
      return false
    }
  }

  /// スコープを反転して root を再構築する。
  private func toggleScope() {
    values.toggleScope()
    rebuild()
  }

  /// Esc。root では閉じ、サブモードでは 1 段ずつ浅くなる。worktreeDir のカスタム入力は保存せず一覧へ戻る。
  func escape() {
    switch mode {
    case .root:
      settleSubpalette()
      onDismiss()
    case .font, .tabTitleFont, .emojiFont, .theme, .agent, .harnessDefaultAgent,
      .harnessDefaultModels, .harnessApprovalPolicy, .agentStates,
      .worktreeDirPresets, .language, .update, .notificationSound:
      returnToRoot()
    case .harnessDefaultModel(let kind):
      returnToHarnessDefaultModels(selecting: kind)
    case .agentLaunchCommands:
      agentLaunchCommandEditor = nil
      returnToRoot()
    case .agentIcon: returnToStates()  // 1 段ずつ浅く
    case .worktreeDirCustom: returnToWorktreeDirPresets()  // 同上（カスタム入力→プリセット一覧）
    case .notificationSoundCustom: returnToNotificationSound()  // 同上（カスタム設定→通知音一覧）
    case .subpalette:
      if !escapeSubpalette() {
        leaveSubpaletteToRoot()
      }
    }
  }

  func queryChanged() {
    switch mode {
    case .root, .font, .tabTitleFont: break  // フィルタ入力を持つモードのみ再構築
    case .worktreeDirCustom:
      // 編集は不正確定のエラー表示を下げ（エラーは確定時にだけ評価する）、repo を区別しない旨の警告を
      // 入力へ追従させる。行はすべて選択不可の情報行なので選択は動かさない。
      worktreeDirError = nil
      rebuild()
      return
    case .harnessDefaultModel:
      rebuild()
      let trimmed = render.query.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.isEmpty {
        render.place(currentRowIndex ?? render.firstEnabledRowIndex ?? 0)
      } else if let firstEnabled = render.firstEnabledRowIndex {
        render.place(firstEnabled)
      } else {
        render.place(0)
      }
      render.clampSelection()
      return
    case .subpalette:
      queryChangedSubpalette()
      return
    default: return
    }
    // 絞り込みで行集合が入れ替わると行 index の意味が変わるので EQ は畳む（EQ は行に紐づく）。
    // 鳴っている音は止めない——音は行に紐づいていない。
    cancelPreviewIndicator()
    render.place(0)  // 行集合が入れ替わるため選択は先頭へ戻す
    rebuild()
  }

  /// direction は ±1。範囲・刻みは descriptor の domain から読む。現在値は実効値（スコープ依存）。
  private func adjustStepper(_ d: SettingDescriptor, _ direction: Int) {
    guard case .intRange(let range, let step, _) = d.domain,
      case .int(let current) = values.effectiveValue(d.id)
    else { return }
    let clamped = min(range.upperBound, max(range.lowerBound, current + direction * step))
    guard clamped != current else { return }  // 範囲端ではクランプして適用しない
    assign(SettingChange(id: d.id, value: .int(clamped)))
    rebuild()
    previewVolumeChange(d)  // 値が動いたときだけ鳴らす（音量行以外は素通し）
  }

  /// toggle 行の値を反転して適用する。←/→/↵ すべてこれを呼び、毎回反転を適用する（端クランプは無い）。
  private func toggleValue(_ d: SettingDescriptor) {
    guard case .toggle = d.activation, case .bool(let current) = values.effectiveValue(d.id) else {
      return
    }
    assign(SettingChange(id: d.id, value: .bool(!current)))
    rebuild()
  }
}
