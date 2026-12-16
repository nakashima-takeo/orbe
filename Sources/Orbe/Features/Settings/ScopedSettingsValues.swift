import Foundation
import OrbeSound

/// 設定パレットが表示・編集する設定値の解決モデル（generic）。
/// global 層・アクティブ workspace の上書き層・現在スコープを束ね、実効値／継承・上書き判定／単一代入の適用を
/// 1 箇所に閉じる。値の語彙（単位・表示）は descriptor の `display` が持ち、ここは解決だけを担う。
struct ScopedSettingsValues {
  var scope: SettingsScope
  /// global 層（settings.json 由来）。global スコープの編集はここへ書く。
  var global: SettingsLayer
  /// アクティブ workspace の上書き層。workspace スコープの編集はここへ書く。
  var override: SettingsLayer

  init(
    scope: SettingsScope = .global, global: SettingsLayer = SettingsLayer(),
    override: SettingsLayer = SettingsLayer()
  ) {
    self.scope = scope
    self.global = global
    self.override = override
  }

  /// スコープ行の値表示（現在言語）。呼び出し側（SettingsPaletteModel）がストアを渡す。
  func scopeLabel(_ l10n: LocalizationStore) -> String {
    l10n.string(scope == .global ? .settingsScopeGlobal : .settingsScopeWorkspace)
  }

  mutating func toggleScope() { scope = (scope == .global) ? .workspace : .global }

  /// アクティブ workspace が当該項目を上書きしているか（スコープ非依存の事実）。
  func isOverriddenByWorkspace(_ id: SettingID) -> Bool { override.value(id) != nil }

  /// 現在スコープの実効層（workspace＝global に override を重ねる・global＝global そのまま）。
  /// これが「そのスコープでの ↵ の着地点」の SSOT。
  var effectiveLayer: SettingsLayer {
    scope == .workspace ? global.overlaid(with: override) : global
  }

  var effective: EffectiveSettings { EffectiveSettings(effectiveLayer) }

  /// アクティブ workspace の実効設定（ルートスコープ非依存）。
  var activeWorkspaceEffective: EffectiveSettings {
    EffectiveSettings(global.overlaid(with: override))
  }

  /// 型消去のまま現在スコープの実効値（明示 ?? 既定）を読む（stepper/toggle の generic 編集・表示が使う）。
  func effectiveValue(_ id: SettingID) -> SettingValue? {
    effectiveLayer.value(id) ?? SettingsRegistry.descriptor(id).defaultValue()
  }

  // 実効値の typed 読み（サブパレット・stepper/toggle が使う）。
  var effFontSize: Int { effective[SettingKeys.fontSize] }
  var effBackgroundOpacity: Int { effective[SettingKeys.backgroundOpacity] }
  var effBackgroundBlur: Bool { effective[SettingKeys.backgroundBlur] }
  var effCursorStyleBlink: Bool { effective[SettingKeys.cursorStyleBlink] }
  var effFontFamily: String? { effective[SettingKeys.fontFamily] }
  var effTabTitleFontFamily: String? { effective[SettingKeys.tabTitleFontFamily] }
  var effEmojiFont: EmojiFontMode { effective[SettingKeys.emojiFont] }
  var effTheme: ThemeMode { effective[SettingKeys.theme] }
  var effWorktreeDir: String { effective[SettingKeys.worktreeDir] }
  var effHarnessDefaultAgent: HarnessAgentKind? {
    effective[SettingKeys.harnessDefaultAgent].flatMap(HarnessAgentKind.init(rawValue:))
  }
  var effHarnessApprovalPolicy: HarnessApprovalPolicy {
    effective[SettingKeys.harnessApprovalPolicy]
  }

  /// 現在スコープでの指定ハーネス CLI の実効既定モデル（未設定は nil）。
  func effHarnessDefaultModel(for kind: HarnessAgentKind) -> String? {
    effective[SettingKeys.harnessDefaultModel(for: kind)]
  }

