import Foundation

extension HarnessPromptComposer {
  /// 入場時に読み込み済みの `HarnessCatalog` を使い、ディスク再走査なしでプロンプトを純関数合成する。
  static func preview(
    kind: HarnessAgentKind,
    target: HarnessPromptPreviewTarget,
    workspaceId: UUID?,
    catalog: HarnessCatalog,
    config: HarnessConfigSnapshot
  ) -> HarnessSystemPromptPreview {
    let repoTarget = catalog.full.repositoryTarget
    let shared = HarnessSharedInstructionLoader.loadForCLI(
      kind, target: repoTarget, config: config)
    let context = ResolvedContext(
      repositoryTarget: repoTarget,
      runtime: catalog.runtime,
      sharedInstructions: shared
    )
    let plan: SessionPlan
    switch target {
    case .root:
      plan = makeRuntimePlan(role: nil, runtime: context.runtime)
    case .role(let identity):
      if let active = context.runtime.rolesByName[identity.name], active.identity == identity {
        plan = makeRuntimePlan(role: active.definition, runtime: context.runtime)
      } else {
        plan = makeUnavailableRolePlan(
          identity: identity, full: catalog.full, runtime: context.runtime)
      }
    }
    return buildPreview(
      kind: kind, workspaceId: workspaceId, config: config, plan: plan, context: context)
  }
}
