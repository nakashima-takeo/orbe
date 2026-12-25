import Foundation

enum HarnessPromptPreviewTarget: Equatable, Sendable {
  case root
  case role(HarnessRoleIdentity)
}

enum HarnessPromptSectionKind: Equatable, Hashable, Sendable {
  case baseTemplate
  case globalInstruction
  case sharedInstruction(HarnessSharedInstructionFile)
  case repositoryInstruction
  case workspaceInstruction
  case skills
  case roles
  case roleBody(HarnessRoleIdentity)

  var isInstructionLayer: Bool {
    switch self {
    case .globalInstruction, .sharedInstruction, .repositoryInstruction, .workspaceInstruction:
      true
    case .baseTemplate, .skills, .roles, .roleBody:
      false
    }
  }

  var isCatalogLayer: Bool {
    switch self {
    case .skills, .roles:
      true
    case .baseTemplate, .globalInstruction, .sharedInstruction, .repositoryInstruction,
      .workspaceInstruction, .roleBody:
      false
    }
  }
}

struct HarnessPromptSection: Equatable, Sendable {
  let kind: HarnessPromptSectionKind
  let text: String
  let body: String
}

struct HarnessSystemPromptPreview: Equatable, Sendable {
  let kind: HarnessAgentKind
  let role: HarnessRoleIdentity?
  let repositoryTarget: HarnessRepositoryTarget?
  let sections: [HarnessPromptSection]
  let sharedInstructions: HarnessCLISharedInstructionsSnapshot
  let skillCount: Int
  let roleCount: Int
  let roleUnavailableReason: String?
  let text: String
}

/// 実行時 `composeSystemPrompt` と設定画面プレビューで共有するプロンプト合成エンジン。
enum HarnessPromptComposer {
  private struct ResolvedContext {
    let repositoryTarget: HarnessRepositoryTarget?
    let runtime: HarnessExtensionRuntimeView
    let sharedInstructions: HarnessCLISharedInstructionsSnapshot
  }

  private struct SessionPlan {
    let mode: HarnessPromptTemplate.RoleMode
    let hasAgentTool: Bool
    let roleIdentity: HarnessRoleIdentity?
    let roleBodyDefinition: HarnessRoleDefinition?
    let skills: [HarnessExtensionRuntimeSkill]
    let roles: [HarnessExtensionRuntimeRole]
    let roleUnavailableReason: String?
  }

  static func composeForRuntime(
    kind: HarnessAgentKind,
    session: HarnessPromptSessionContext,
    workspaceId: UUID?,
    preloaded: HarnessExtensionRuntimeLoadResult,
    config: HarnessConfigSnapshot
  ) -> HarnessSystemPromptPreview {
    let context = makeResolvedContext(
      kind: kind, target: preloaded.repositoryTarget, runtime: preloaded.runtime, config: config)
    let plan = makeRuntimePlan(session: session, runtime: context.runtime)
    return buildPreview(
      kind: kind, workspaceId: workspaceId, config: config, plan: plan, context: context)
  }

  /// 読み込み済みの実行用カタログと設定スナップショット・チーム共有ファイルからプレビューを合成する。役割は
  /// 継続と同じ規則（所属層の一致・有効・信頼済み）で解決し、利用できなければツールの節と一覧を持たない。
  static func previewRuntime(
    kind: HarnessAgentKind,
    target: HarnessPromptPreviewTarget,
    workspaceId: UUID?,
    catalog: HarnessExtensionRuntimeLoadResult,
    config: HarnessConfigSnapshot
  ) -> HarnessSystemPromptPreview {
    switch target {
    case .root:
      return composeForRuntime(
        kind: kind, session: .root, workspaceId: workspaceId, preloaded: catalog, config: config)
    case .role(let identity):
      switch catalog.runtime.resolveRoleForResume(identity) {
      case .available(let active):
        let definition = HarnessRoleDefinition(
          identity: active.identity, instructions: active.instructions)
        return composeForRuntime(
          kind: kind, session: .roleChild(definition, canSpawnAgent: true),
          workspaceId: workspaceId, preloaded: catalog, config: config)
      case .unavailable(let reason):
        let context = makeResolvedContext(
          kind: kind, target: catalog.repositoryTarget, runtime: catalog.runtime, config: config)
        let plan = SessionPlan(
          mode: .unavailableRole, hasAgentTool: false, roleIdentity: identity,
          roleBodyDefinition: nil, skills: [], roles: [], roleUnavailableReason: reason)
        return buildPreview(
          kind: kind, workspaceId: workspaceId, config: config, plan: plan, context: context)
      }
    }
  }