  /// global 層に保存された指定ハーネス CLI の既定モデル（未設定は nil）。
  func globalHarnessDefaultModel(for kind: HarnessAgentKind) -> String? {
    global[SettingKeys.harnessDefaultModel(for: kind)]
  }

  /// アクティブ workspace 上書き層に保存された指定ハーネス CLI の既定モデル（未設定は nil）。
  func workspaceHarnessDefaultModel(for kind: HarnessAgentKind) -> String? {
    override[SettingKeys.harnessDefaultModel(for: kind)]
  }

  /// アクティブ workspace が既定モデルを上書きしている CLI 一覧（`HarnessAgentKind.allCases` 順）。
  var workspaceOverriddenHarnessDefaultModels: [HarnessAgentKind] {
    HarnessAgentKind.allCases.filter { workspaceHarnessDefaultModel(for: $0) != nil }
  }

  /// root の「ハーネスの既定モデル」行の現在値要約（編集中スコープの実効設定から算出）。
  func harnessDefaultModelsSummary(_ l10n: LocalizationStore) -> String {
    let custom = HarnessAgentKind.allCases.filter { effHarnessDefaultModel(for: $0) != nil }
    guard !custom.isEmpty else { return l10n.string(.settingsHarnessRoleModelDefault) }
    return l10n.format(.settingsAgentCmdCustom, custom.map(\.rawValue).joined(separator: ", "))
  }

  /// global スコープでアクティブ WS が既定モデルを上書きしているときの root 注記。
  func harnessDefaultModelsWorkspaceOverrideNote(_ l10n: LocalizationStore) -> String? {
    guard scope == .global else { return nil }
    let overridden = workspaceOverriddenHarnessDefaultModels
    guard !overridden.isEmpty else { return nil }
    return l10n.format(
      .settingsAgentCmdWsOverrideNote, overridden.map(\.rawValue).joined(separator: ", "))
  }

  /// global スコープでアクティブ WS が特定 CLI の既定モデルを上書きしているときの注記。
  func harnessDefaultModelWorkspaceOverrideNote(
    for kind: HarnessAgentKind, _ l10n: LocalizationStore
  ) -> String? {
    guard scope == .global, let raw = workspaceHarnessDefaultModel(for: kind) else { return nil }
    return l10n.format(
      .settingsWorkspaceOverrideNote, HarnessCatalogPresentation.safeDisplayName(raw))
  }

  /// CLI 別既定モデル選択面の先頭解除行ラベル。
  func harnessDefaultModelResetRowLabel(
    for kind: HarnessAgentKind, _ l10n: LocalizationStore
  ) -> String {
    if scope == .global {
      return l10n.string(.settingsHarnessRoleModelDefLong)
    }
    let inherited =
      globalHarnessDefaultModel(for: kind).map(HarnessCatalogPresentation.safeDisplayName)
      ?? l10n.string(.settingsHarnessRoleModelDefault)
    return l10n.format(.settingsInheritGlobal, inherited)
  }

  /// 現在スコープでの指定エージェントの実効カスタム起動コマンド（未設定は nil）。
  func effAgentLaunchCommand(for command: String) -> String? {
    effective.agentLaunchCommand(for: command)
  }

  /// global 層に保存された指定エージェントのカスタム起動コマンド（未設定は nil）。
  func globalAgentLaunchCommand(for command: String) -> String? {
    SettingKeys.agentLaunchCommand(for: command).flatMap { global[$0] }
  }

  /// アクティブ workspace 上書き層に保存された指定エージェントのカスタム起動コマンド（未設定は nil）。
  func workspaceAgentLaunchCommand(for command: String) -> String? {
    SettingKeys.agentLaunchCommand(for: command).flatMap { override[$0] }
  }

  /// アクティブ workspace が起動コマンドを上書きしているエージェント一覧（`AgentCatalog.supported` 順）。
  var workspaceOverriddenAgentLaunchCommands: [String] {
    AgentCatalog.supported.filter { workspaceAgentLaunchCommand(for: $0) != nil }
  }

