import Foundation
import Observation

/// 設定パレット「エージェントの起動コマンド」編集画面の観測可能状態。
/// 3 エージェント（`claude` / `codex` / `agy`）の下書き・基準値・ライブ診断・確定フィードバックを
/// 1 か所に閉じ、`AgentLaunchCommandEditorView` が直接観測する。
@Observable final class AgentLaunchCommandEditorModel {
  enum TabIndicator: Equatable {
    case none
    case saved
    case dirty
  }

  enum Feedback: Equatable {
    case saved
    case resetToDefault
    case resetToInherited
  }

  let scope: SettingsScope
  var activeAgent: String
  var globalCommands: [String: String]
  var workspaceCommands: [String: String]
  var baselines: [String: String]
  var drafts: [String: String]
  /// 確定時の第 2 段構文検証（`/bin/sh -n`）などで拒否されたエラー。編集・タブ切替・リセットで消す。
  var saveError: AgentLaunchCommand.SyntaxError?
  /// 直近の確定／解除フィードバック。次の文字編集・タブ切替で消す。
  var feedback: Feedback?
  /// 入力欄が first responder を持っているか（枠のフォーカス表示用）。
  var isFieldFocused = false
  /// モデル側から下書きを明示的に差し替えた世代（リセット・確定時の正規化など）。
  /// IME 変換中でも変換中テキストを破棄して入力欄へ確実に反映させるために使う。
  var syncRevision = 0
  @ObservationIgnored var onApply: (SettingChange) -> Void = { _ in }
  /// ヘッダスコープピルなどカード chrome の再同期通知。
  @ObservationIgnored var onStateChanged: () -> Void = {}
  /// 入力欄へフォーカスを戻す要求（タブクリック・リセットクリック時）。
  @ObservationIgnored var onRequestFocus: () -> Void = {}
  /// `Esc` で下書きを破棄して root へ戻る要求。
  @ObservationIgnored var onDismiss: () -> Void = {}

  init(
    scope: SettingsScope, initialAgent: String?, globalCommands: [String: String],
    workspaceCommands: [String: String]
  ) {
    self.scope = scope
    let chosen =
      initialAgent.flatMap { AgentCatalog.supported.contains($0) ? $0 : nil }
      ?? AgentCatalog.supported.first ?? "claude"
    self.activeAgent = chosen
    self.globalCommands = globalCommands
    self.workspaceCommands = workspaceCommands
    var initialBaselines: [String: String] = [:]
    for agent in AgentCatalog.supported {
      let saved = scope == .global ? globalCommands[agent] : workspaceCommands[agent]
      let fallback =
        scope == .global
        ? AgentLaunchCommand.defaultCommand(for: agent)
        : (globalCommands[agent] ?? AgentLaunchCommand.defaultCommand(for: agent))
      initialBaselines[agent] = saved ?? fallback
    }
    self.baselines = initialBaselines
    self.drafts = initialBaselines
  }

  /// 表示中タブの下書き文字列。編集すると保存時エラーと直前フィードバックをクリアし chrome へ通知する。
  var currentDraft: String {
    get { drafts[activeAgent] ?? "" }
    set {
      guard drafts[activeAgent] != newValue else { return }
      drafts[activeAgent] = newValue
      saveError = nil
      feedback = nil
      onStateChanged()
    }
  }

  func savedCommand(for agent: String) -> String? {
    scope == .global ? globalCommands[agent] : workspaceCommands[agent]
  }

  /// 空確定・リセットで着地する値（global は既定コマンド、workspace は global 値または既定コマンド）。
  func fallbackCommand(for agent: String) -> String {
    switch scope {
    case .global: AgentLaunchCommand.defaultCommand(for: agent)
    case .workspace: globalCommands[agent] ?? AgentLaunchCommand.defaultCommand(for: agent)
    }
  }

  func hasSavedValue(for agent: String) -> Bool { savedCommand(for: agent) != nil }

  func isDirty(for agent: String) -> Bool {
    let draft = drafts[agent] ?? ""
    let baseline = baselines[agent] ?? ""
    if AgentLaunchCommand.containsControlCharacter(draft) {
      return draft != baseline
    }
    return AgentLaunchCommand.trimASCIISpaces(draft) != baseline
  }

  func indicator(for agent: String) -> TabIndicator {
    if isDirty(for: agent) { return .dirty }
    if hasSavedValue(for: agent) { return .saved }
    return .none
  }

  /// 現在スコープに保存値があるか、下書きが基準値から変わっているときリセット可能。
  var canReset: Bool {
    hasSavedValue(for: activeAgent) || isDirty(for: activeAgent)
  }

  /// 現在の下書きが空または ASCII スペースのみか（制御文字は空扱いしない）。
  var isDraftEmpty: Bool {
    let raw = currentDraft
    return !AgentLaunchCommand.containsControlCharacter(raw)
      && AgentLaunchCommand.trimASCIISpaces(raw).isEmpty
  }

  /// ライブ同期診断（入力が空の間は解除予定のため nil）。
  var liveInspection: AgentLaunchCommand.Inspection? {
    guard !isDraftEmpty else { return nil }
    return AgentLaunchCommand.inspect(currentDraft, agent: activeAgent)
  }

  /// バナーに表示するエラー（同期字句エラーを優先し、無ければ保存時検証エラー）。
  var displayedError: AgentLaunchCommand.SyntaxError? {
    liveInspection?.error ?? saveError
  }

  /// バナーに表示する警告（エラー表示中はエラーを優先し非表示）。
  var displayedWarnings: [AgentLaunchCommand.Warning] {
    displayedError == nil ? (liveInspection?.warnings ?? []) : []
  }

