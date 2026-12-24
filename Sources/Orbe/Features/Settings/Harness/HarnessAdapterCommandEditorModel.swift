import Foundation
import Observation

/// ACP アダプタのカスタムコマンド編集画面（1 CLI 固定・グローバル / この workspace 切替）の観測可能状態。
@MainActor
@Observable
final class HarnessAdapterCommandEditorModel {
  enum TabIndicator: Equatable {
    case none
    case saved
    case dirty
  }

  enum Feedback: Equatable {
    case saved
    case clearedGlobal
    case resetToInherited
  }

  static let scopes: [SettingsScope] = [.global, .workspace]

  let kind: HarnessAgentKind
  var activeScope: SettingsScope
  var globalSaved: String?
  var workspaceSaved: String?
  var baselines: [SettingsScope: String]
  var drafts: [SettingsScope: String]
  var saveError: AgentLaunchCommand.SyntaxError?
  var feedback: Feedback?
  var isFieldFocused = false
  var syncRevision = 0
  private(set) var fallbackStatus: HarnessAdapterStatus

  @ObservationIgnored private let adapterResolver: HarnessAdapterResolver
  @ObservationIgnored private let installingKinds: () -> Set<HarnessAgentKind>
  @ObservationIgnored var onApply: (SettingChange, SettingsScope) -> Void = { _, _ in }
  @ObservationIgnored var onStateChanged: () -> Void = {}
  @ObservationIgnored var onRequestFocus: () -> Void = {}
  @ObservationIgnored var onDismiss: () -> Void = {}

  init(
    kind: HarnessAgentKind,
    globalSaved: String?,
    workspaceSaved: String?,
    adapterResolver: HarnessAdapterResolver,
    installingKinds: @escaping () -> Set<HarnessAgentKind>
  ) {
    self.kind = kind
    self.activeScope = workspaceSaved != nil ? .workspace : .global
    self.globalSaved = globalSaved
    self.workspaceSaved = workspaceSaved
    self.adapterResolver = adapterResolver
    self.installingKinds = installingKinds
    let initialBaselines: [SettingsScope: String] = [
      .global: globalSaved ?? "",
      .workspace: workspaceSaved ?? globalSaved ?? "",
    ]
    self.baselines = initialBaselines
    self.drafts = initialBaselines
    self.fallbackStatus = adapterResolver.inspect(
      for: kind, settings: EffectiveSettings(SettingsLayer()), installingKinds: installingKinds())
  }

  var currentDraft: String {
    get { drafts[activeScope] ?? "" }
    set {
      guard drafts[activeScope] != newValue else { return }
      drafts[activeScope] = newValue
      saveError = nil
      feedback = nil
      onStateChanged()
    }
  }

  func refreshFallbackStatus() {
    fallbackStatus = adapterResolver.inspect(
      for: kind, settings: EffectiveSettings(SettingsLayer()), installingKinds: installingKinds())
  }

  func savedCommand(for scope: SettingsScope) -> String? {
    scope == .global ? globalSaved : workspaceSaved
  }

  func fallbackCommand(for scope: SettingsScope) -> String {
    switch scope {
    case .global: ""
    case .workspace: globalSaved ?? ""
    }
  }

  func hasSavedValue(for scope: SettingsScope) -> Bool {
    savedCommand(for: scope) != nil
  }

  func isDirty(for scope: SettingsScope) -> Bool {
    let draft = drafts[scope] ?? ""
    let baseline = baselines[scope] ?? ""
    if AgentLaunchCommand.containsControlCharacter(draft) {
      return draft != baseline
    }
    return AgentLaunchCommand.trimASCIISpaces(draft) != baseline
  }

  func indicator(for scope: SettingsScope) -> TabIndicator {
    if isDirty(for: scope) { return .dirty }
    if hasSavedValue(for: scope) { return .saved }
    return .none
  }

  var canReset: Bool {
    hasSavedValue(for: activeScope) || isDirty(for: activeScope)
  }

  var isDraftEmpty: Bool {
    let raw = currentDraft
    return !AgentLaunchCommand.containsControlCharacter(raw)
      && AgentLaunchCommand.trimASCIISpaces(raw).isEmpty
  }

  var liveInspection: AgentLaunchCommand.Inspection? {
    guard !isDraftEmpty else { return nil }
    return AgentLaunchCommand.inspect(currentDraft, agent: "")
  }

  var displayedError: AgentLaunchCommand.SyntaxError? {
    liveInspection?.error ?? saveError
  }

  var displayedWarnings: [AgentLaunchCommand.Warning] {
    displayedError == nil ? (liveInspection?.warnings ?? []) : []
  }

  /// プレビュー欄へ表示する実効カスタムコマンド。空かつ下位フォールバック着地時は nil。
  var previewCustomCommand: String? {
    if isDraftEmpty {
      let fallback = fallbackCommand(for: activeScope)
      return fallback.isEmpty ? nil : fallback
    }
    let normalized = liveInspection?.normalized ?? ""
    return normalized.isEmpty ? currentDraft : normalized
  }

  func selectScope(_ scope: SettingsScope) {
    if activeScope != scope {
      activeScope = scope
      saveError = nil
      feedback = nil
      onStateChanged()
    }
    onRequestFocus()
  }

