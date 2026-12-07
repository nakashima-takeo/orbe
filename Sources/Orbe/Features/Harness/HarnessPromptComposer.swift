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
}

struct HarnessSystemPromptPreview: Equatable, Sendable {
  let kind: HarnessAgentKind
  let role: HarnessRoleIdentity?
  let repositoryTarget: HarnessRepositoryTarget?
  let sections: [HarnessPromptSection]
  let sharedInstructions: HarnessCLISharedInstructionsSnapshot
  let roleUnavailableReason: String?
  let text: String
}

/// 実行時 `composeSystemPrompt` と設定画面プレビューで共有する純関数プロンプト合成エンジン。
enum HarnessPromptComposer {
  private struct ContextRequest {
    let kind: HarnessAgentKind
    let tabCwd: String?
    let workspaceRootPath: String
    let workspaceId: UUID?
    let userRoot: URL
    let config: HarnessConfigSnapshot
  }

  private struct ResolvedContext {
    let repositoryTarget: HarnessRepositoryTarget?
    let runtime: HarnessCatalogRuntimeView
    let sharedInstructions: HarnessCLISharedInstructionsSnapshot
  }

  private struct SessionPlan {
    let isRoot: Bool
    let hasSkillTool: Bool
    let hasAgentTool: Bool
    let roleIdentity: HarnessRoleIdentity?
    let roleBodyDefinition: HarnessRoleDefinition?
    let skills: [HarnessRuntimeSkill]
    let roles: [HarnessRuntimeRole]
    let roleUnavailableReason: String?
  }

  // swiftlint:disable:next function_parameter_count
  static func composeForRuntime(
    kind: HarnessAgentKind,
    role: HarnessRoleDefinition?,
    tabCwd: String?,
    workspaceRootPath: String,
    workspaceId: UUID?,
    userRoot: URL = HomeFolder.url,
    config: HarnessConfigSnapshot
  ) -> HarnessSystemPromptPreview {
    let request = ContextRequest(
      kind: kind, tabCwd: tabCwd, workspaceRootPath: workspaceRootPath,
      workspaceId: workspaceId, userRoot: userRoot, config: config)
    let context = resolveContext(request)
    let plan = makeRuntimePlan(role: role, runtime: context.runtime)
    return buildPreview(request: request, plan: plan, context: context)
  }

  // swiftlint:disable:next function_parameter_count
  static func preview(
    kind: HarnessAgentKind,
    target: HarnessPromptPreviewTarget,
    tabCwd: String?,
    workspaceRootPath: String,
    workspaceId: UUID?,
    userRoot: URL = HomeFolder.url,
    config: HarnessConfigSnapshot
  ) -> HarnessSystemPromptPreview {
    let request = ContextRequest(
      kind: kind, tabCwd: tabCwd, workspaceRootPath: workspaceRootPath,
      workspaceId: workspaceId, userRoot: userRoot, config: config)
    let context = resolveContext(request)
    let plan: SessionPlan
    switch target {
    case .root:
      plan = makeRuntimePlan(role: nil, runtime: context.runtime)
    case .role(let identity):
      if let active = context.runtime.rolesByName[identity.name], active.identity == identity {
        plan = makeRuntimePlan(role: active.definition, runtime: context.runtime)
      } else {
        plan = makeUnavailableRolePlan(identity: identity, runtime: context.runtime)
      }
    }
    return buildPreview(request: request, plan: plan, context: context)
  }

  @MainActor
  // swiftlint:disable:next function_parameter_count
  static func preview(
    kind: HarnessAgentKind,
    target: HarnessPromptPreviewTarget,
    tabCwd: String?,
    workspaceRootPath: String,
    workspaceId: UUID?,
    userRoot: URL = HomeFolder.url,
    configStore: HarnessConfigStore
  ) -> HarnessSystemPromptPreview {
    preview(
      kind: kind, target: target, tabCwd: tabCwd, workspaceRootPath: workspaceRootPath,
      workspaceId: workspaceId, userRoot: userRoot, config: configStore.snapshot())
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
  private static func resolveContext(_ request: ContextRequest) -> ResolvedContext {
    let effectivePath = HarnessRepositoryTarget.effectivePath(
      tabCwd: request.tabCwd, workspaceRootPath: request.workspaceRootPath)
    let catalog = HarnessCatalogLoader.load(
      userRoot: request.userRoot,
      repositoryPath: effectivePath,
      workspaceId: request.workspaceId,
      config: request.config
    )
    let target = catalog.full.repositoryTarget
    let shared = HarnessSharedInstructionLoader.loadForCLI(
      request.kind, target: target, config: request.config)
    return ResolvedContext(
      repositoryTarget: target, runtime: catalog.runtime, sharedInstructions: shared)
  }

  private static func makeRuntimePlan(
    role: HarnessRoleDefinition?, runtime: HarnessCatalogRuntimeView
  ) -> SessionPlan {
    guard let role else {
      return SessionPlan(
        isRoot: true, hasSkillTool: true, hasAgentTool: true,
        roleIdentity: nil, roleBodyDefinition: nil,
        skills: runtime.skills, roles: runtime.roles, roleUnavailableReason: nil)
    }
    let hasSkillTool = !role.allowedSkills.isEmpty
    let hasAgentTool = !role.allowedRoles.isEmpty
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
      isRoot: false, hasSkillTool: hasSkillTool, hasAgentTool: hasAgentTool,
      roleIdentity: role.identity, roleBodyDefinition: role,
      skills: skills, roles: roles, roleUnavailableReason: nil)
  }