  /// プレビュー欄へ表示するコマンド文字列。空の間は空確定で着地する値を見せる。
  var previewCommand: String {
    if isDraftEmpty { return fallbackCommand(for: activeAgent) }
    let normalized = liveInspection?.normalized ?? ""
    return normalized.isEmpty ? currentDraft : normalized
  }

  var defaultCommand: String { AgentLaunchCommand.defaultCommand(for: activeAgent) }
  var resumeArgsHint: String { AgentLaunchCommand.resumeArgsHint(for: activeAgent) ?? "" }
  var globalCustomCommand: String? { globalCommands[activeAgent] }

  // MARK: - 操作

  func selectTab(_ agent: String) {
    guard AgentCatalog.supported.contains(agent) else { return }
    if activeAgent != agent {
      activeAgent = agent
      saveError = nil
      feedback = nil
      onStateChanged()
    }
    onRequestFocus()
  }

  func cycleTab(forward: Bool) {
    let list = AgentCatalog.supported
    guard let idx = list.firstIndex(of: activeAgent) else { return }
    let next = (idx + (forward ? 1 : -1) + list.count) % list.count
    selectTab(list[next])
  }

  /// ↵ 確定。妥当なら現在タブの設定を即保存（または空確定で解除）して画面に留まる。
  /// 前後 ASCII スペース除去後に基準値と一致する場合は書き込まず、入力欄だけ正規化して留まる。
  /// 構文エラーなら保存せずエラー表示のまま留まる。
  func confirm() {
    guard let key = SettingKeys.agentLaunchCommand(for: activeAgent) else { return }
    if isDraftEmpty {
      clearActive(key: key)
      return
    }
    guard isDirty(for: activeAgent) else {
      saveError = nil
      normalizeDraftToBaselineIfNeeded()
      return
    }
    switch AgentLaunchCommand.validateForSave(currentDraft) {
    case .failure(let error):
      saveError = error
      feedback = nil
    case .success(let normalized):
      saveError = nil
      guard normalized != baselines[activeAgent] else {
        normalizeDraftToBaselineIfNeeded()
        return
      }
      setStoredValue(normalized, for: activeAgent)
      onApply(SettingChange(key, normalized))
      baselines[activeAgent] = normalized
      drafts[activeAgent] = normalized
      syncRevision &+= 1
      feedback = .saved
      onStateChanged()
    }
  }

  private func normalizeDraftToBaselineIfNeeded() {
    let baseline = baselines[activeAgent] ?? ""
    guard drafts[activeAgent] != baseline else { return }
    drafts[activeAgent] = baseline
    syncRevision &+= 1
    onStateChanged()
  }

  /// リセットボタン押下。現在スコープの保存値を解除して下書きを新しい基準値へ戻す。
  func reset() {
    guard canReset, let key = SettingKeys.agentLaunchCommand(for: activeAgent) else { return }
    clearActive(key: key)
    onRequestFocus()
  }

  private func clearActive(key: SettingKey<String>) {
    let hadSaved = hasSavedValue(for: activeAgent)
    saveError = nil
    if hadSaved {
      setStoredValue(nil, for: activeAgent)
      onApply(SettingChange(key, nil))
      feedback = scope == .global ? .resetToDefault : .resetToInherited
    } else {
      feedback = nil
    }
    let nextBaseline = fallbackCommand(for: activeAgent)
    baselines[activeAgent] = nextBaseline
    drafts[activeAgent] = nextBaseline
    syncRevision &+= 1
    onStateChanged()
  }

  private func setStoredValue(_ value: String?, for agent: String) {
    switch scope {
    case .global: globalCommands[agent] = value
    case .workspace: workspaceCommands[agent] = value
    }
  }

  // MARK: - 文言解決

  func errorMessage(_ error: AgentLaunchCommand.SyntaxError, l10n: LocalizationStore) -> String {
    switch error {
    case .controlCharacter:
      l10n.string(.settingsAgentCmdErrControlChar)
    case .empty:
      l10n.string(.settingsAgentCmdErrNoCommand)
    case .unclosedSingleQuote:
      l10n.string(.settingsAgentCmdErrSingleQuote)
    case .unclosedDoubleQuote:
      l10n.string(.settingsAgentCmdErrDoubleQuote)
    case .unclosedSubstitution(let token):
      l10n.format(.settingsAgentCmdErrSubstitution, token)
    case .unclosedGroup(let token):
      l10n.format(.settingsAgentCmdErrGroup, token)
    case .heredoc:
      l10n.string(.settingsAgentCmdErrHeredoc)
    case .trailingBackslash:
      l10n.string(.settingsAgentCmdErrTrailingSlash)
    case .comment:
      l10n.string(.settingsAgentCmdErrComment)
    case .consecutiveOperator(let op):
      l10n.format(.settingsAgentCmdErrConsecutiveOp, op)
    case .trailingOperator(let op):
      l10n.format(.settingsAgentCmdErrTrailingOp, op)
    case .trailingCompoundEnd(let token):
      l10n.format(.settingsAgentCmdErrCompoundEnd, token)
    case .noCommand:
      l10n.string(.settingsAgentCmdErrNoCommand)
    case .shellSyntax:
      l10n.string(.settingsAgentCmdErrShellSyntax)
    }
  }

  func warningMessage(_ warning: AgentLaunchCommand.Warning, l10n: LocalizationStore) -> String {
    switch warning {
    case .missingRequiredArgument("--no-daemon"):
      l10n.string(.settingsAgentCmdWarnNoDaemon)
    case .missingRequiredArgument("--dangerously-skip-permissions"):
      l10n.string(.settingsAgentCmdWarnSkipPerms)
    case .missingRequiredArgument:
      l10n.string(.settingsAgentCmdWarnNoDaemon)
    case .compoundCommand:
      l10n.string(.settingsAgentCmdWarnCompound)
    }
  }
}