  /// root の「エージェントの起動コマンド」行の現在値要約（編集中スコープの実効設定から算出）。
  func agentLaunchCommandsSummary(_ l10n: LocalizationStore) -> String {
    let custom = AgentCatalog.supported.filter { effAgentLaunchCommand(for: $0) != nil }
    guard !custom.isEmpty else { return l10n.string(.settingsAgentCmdDefault) }
    return l10n.format(.settingsAgentCmdCustom, custom.joined(separator: ", "))
  }

  /// global スコープでアクティブ WS が起動コマンドを上書きしているときの注記。
  func agentLaunchCommandsWorkspaceOverrideNote(_ l10n: LocalizationStore) -> String? {
    guard scope == .global else { return nil }
    let overridden = workspaceOverriddenAgentLaunchCommands
    guard !overridden.isEmpty else { return nil }
    return l10n.format(
      .settingsAgentCmdWsOverrideNote, overridden.joined(separator: ", "))
  }
  var effNotificationSound: AgentSoundChoice { effective[SettingKeys.notificationSound] }
  var effNotificationSoundEnabled: Bool { effective[SettingKeys.notificationSoundEnabled] }
  var effNotificationSoundVolume: Int { effective[SettingKeys.notificationSoundVolume] }
  var effCustomSoundDone: CustomSoundSource? { effective[SettingKeys.notificationSoundCustomDone] }
  var effCustomSoundWaiting: CustomSoundSource? {
    effective[SettingKeys.notificationSoundCustomWaiting]
  }
  var effCustomSoundWaitingSameAsDone: Bool {
    effective[SettingKeys.notificationSoundCustomWaitingSameAsDone]
  }

  /// カスタムを選んだとき、取り込んだ音が実際に鳴る event が 1 つでもあるか。
  /// 「試聴で鳴らすか」と「↵ で確定できるか」は同じ問いなので、述語は 1 つに畳む
  /// ——2 つに割ると、waiting だけ取り込んだ状態が「鳴るのに確定できない」行になる。
  var hasUsableCustomSound: Bool {
    AgentSoundEvent.allCases.contains {
      AgentSoundDecision.customSource(event: $0, settings: effective) != nil
    }
  }

  /// 選択を明示して音源を解決する（試聴が「この行を選んだら何が鳴るか」を、値を書く前に問う）。
  func effSoundSource(choice: AgentSoundChoice, event: AgentSoundEvent) -> ResolvedSource {
    AgentSoundDecision.source(choice: choice, event: event, settings: effective)
  }

  /// 取り込み済み音源をファイル名から引く（試聴 EQ の点灯時間が読む）。
  func customSound(file: String) -> CustomSoundSource? {
    [effCustomSoundDone, effCustomSoundWaiting].compactMap { $0 }.first { $0.file == file }
  }

  /// 実効の状態アイコンマップ（whole-map・A案）。
  var effAgentStateIcons: [AgentStateIcon.Kind: String] {
    AgentStateIcon.decode(effective[SettingKeys.agentStateIcons])
  }

  /// 状態の実効 symbol（マップに無ければ nil＝Glass）。
  func effSymbol(for kind: AgentStateIcon.Kind) -> String? { effAgentStateIcons[kind] }

  /// 状態を 1 つ差し替えた whole-map 単一代入を組む（snapshot-on-edit）。symbol==nil は Glass（マップから除く）。
  /// 起点は `effAgentStateIcons`——未上書き WS の初編集で global マップ全体をスナップショットしてその WS が所有する。
  func agentStateIconChange(kind: AgentStateIcon.Kind, symbol: String?) -> SettingChange {
    var map = effAgentStateIcons
    if let symbol { map[kind] = symbol } else { map.removeValue(forKey: kind) }
    return SettingChange(SettingKeys.agentStateIcons, AgentStateIcon.encode(map))
  }

