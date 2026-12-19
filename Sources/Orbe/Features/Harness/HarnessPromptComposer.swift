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
    let runtime: HarnessCatalogRuntimeView
    let sharedInstructions: HarnessCLISharedInstructionsSnapshot
  }

  private struct SessionPlan {
    let mode: HarnessPromptTemplate.RoleMode
    let hasSkillTool: Bool
    let hasAgentTool: Bool
    let roleIdentity: HarnessRoleIdentity?
    let roleBodyDefinition: HarnessRoleDefinition?
    let skills: [HarnessRuntimeSkill]
    let roles: [HarnessRuntimeRole]
    let roleUnavailableReason: String?
  }

  static func composeForRuntime(
    kind: HarnessAgentKind,
    session: HarnessPromptSessionContext,
    workspaceId: UUID?,
    preloaded: HarnessCatalogLoader.RuntimeLoadResult,
    config: HarnessConfigSnapshot
  ) -> HarnessSystemPromptPreview {
    let context = makeResolvedContext(
      kind: kind, target: preloaded.repositoryTarget, runtime: preloaded.runtime, config: config)
    let plan = makeRuntimePlan(session: session, runtime: context.runtime)
    return buildPreview(
      kind: kind, workspaceId: workspaceId, config: config, plan: plan, context: context)
  }

  /// 読み込み済みの実行用カタログと設定スナップショット・チーム共有ファイルからプレビューを合成する。
  static func previewRuntime(
    kind: HarnessAgentKind,
    target: HarnessPromptPreviewTarget,
    workspaceId: UUID?,
    catalog: HarnessCatalogLoader.RuntimeLoadResult,
    config: HarnessConfigSnapshot
  ) -> HarnessSystemPromptPreview {
    switch target {
    case .root:
      return composeForRuntime(
        kind: kind, session: .root, workspaceId: workspaceId, preloaded: catalog, config: config)
    case .role(let identity):
      if let active = catalog.runtime.rolesByName[identity.name], active.identity == identity {
        return composeForRuntime(
          kind: kind, session: .roleChild(active.definition, canSpawnAgent: true),
          workspaceId: workspaceId, preloaded: catalog, config: config)
      }
      let context = makeResolvedContext(
        kind: kind, target: catalog.repositoryTarget, runtime: catalog.runtime, config: config)
      let plan = makeUnavailableRolePlan(identity: identity, runtime: context.runtime)
      return buildPreview(
        kind: kind, workspaceId: workspaceId, config: config, plan: plan, context: context)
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
    runtime: HarnessCatalogRuntimeView,
    config: HarnessConfigSnapshot
  ) -> ResolvedContext {
    let shared = HarnessSharedInstructionLoader.loadForCLI(kind, target: target, config: config)
    return ResolvedContext(repositoryTarget: target, runtime: runtime, sharedInstructions: shared)
  }

  /// 親と役割なしの子は全スキル・全役割を使える。役割ありの子は役割の許可の範囲に限る。深さの上限に達した子は
  /// `Agent` を持たない。
  private static func makeRuntimePlan(
    session: HarnessPromptSessionContext, runtime: HarnessCatalogRuntimeView
  ) -> SessionPlan {
    let role: HarnessRoleDefinition
    let canSpawnAgent: Bool
    switch session {
    case .root:
      return SessionPlan(
        mode: .root, hasSkillTool: true, hasAgentTool: true,
        roleIdentity: nil, roleBodyDefinition: nil,
        skills: runtime.skills, roles: runtime.roles, roleUnavailableReason: nil)
    case .rolelessChild(let canSpawn):
      return SessionPlan(
        mode: .rolelessChild, hasSkillTool: true, hasAgentTool: canSpawn,
        roleIdentity: nil, roleBodyDefinition: nil,
        skills: runtime.skills, roles: canSpawn ? runtime.roles : [], roleUnavailableReason: nil)
    case .roleChild(let definition, let canSpawn):
      role = definition
      canSpawnAgent = canSpawn
    }
    let hasSkillTool = !role.allowedSkills.isEmpty
    let hasAgentTool = canSpawnAgent && !role.allowedRoles.isEmpty
    let activeRole: HarnessRuntimeRole?
    if let candidate = runtime.rolesByName[role.name], candidate.identity == role.identity {
      activeRole = candidate
    } else {
      activeRole = nil
    }
    let skills =
      hasSkillTool ? activeRole.map { resolveRuntimeSkills(for: $0, in: runtime) } ?? [] : []
    let roles =
      hasAgentTool ? activeRole.map { resolveRuntimeRoles(for: $0, in: runtime) } ?? [] : []
    return SessionPlan(
      mode: .roleChild, hasSkillTool: hasSkillTool, hasAgentTool: hasAgentTool,
      roleIdentity: role.identity, roleBodyDefinition: role,
      skills: skills, roles: roles, roleUnavailableReason: nil)
  }

  private static func makeUnavailableRolePlan(
    identity: HarnessRoleIdentity,
    runtime: HarnessCatalogRuntimeView
  ) -> SessionPlan {
    SessionPlan(
      mode: .roleChild, hasSkillTool: false, hasAgentTool: false,
      roleIdentity: identity, roleBodyDefinition: nil,
      skills: [], roles: [], roleUnavailableReason: runtime.roleUnavailableReason(for: identity))
  }

  private static func buildPreview(
    kind: HarnessAgentKind,
    workspaceId: UUID?,
    config: HarnessConfigSnapshot,
    plan: SessionPlan,
    context: ResolvedContext
  ) -> HarnessSystemPromptPreview {
    let baseText = HarnessPromptTemplate.render(
      mode: plan.mode, hasSkillTool: plan.hasSkillTool, hasAgentTool: plan.hasAgentTool)
    var sections: [HarnessPromptSection] = [
      HarnessPromptSection(kind: .baseTemplate, text: baseText, body: baseText)
    ]
    appendInstructionSections(
      into: &sections, context: context, workspaceId: workspaceId, config: config)
    appendCatalogSections(into: &sections, plan: plan, runtime: context.runtime)
    if let role = plan.roleBodyDefinition {
      sections.append(makeRoleBodySection(role: role))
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
    plan: SessionPlan,
    runtime: HarnessCatalogRuntimeView
  ) {
    if !plan.skills.isEmpty {
      let lines = plan.skills.map(formatSkillLine).joined(separator: "\n")
      sections.append(.init(kind: .skills, text: "## 使えるスキル\n\n\(lines)", body: lines))
    }
    if !plan.roles.isEmpty {
      let lines = plan.roles.map { formatRoleLine($0, runtime: runtime) }.joined(separator: "\n")
      sections.append(.init(kind: .roles, text: "## 起動できる役割\n\n\(lines)", body: lines))
    }
  }

  private static func makeRoleBodySection(role: HarnessRoleDefinition) -> HarnessPromptSection {
    let trimmedBody = HarnessInstructionText.normalizeForPrompt(role.prompt)
    let text =
      trimmedBody.isEmpty
      ? "# あなたの役割: \(role.name)"
      : "# あなたの役割: \(role.name)\n\n\(trimmedBody)"
    return HarnessPromptSection(kind: .roleBody(role.identity), text: text, body: trimmedBody)
  }

  private static func normalizedInstruction(
    scope: HarnessInstructionScope, config: HarnessConfigSnapshot
  ) -> String? {
    guard let raw = config.instruction(scope: scope) else { return nil }
    let normalized = HarnessInstructionText.normalizeForPrompt(raw)
    return normalized.isEmpty ? nil : normalized
  }

  private static func resolveRuntimeSkills(
    for role: HarnessRuntimeRole, in runtime: HarnessCatalogRuntimeView
  ) -> [HarnessRuntimeSkill] {
    role.resolvedSkills.compactMap { ref in
      runtime.skillsByName[ref.name].flatMap { $0.source == ref.source ? $0 : nil }
    }
  }

  private static func resolveRuntimeRoles(
    for role: HarnessRuntimeRole, in runtime: HarnessCatalogRuntimeView
  ) -> [HarnessRuntimeRole] {
    role.resolvedRoles.compactMap { ref in
      runtime.rolesByName[ref.name].flatMap { $0.source == ref.source ? $0 : nil }
    }
  }

  private static func formatSkillLine(_ skill: HarnessRuntimeSkill) -> String {
    let description = sanitizeDescription(skill.description)
    return description.isEmpty ? "- \(skill.name)" : "- \(skill.name): \(description)"
  }

  private static func formatRoleLine(
    _ role: HarnessRuntimeRole, runtime: HarnessCatalogRuntimeView
  ) -> String {
    let description = sanitizeDescription(role.description)
    let base = description.isEmpty ? "- \(role.name)" : "- \(role.name): \(description)"
    let skillNames = resolveRuntimeSkills(for: role, in: runtime).map(\.name)
    guard !skillNames.isEmpty else { return base }
    return "\(base)（指定できるスキル: \(skillNames.joined(separator: ", "))）"
  }

  static func sanitizeDescription(_ raw: String) -> String {
    HarnessTextSanitizer.sanitizeTitle(raw, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }
}
