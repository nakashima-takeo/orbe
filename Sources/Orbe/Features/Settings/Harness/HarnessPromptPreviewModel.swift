import Foundation

/// 「合成プレビュー」サブパレットの状態モデル。
/// 入場時に単一の設定スナップショットと実行用カタログを 1 回だけ取得して保持し、
/// CLI・役割切替時はその入場スナップショット基準で再合成する（外部変更や DB 状態の再評価は再入場で反映）。
@MainActor
@Observable
final class HarnessPromptPreviewModel {
  static let maxDisplayScalars = HarnessSettingsContext.maxPreviewDisplayScalars

  let context: HarnessSettingsContext
  let configSnapshot: HarnessConfigSnapshot
  let catalog: HarnessCatalogLoader.RuntimeLoadResult

  private(set) var activeAgent: HarnessAgentKind
  private(set) var selectedTarget: HarnessPromptPreviewTarget = .root
  private(set) var preview: HarnessSystemPromptPreview
  private(set) var totalCharacterCount: Int
  private(set) var displayPreview: HarnessSettingsContext.UntrustedDisplayPreview
  private(set) var copiedFeedback = false

  init(context: HarnessSettingsContext, initialAgent: HarnessAgentKind? = nil) {
    self.context = context
    let configSnapshot = context.configStore.snapshot()
    let effectivePath = HarnessRepositoryTarget.effectivePath(
      tabCwd: context.tabCwd, workspaceRootPath: context.workspaceRootPath)
    let loadedCatalog = HarnessCatalogLoader.loadRuntime(
      userRoot: context.userRoot,
      repositoryPath: effectivePath,
      workspaceId: context.workspaceId,
      config: configSnapshot)
    let resolvedAgent = initialAgent ?? context.effectiveHarnessDefaultAgent ?? .claude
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
    self.displayPreview = HarnessSettingsContext.formatForUntrustedDisplay(
      initialPreview.text, maxScalars: Self.maxDisplayScalars)
  }

  var isConfigAvailable: Bool { configSnapshot.isAvailable }

  var availableRoles: [HarnessRuntimeRole] { catalog.runtime.roles }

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
    displayPreview = HarnessSettingsContext.formatForUntrustedDisplay(
      updated.text, maxScalars: Self.maxDisplayScalars)
  }
}