  // MARK: - 値の表示

  /// root 行の現在値表示（そのスコープの実効値）。フォント未設定は既定の実フォント名へ解決する。
  /// defaultAgent は解決に検出結果が要るため nil を返す（呼び出し側が解決済みデフォルトを出す）。
  func effectiveDisplay(_ d: SettingDescriptor, _ l10n: LocalizationStore) -> String? {
    if d.id == .defaultAgent { return nil }
    if d.id == .fontFamily {
      return effFontFamily ?? l10n.format(.settingsDefaultFont, SettingsRegistry.defaultFontFamily)
    }
    if d.id == .tabTitleFontFamily {
      return effTabTitleFontFamily
        ?? l10n.format(.settingsDefaultFont, l10n.string(.settingsTabTitleFontSystemName))
    }
    guard let v = effectiveValue(d.id) else { return nil }
    return d.display(v, l10n)
  }

  /// font サブ先頭行（解除行）のラベル。**その行の ↵ がそのスコープで着地する値**を出す。
  /// - global: 既定チェーンの実フォントへ落ちる。
  /// - workspace: 上書きを解除して global 値を継承する（global も未設定なら既定チェーンの実フォント）。
  func fontResetRowLabel(_ l10n: LocalizationStore) -> String {
    scope == .global
      ? l10n.format(.settingsDefaultFont, SettingsRegistry.defaultFontFamily)
      : l10n.format(
        .settingsInheritGlobal, global[SettingKeys.fontFamily] ?? SettingsRegistry.defaultFontFamily
      )
  }

  /// タブタイトルフォントサブ先頭行（解除行）のラベル。font サブと同じ「↵ が着地する値を名乗る」規約:
  /// - global: 既定（システム等幅 11pt）へ落ちる。
  /// - workspace: 上書きを解除して global 値を継承する（global も未設定ならシステム等幅）。
  func tabTitleFontResetRowLabel(_ l10n: LocalizationStore) -> String {
    let systemName = l10n.string(.settingsTabTitleFontSystemName)
    return scope == .global
      ? l10n.format(.settingsDefaultFont, systemName)
      : l10n.format(.settingsInheritGlobal, global[SettingKeys.tabTitleFontFamily] ?? systemName)
  }

  /// ハーネスの既定 CLI サブ先頭行（解除行）のラベル。
  func harnessDefaultAgentResetRowLabel(_ l10n: LocalizationStore) -> String {
    if scope == .global {
      return l10n.string(.settingsHarnessDefaultAgentAutoRow)
    }
    let inherited =
      global[SettingKeys.harnessDefaultAgent] ?? l10n.string(.settingsHarnessDefaultAgentAuto)
    return l10n.format(.settingsInheritGlobal, inherited)
  }

  /// global スコープでアクティブ WS がこの行を上書きしているときの注記（画面に効いている値との差）。
  /// 上書きしていない行と workspace スコープ（実効値そのものを出す）では nil。
  func workspaceOverrideNote(_ d: SettingDescriptor, _ l10n: LocalizationStore) -> String? {
    guard scope == .global, let v = override.value(d.id) else { return nil }
    return l10n.format(.settingsWorkspaceOverrideNote, d.display(v, l10n))
  }

  // MARK: - 適用

  /// 単一代入を現在スコープに応じ global／override へ反映する（提示元への通知は呼び出し側）。
  mutating func apply(_ change: SettingChange) {
    apply(change, scope: scope)
  }

  /// 単一代入を明示スコープの層へ直接反映する。
  mutating func apply(_ change: SettingChange, scope targetScope: SettingsScope) {
    switch targetScope {
    case .global: global.apply(change)
    case .workspace: override.apply(change)
    }
  }

  /// 当該項目を解除する単一代入（value=nil）。
  func clearChange(for id: SettingID) -> SettingChange { SettingChange(id: id, value: nil) }
}
