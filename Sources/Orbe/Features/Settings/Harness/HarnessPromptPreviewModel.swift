import Foundation

/// 「合成プレビュー」サブパレットの状態モデル。
/// 入場時に単一の設定スナップショットと実行用カタログを 1 回だけ取得して保持し、
/// CLI・役割切替時はその入場スナップショット基準で再合成する（外部変更や DB 状態の再評価は再入場で反映）。
@MainActor
@Observable
final class HarnessPromptPreviewModel {
  let context: HarnessSettingsContext
  let configSnapshot: HarnessConfigSnapshot
  let catalog: HarnessExtensionRuntimeLoadResult

  private(set) var activeAgent: HarnessAgentKind
  private(set) var selectedTarget: HarnessPromptPreviewTarget = .root
  private(set) var preview: HarnessSystemPromptPreview
  private(set) var totalCharacterCount: Int
  private(set) var displayPreview: HarnessTextSanitizer.UntrustedDisplayPreview
  private(set) var copiedFeedback = false

  init(context: HarnessSettingsContext, initialAgent: HarnessAgentKind? = nil) {
    self.context = context
    let configSnapshot = context.configStore.snapshot()
    let loadedCatalog = context.loadRuntimeCatalog(config: configSnapshot)
    let resolvedAgent = initialAgent ?? .claude
    let initialPreview = HarnessPromptComposer.previewRuntime(
      kind: resolvedAgent,
      target: .root,
      workspaceId: context.workspaceId,
      catalog: loadedCatalog,
      config: configSnapshot)
    self.configSnapshot = configSnapshot
    self.catalog = loadedCatalog
    self.activeAgent = resolvedAgent
    self.preview = initialPreview
    self.totalCharacterCount = initialPreview.text.count
    self.displayPreview = HarnessTextSanitizer.formatForUntrustedDisplay(initialPreview.text)
  }

  var isConfigAvailable: Bool { configSnapshot.isAvailable }

  /// 入場時の対象と設定で見た `.orbe/` の状態（実行用カタログへ含めたかの理由）。
  var repositoryExtensionsState: HarnessRepositoryTrustModel.State {
    HarnessRepositoryTrustModel.state(target: catalog.repositoryTarget, config: configSnapshot)
  }

  var hasIncompleteCatalog: Bool {
    catalog.runtime.userRuntimeIncomplete || catalog.runtime.repositoryRuntimeIncomplete
  }

  var availableRoles: [HarnessExtensionRuntimeRole] { catalog.runtime.roles }

  var displayText: String { displayPreview.text }

  var isDisplayTruncated: Bool { displayPreview.truncated }

  var containsHiddenCharacters: Bool { displayPreview.containsHiddenCharacters }

  func selectAgent(_ kind: HarnessAgentKind) {
    guard kind != activeAgent else { return }
    activeAgent = kind
    copiedFeedback = false
    recompose()
  }

  func cycleAgent(forward: Bool) {
    let all = HarnessAgentKind.allCases
    guard let current = all.firstIndex(of: activeAgent) else { return }
    let next = (current + (forward ? 1 : all.count - 1)) % all.count
    selectAgent(all[next])
  }

  func selectTarget(_ target: HarnessPromptPreviewTarget) {
    guard target != selectedTarget else { return }
    selectedTarget = target
    copiedFeedback = false
    recompose()
  }

  func copyFullText() {
    context.copyToClipboard(preview.text)
    copiedFeedback = true
  }

  func instructionCharCount(for kind: HarnessPromptSectionKind) -> Int? {
    preview.sections.first(where: { $0.kind == kind })?.body.count
  }

  var hasAppliedRoleBody: Bool {
    guard case .role(let identity) = selectedTarget,
      let section = preview.sections.first(where: { $0.kind == .roleBody(identity) })
    else { return false }
    return !section.body.isEmpty
  }

  private func recompose() {
    let updated = HarnessPromptComposer.previewRuntime(
      kind: activeAgent,
      target: selectedTarget,
      workspaceId: context.workspaceId,
      catalog: catalog,
      config: configSnapshot)
    preview = updated
    totalCharacterCount = updated.text.count
    displayPreview = HarnessTextSanitizer.formatForUntrustedDisplay(updated.text)
  }
}