  func cycleScope(forward: Bool) {
    let next: SettingsScope = activeScope == .global ? .workspace : .global
    selectScope(next)
  }

  func confirm() {
    let key = SettingKeys.harnessAdapterCommand(for: kind)
    if isDraftEmpty {
      clearActive(key: key)
      return
    }
    guard isDirty(for: activeScope) else {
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
      guard normalized != baselines[activeScope] else {
        normalizeDraftToBaselineIfNeeded()
        return
      }
      let wasWorkspaceDirty = isDirty(for: .workspace)
      setStoredValue(normalized, for: activeScope)
      onApply(SettingChange(key, normalized), activeScope)
      baselines[activeScope] = normalized
      drafts[activeScope] = normalized
      if activeScope == .global {
        syncInheritedWorkspaceAfterGlobalChange(wasWorkspaceDirty: wasWorkspaceDirty)
      }
      syncRevision &+= 1
      feedback = .saved
      onStateChanged()
    }
  }

  func reset() {
    guard canReset else { return }
    clearActive(key: SettingKeys.harnessAdapterCommand(for: kind))
    onRequestFocus()
  }

  private func clearActive(key: SettingKey<String>) {
    let hadSaved = hasSavedValue(for: activeScope)
    let wasWorkspaceDirty = isDirty(for: .workspace)
    saveError = nil
    if hadSaved {
      setStoredValue(nil, for: activeScope)
      onApply(SettingChange(key, nil), activeScope)
      feedback = activeScope == .global ? .clearedGlobal : .resetToInherited
    } else {
      feedback = nil
    }
    let nextBaseline = fallbackCommand(for: activeScope)
    baselines[activeScope] = nextBaseline
    drafts[activeScope] = nextBaseline
    if activeScope == .global {
      syncInheritedWorkspaceAfterGlobalChange(wasWorkspaceDirty: wasWorkspaceDirty)
    }
    syncRevision &+= 1
    onStateChanged()
  }

  private func syncInheritedWorkspaceAfterGlobalChange(wasWorkspaceDirty: Bool) {
    guard workspaceSaved == nil else { return }
    let inherited = globalSaved ?? ""
    baselines[.workspace] = inherited
    if !wasWorkspaceDirty {
      drafts[.workspace] = inherited
    }
  }

  private func normalizeDraftToBaselineIfNeeded() {
    let baseline = baselines[activeScope] ?? ""
    guard drafts[activeScope] != baseline else { return }
    drafts[activeScope] = baseline
    syncRevision &+= 1
    onStateChanged()
  }

  private func setStoredValue(_ value: String?, for scope: SettingsScope) {
    switch scope {
    case .global: globalSaved = value
    case .workspace: workspaceSaved = value
    }
  }
}

extension HarnessAdapterCommandEditorModel {
  func fallbackSummary(_ l10n: LocalizationStore) -> String {
    switch fallbackStatus.resolution {
    case .launchable(let source):
      switch source {
      case .managed(let manifest):
        return l10n.format(
          .harnessAdapterSourceManaged, manifest.version.description,
          HarnessAdapterPresentation.distributionLabel(manifest.distribution))
      case .shellPATH(let executable, _):
        return l10n.format(
          .harnessAdapterSourcePath,
          HarnessAdapterPresentation.formattedPath(executable, kind: kind))
      case .custom:
        return l10n.string(.harnessAdapterSourceMissing)
      }
    case .installing:
      return l10n.string(.harnessAdapterSourceMissing)
    case .failed(let error):
      return error.isMissingAdapter
        ? l10n.string(.harnessAdapterSourceMissing)
        : HarnessAdapterPresentation.errorMessage(error, l10n: l10n)
    }
  }

  func errorMessage(_ error: AgentLaunchCommand.SyntaxError, l10n: LocalizationStore) -> String {
    switch error {
    case .controlCharacter: l10n.string(.settingsAgentCmdErrControlChar)
    case .empty, .noCommand: l10n.string(.settingsAgentCmdErrNoCommand)
    case .unclosedSingleQuote: l10n.string(.settingsAgentCmdErrSingleQuote)
    case .unclosedDoubleQuote: l10n.string(.settingsAgentCmdErrDoubleQuote)
    case .unclosedSubstitution(let token): l10n.format(.settingsAgentCmdErrSubstitution, token)
    case .unclosedGroup(let token): l10n.format(.settingsAgentCmdErrGroup, token)
    case .heredoc: l10n.string(.settingsAgentCmdErrHeredoc)
    case .trailingBackslash: l10n.string(.settingsAgentCmdErrTrailingSlash)
    case .comment: l10n.string(.settingsAgentCmdErrComment)
    case .consecutiveOperator(let op): l10n.format(.settingsAgentCmdErrConsecutiveOp, op)
    case .trailingOperator(let op): l10n.format(.settingsAgentCmdErrTrailingOp, op)
    case .trailingCompoundEnd(let token): l10n.format(.settingsAgentCmdErrCompoundEnd, token)
    case .shellSyntax: l10n.string(.settingsAgentCmdErrShellSyntax)
    }
  }

  func warningMessage(_ warning: AgentLaunchCommand.Warning, l10n: LocalizationStore) -> String {
    switch warning {
    case .compoundCommand: l10n.string(.harnessAdapterCmdWarnCompound)
    case .missingRequiredArgument: ""
    }
  }
}
