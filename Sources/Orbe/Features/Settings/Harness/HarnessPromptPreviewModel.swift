import Foundation

/// 「合成プレビュー」サブパレットの状態モデル。
/// 入場時に 1 回だけ `HarnessCatalog` を読み込み、CLI・役割切替時は純関数オーバーロードで高速再合成する。
@MainActor
@Observable
final class HarnessPromptPreviewModel {
  static let maxDisplayScalars = HarnessSettingsContext.maxPreviewDisplayScalars

  let context: HarnessSettingsContext
  let catalog: HarnessCatalog

  private(set) var activeAgent: HarnessAgentKind
  private(set) var selectedTarget: HarnessPromptPreviewTarget = .root
  private(set) var preview: HarnessSystemPromptPreview
  private(set) var copiedFeedback = false

  init(context: HarnessSettingsContext) {
    self.context = context
    let initialConfig = context.configStore.snapshot()
    let effectivePath = HarnessRepositoryTarget.effectivePath(
      tabCwd: context.tabCwd, workspaceRootPath: context.workspaceRootPath)
    let loadedCatalog = HarnessCatalogLoader.load(
      userRoot: context.userRoot,
      repositoryPath: effectivePath,
      workspaceId: context.workspaceId,
      config: initialConfig)
    let initialAgent = context.effectiveHarnessDefaultAgent ?? .claude
    self.catalog = loadedCatalog
    self.activeAgent = initialAgent
    self.preview = HarnessPromptComposer.preview(
      kind: initialAgent,
      target: .root,
      workspaceId: context.workspaceId,
      catalog: loadedCatalog,
      config: initialConfig)
  }

  var availableRoles: [HarnessRuntimeRole] { catalog.runtime.roles }

  var totalCharacterCount: Int { preview.text.count }

  var displayResult: (text: String, truncated: Bool) {
    HarnessSettingsContext.truncateForDisplay(preview.text, maxScalars: Self.maxDisplayScalars)
  }

  var displayText: String { displayResult.text }

  var isDisplayTruncated: Bool { displayResult.truncated }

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
    guard let section = preview.sections.first(where: { $0.kind == kind }) else { return nil }
    if let range = section.text.range(of: "\n\n") {
      return section.text[range.upperBound...].count
    }
    return section.text.count
  }

  var hasAppliedRoleBody: Bool {
    guard case .role(let identity) = selectedTarget else { return false }
    return preview.sections.contains { $0.kind == .roleBody(identity) }
  }

  private func recompose() {
    preview = HarnessPromptComposer.preview(
      kind: activeAgent,
      target: selectedTarget,
      workspaceId: context.workspaceId,
      catalog: catalog,
      config: context.configStore.snapshot())
  }
}
