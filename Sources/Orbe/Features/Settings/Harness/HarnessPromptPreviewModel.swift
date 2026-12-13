import Foundation

/// 「合成プレビュー」サブパレットの状態モデル。
/// 入場時にスキル・役割の実行用カタログのみ 1 回読み込み、CLI・役割切替時は最新設定とチーム共有ファイルを再評価して合成する。
@MainActor
@Observable
final class HarnessPromptPreviewModel {
  static let maxDisplayScalars = HarnessSettingsContext.maxPreviewDisplayScalars

  let context: HarnessSettingsContext
  let catalog: HarnessCatalogLoader.RuntimeLoadResult

  private(set) var activeAgent: HarnessAgentKind
  private(set) var selectedTarget: HarnessPromptPreviewTarget = .root
  private(set) var preview: HarnessSystemPromptPreview
  private(set) var totalCharacterCount: Int
  private(set) var displayPreview: HarnessSettingsContext.UntrustedDisplayPreview
  private(set) var copiedFeedback = false

  init(context: HarnessSettingsContext) {
    self.context = context
    let initialConfig = context.configStore.snapshot()
    let effectivePath = HarnessRepositoryTarget.effectivePath(
      tabCwd: context.tabCwd, workspaceRootPath: context.workspaceRootPath)
    let loadedCatalog = HarnessCatalogLoader.loadRuntime(
      userRoot: context.userRoot,
      repositoryPath: effectivePath,
      workspaceId: context.workspaceId,
      config: initialConfig)
    let initialAgent = context.effectiveHarnessDefaultAgent ?? .claude
    let initialPreview = HarnessPromptComposer.previewRuntime(
      kind: initialAgent,
      target: .root,
      workspaceId: context.workspaceId,
      catalog: loadedCatalog,
      config: initialConfig)
    self.catalog = loadedCatalog
    self.activeAgent = initialAgent
    self.preview = initialPreview
    self.totalCharacterCount = initialPreview.text.count
    self.displayPreview = HarnessSettingsContext.formatForUntrustedDisplay(
      initialPreview.text, maxScalars: Self.maxDisplayScalars)
  }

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
    return !section.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private func recompose() {
    let updated = HarnessPromptComposer.previewRuntime(
      kind: activeAgent,
      target: selectedTarget,
      workspaceId: context.workspaceId,
      catalog: catalog,
      config: context.configStore.snapshot())
    preview = updated
    totalCharacterCount = updated.text.count
    displayPreview = HarnessSettingsContext.formatForUntrustedDisplay(
      updated.text, maxScalars: Self.maxDisplayScalars)
  }
}
