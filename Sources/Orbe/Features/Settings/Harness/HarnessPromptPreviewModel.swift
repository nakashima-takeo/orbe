import Foundation

@MainActor
@Observable
final class HarnessPromptPreviewModel {
  let context: HarnessSettingsContext
  let configSnapshot: HarnessConfigSnapshot
  let catalog: HarnessExtensionRuntimeLoadResult

  private(set) var activeCLI: HarnessAgentKind
  private(set) var selectedTarget: HarnessPromptPreviewTarget = .root
  private(set) var preview: HarnessSystemPromptPreview
  private(set) var totalCharacterCount: Int
  private(set) var displayPreview: HarnessTextSanitizer.UntrustedDisplayPreview
  private(set) var copiedFeedback = false

  init(context: HarnessSettingsContext, initialCLI: HarnessAgentKind? = nil) {
    self.context = context
    let configSnapshot = context.configStore.snapshot()
    let loadedCatalog = context.loadRuntimeCatalog(config: configSnapshot)
    let resolvedCLI = initialCLI ?? .claude
    let initialPreview = HarnessPromptComposer.previewRuntime(
      kind: resolvedCLI,
      target: .root,
      workspaceId: context.workspaceId,
      catalog: loadedCatalog,
      config: configSnapshot)
    self.configSnapshot = configSnapshot
    self.catalog = loadedCatalog
    self.activeCLI = resolvedCLI
    self.preview = initialPreview
    self.totalCharacterCount = initialPreview.text.count
    self.displayPreview = HarnessTextSanitizer.formatForUntrustedDisplay(initialPreview.text)
  }

  var isConfigAvailable: Bool { configSnapshot.isAvailable }

  var repositoryExtensionsState: HarnessRepositoryTrustModel.State {
    HarnessRepositoryTrustModel.state(target: catalog.repositoryTarget, config: configSnapshot)
  }

  var hasIncompleteCatalog: Bool {
    catalog.runtime.userRuntimeIncomplete || catalog.runtime.repositoryRuntimeIncomplete
  }

  var availableAgents: [HarnessExtensionRuntimeAgent] { catalog.runtime.agents }

  var displayText: String { displayPreview.text }

  var isDisplayTruncated: Bool { displayPreview.truncated }

  var containsHiddenCharacters: Bool { displayPreview.containsHiddenCharacters }

  func selectCLI(_ kind: HarnessAgentKind) {
    guard kind != activeCLI else { return }
    activeCLI = kind
    copiedFeedback = false
    recompose()
  }

  func cycleCLI(forward: Bool) {
    let all = HarnessAgentKind.allCases
    guard let current = all.firstIndex(of: activeCLI) else { return }
    let next = (current + (forward ? 1 : all.count - 1)) % all.count
    selectCLI(all[next])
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

  var hasAppliedAgentBody: Bool {
    guard case .agent(let identity) = selectedTarget,
      let section = preview.sections.first(where: { $0.kind == .agentBody(identity) })
    else { return false }
    return !section.body.isEmpty
  }

  private func recompose() {
    let updated = HarnessPromptComposer.previewRuntime(
      kind: activeCLI,
      target: selectedTarget,
      workspaceId: context.workspaceId,
      catalog: catalog,
      config: configSnapshot)
    preview = updated
    totalCharacterCount = updated.text.count
    displayPreview = HarnessTextSanitizer.formatForUntrustedDisplay(updated.text)
  }
}