  static func assemble(sections: [HarnessPromptSection]) -> String {
    guard !sections.isEmpty else { return "" }
    var blocks: [String] = []
    var insertedInstructionsHeading = false
    var insertedCatalogHeading = false
    for section in sections {
      if section.kind.isInstructionLayer, !insertedInstructionsHeading {
        blocks.append("# 指示")
        insertedInstructionsHeading = true
      } else if section.kind.isCatalogLayer, !insertedCatalogHeading {
        blocks.append("# 利用可能なスキルと役割")
        insertedCatalogHeading = true
      }
      blocks.append(section.text)
    }
    return blocks.joined(separator: "\n\n") + "\n"
  }
}

extension HarnessPromptComposer {
  private static func makeResolvedContext(
    kind: HarnessAgentKind,
    target: HarnessRepositoryTarget?,
    runtime: HarnessExtensionRuntimeView,
    config: HarnessConfigSnapshot
  ) -> ResolvedContext {
    let shared = HarnessSharedInstructionLoader.loadForCLI(kind, target: target, config: config)
    return ResolvedContext(repositoryTarget: target, runtime: runtime, sharedInstructions: shared)
  }

  /// 親・子とも全スキルを使える。役割を起動できるのは親と、ネスト深さの上限に達していない子に限る。
  private static func makeRuntimePlan(
    session: HarnessPromptSessionContext, runtime: HarnessExtensionRuntimeView
  ) -> SessionPlan {
    switch session {
    case .root:
      return SessionPlan(
        mode: .root, hasAgentTool: true, roleIdentity: nil, roleBodyDefinition: nil,
        skills: runtime.skills, roles: runtime.roles, roleUnavailableReason: nil)
    case .rolelessChild(let canSpawn):
      return SessionPlan(
        mode: .rolelessChild, hasAgentTool: canSpawn, roleIdentity: nil, roleBodyDefinition: nil,
        skills: runtime.skills, roles: canSpawn ? runtime.roles : [], roleUnavailableReason: nil)
    case .roleChild(let role, let canSpawn):
      return SessionPlan(
        mode: .roleChild, hasAgentTool: canSpawn, roleIdentity: role.identity,
        roleBodyDefinition: role, skills: runtime.skills, roles: canSpawn ? runtime.roles : [],
        roleUnavailableReason: nil)
    }
  }

  private static func buildPreview(
    kind: HarnessAgentKind,
    workspaceId: UUID?,
    config: HarnessConfigSnapshot,
    plan: SessionPlan,
    context: ResolvedContext
  ) -> HarnessSystemPromptPreview {
    let baseText = HarnessPromptTemplate.render(
      mode: plan.mode, hasAgentTool: plan.hasAgentTool,
      hasControlServer: HarnessControlMCPServer.socketPath != nil, workspaceId: workspaceId)
    var sections: [HarnessPromptSection] = [
      HarnessPromptSection(kind: .baseTemplate, text: baseText, body: baseText)
    ]
    appendInstructionSections(
      into: &sections, context: context, workspaceId: workspaceId, config: config)
    appendCatalogSections(into: &sections, plan: plan)
    if let roleBody = plan.roleBodyDefinition.flatMap(makeRoleBodySection) {
      sections.append(roleBody)
    }
    return HarnessSystemPromptPreview(
      kind: kind, role: plan.roleIdentity, repositoryTarget: context.repositoryTarget,
      sections: sections, sharedInstructions: context.sharedInstructions,
      skillCount: plan.skills.count, roleCount: plan.roles.count,
      roleUnavailableReason: plan.roleUnavailableReason, text: assemble(sections: sections))
  }