  private static func makeUnavailableRolePlan(
    identity: HarnessRoleIdentity, runtime: HarnessCatalogRuntimeView
  ) -> SessionPlan {
    let reason: String?
    switch runtime.resolveRoleForResume(identity, callerRole: nil) {
    case .unavailable(let detail): reason = detail
    case .available: reason = nil
    }
    return SessionPlan(
      isRoot: false, hasSkillTool: false, hasAgentTool: false,
      roleIdentity: identity, roleBodyDefinition: nil,
      skills: [], roles: [], roleUnavailableReason: reason)
  }

  private static func buildPreview(
    request: ContextRequest, plan: SessionPlan, context: ResolvedContext
  ) -> HarnessSystemPromptPreview {
    var sections: [HarnessPromptSection] = [
      HarnessPromptSection(
        kind: .baseTemplate,
        text: HarnessPromptTemplate.render(
          isRoot: plan.isRoot, hasSkillTool: plan.hasSkillTool, hasAgentTool: plan.hasAgentTool)
      )
    ]
    appendInstructionSections(
      into: &sections, context: context,
      workspaceId: request.workspaceId, config: request.config)
    appendCatalogSections(into: &sections, plan: plan, runtime: context.runtime)
    if let role = plan.roleBodyDefinition {
      sections.append(makeRoleBodySection(role: role))
    }
    return HarnessSystemPromptPreview(
      kind: request.kind,
      role: plan.roleIdentity,
      repositoryTarget: context.repositoryTarget,
      sections: sections,
      sharedInstructions: context.sharedInstructions,
      roleUnavailableReason: plan.roleUnavailableReason,
      text: assemble(sections: sections)
    )
  }

  private static func appendInstructionSections(
    into sections: inout [HarnessPromptSection],
    context: ResolvedContext,
    workspaceId: UUID?,
    config: HarnessConfigSnapshot
  ) {
    if let global = normalizedInstruction(scope: .global, config: config) {
      sections.append(.init(kind: .globalInstruction, text: "## グローバル指示\n\n\(global)"))
    }
    for entry in context.sharedInstructions.entries {
      if let content = entry.includedContent {
        sections.append(
          .init(
            kind: .sharedInstruction(entry.file),
            text: "## チーム共有指示（\(entry.file.rawValue)）\n\n\(content)"))
      }
    }
    if let commonDir = context.repositoryTarget?.gitCommonDir,
      let repository = normalizedInstruction(scope: .repository(commonDir), config: config)
    {
      sections.append(.init(kind: .repositoryInstruction, text: "## リポジトリ共通指示\n\n\(repository)"))
    }
    if let workspaceId,
      let workspace = normalizedInstruction(scope: .workspace(workspaceId), config: config)
    {
      sections.append(
        .init(kind: .workspaceInstruction, text: "## workspace 固有指示\n\n\(workspace)"))
    }
  }

  private static func appendCatalogSections(
    into sections: inout [HarnessPromptSection],
    plan: SessionPlan,
    runtime: HarnessCatalogRuntimeView
  ) {
    if !plan.skills.isEmpty {
      let lines = plan.skills.map(formatSkillLine).joined(separator: "\n")
      sections.append(.init(kind: .skills, text: "## 使えるスキル\n\n\(lines)"))
    }
    if !plan.roles.isEmpty {
      let lines = plan.roles.map { formatRoleLine($0, runtime: runtime) }.joined(separator: "\n")
      sections.append(.init(kind: .roles, text: "## 起動できる役割\n\n\(lines)"))
    }
  }

  private static func makeRoleBodySection(role: HarnessRoleDefinition) -> HarnessPromptSection {
    let trimmedBody = HarnessInstructionText.normalizeForPrompt(role.prompt)
    let text =
      trimmedBody.isEmpty
      ? "# あなたの役割: \(role.name)"
      : "# あなたの役割: \(role.name)\n\n\(trimmedBody)"
    return HarnessPromptSection(kind: .roleBody(role.identity), text: text)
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
      guard let skill = runtime.skillsByName[ref.name], skill.source == ref.source else {
        return nil
      }
      return skill
    }
  }

  private static func resolveRuntimeRoles(
    for role: HarnessRuntimeRole, in runtime: HarnessCatalogRuntimeView
  ) -> [HarnessRuntimeRole] {
    role.resolvedRoles.compactMap { ref in
      guard let child = runtime.rolesByName[ref.name], child.source == ref.source else {
        return nil
      }
      return child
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

  private static func sanitizeDescription(_ raw: String) -> String {
    HarnessTextSanitizer.sanitizeTitle(raw, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }
}