  private static func appendInstructionSections(
    into sections: inout [HarnessPromptSection],
    context: ResolvedContext,
    workspaceId: UUID?,
    config: HarnessConfigSnapshot
  ) {
    if let global = normalizedInstruction(scope: .global, config: config) {
      sections.append(
        .init(kind: .globalInstruction, text: "## グローバル指示\n\n\(global)", body: global))
    }
    for entry in context.sharedInstructions.entries {
      if let content = entry.includedContent {
        let heading = "## チーム共有指示（\(entry.file.rawValue)）"
        sections.append(
          .init(
            kind: .sharedInstruction(entry.file), text: "\(heading)\n\n\(content)", body: content))
      }
    }
    if let commonDir = context.repositoryTarget?.gitCommonDir,
      let repository = normalizedInstruction(scope: .repository(commonDir), config: config)
    {
      sections.append(
        .init(
          kind: .repositoryInstruction, text: "## リポジトリ共通指示\n\n\(repository)",
          body: repository))
    }
    if let workspaceId,
      let workspace = normalizedInstruction(scope: .workspace(workspaceId), config: config)
    {
      sections.append(
        .init(
          kind: .workspaceInstruction, text: "## workspace 固有指示\n\n\(workspace)",
          body: workspace))
    }
  }

  private static func appendCatalogSections(
    into sections: inout [HarnessPromptSection],
    plan: SessionPlan
  ) {
    if !plan.skills.isEmpty {
      let lines = plan.skills.map(formatSkillLine).joined(separator: "\n")
      sections.append(.init(kind: .skills, text: "## 使えるスキル\n\n\(lines)", body: lines))
    }
    if !plan.roles.isEmpty {
      let lines = plan.roles.map(formatRoleLine).joined(separator: "\n")
      sections.append(.init(kind: .roles, text: "## 起動できる役割\n\n\(lines)", body: lines))
    }
  }

  /// 役割に指示があり、正規化後も空でないときだけ作る。
  private static func makeRoleBodySection(role: HarnessRoleDefinition) -> HarnessPromptSection? {
    guard let instructions = role.instructions else { return nil }
    let trimmedBody = HarnessInstructionText.normalizeForPrompt(instructions)
    guard !trimmedBody.isEmpty else { return nil }
    return HarnessPromptSection(
      kind: .roleBody(role.identity), text: "# あなたの役割: \(role.name)\n\n\(trimmedBody)",
      body: trimmedBody)
  }

  private static func normalizedInstruction(
    scope: HarnessInstructionScope, config: HarnessConfigSnapshot
  ) -> String? {
    guard let raw = config.instruction(scope: scope) else { return nil }
    let normalized = HarnessInstructionText.normalizeForPrompt(raw)
    return normalized.isEmpty ? nil : normalized
  }

  private static func formatSkillLine(_ skill: HarnessExtensionRuntimeSkill) -> String {
    formatLine(name: skill.name.rawValue, description: skill.description)
  }

  private static func formatRoleLine(_ role: HarnessExtensionRuntimeRole) -> String {
    formatLine(name: role.name.rawValue, description: role.description)
  }

  private static func formatLine(name: String, description raw: String) -> String {
    let description = sanitizeDescription(raw)
    return description.isEmpty ? "- \(name)" : "- \(name): \(description)"
  }

  static func sanitizeDescription(_ raw: String) -> String {
    HarnessTextSanitizer.sanitizeTitle(raw, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }
}
