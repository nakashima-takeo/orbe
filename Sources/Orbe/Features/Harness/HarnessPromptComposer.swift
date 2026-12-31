import Foundation

enum HarnessPromptPreviewTarget: Equatable, Sendable {
  case root
  case agent(HarnessAgentIdentity)
}

enum HarnessPromptSectionKind: Equatable, Hashable, Sendable {
  case baseTemplate
  case globalInstruction
  case sharedInstruction(HarnessSharedInstructionFile)
  case repositoryInstruction
  case workspaceInstruction
  case skills
  case agents
  case modelPriorityNotes
  case agentBody(HarnessAgentIdentity)

  var isInstructionLayer: Bool {
    switch self {
    case .globalInstruction, .sharedInstruction, .repositoryInstruction, .workspaceInstruction:
      true
    case .baseTemplate, .skills, .agents, .modelPriorityNotes, .agentBody:
      false
    }
  }

  var isCatalogLayer: Bool {
    switch self {
    case .skills, .agents:
      true
    case .baseTemplate, .globalInstruction, .sharedInstruction, .repositoryInstruction,
      .workspaceInstruction, .modelPriorityNotes, .agentBody:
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
  let agent: HarnessAgentIdentity?
  let repositoryTarget: HarnessRepositoryTarget?
  let sections: [HarnessPromptSection]
  let sharedInstructions: HarnessCLISharedInstructionsSnapshot
  let skillCount: Int
  let agentCount: Int
  let modelPriorityNoteCount: Int
  let agentUnavailableReason: String?
  let text: String
}

enum HarnessPromptComposer {
  private struct ResolvedContext {
    let repositoryTarget: HarnessRepositoryTarget?
    let runtime: HarnessExtensionRuntimeView
    let sharedInstructions: HarnessCLISharedInstructionsSnapshot
  }

  private struct SessionPlan {
    let mode: HarnessPromptTemplate.AgentMode
    let hasAgentTool: Bool
    let agentIdentity: HarnessAgentIdentity?
    let agentBodyDefinition: HarnessAgentDefinition?
    let skills: [HarnessExtensionRuntimeSkill]
    let agents: [HarnessExtensionRuntimeAgent]
    let agentUnavailableReason: String?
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
        kind: kind, session: .root(agent: nil), workspaceId: workspaceId, preloaded: catalog,
        config: config)
    case .agent(let identity):
      switch catalog.runtime.resolveAgentForResume(identity) {
      case .available(let active):
        let definition = HarnessAgentDefinition(
          identity: active.identity, plugin: active.plugin, instructions: active.instructions)
        return composeForRuntime(
          kind: kind, session: .child(agent: definition, canSpawnAgent: true),
          workspaceId: workspaceId, preloaded: catalog, config: config)
      case .unavailable(let reason):
        let context = makeResolvedContext(
          kind: kind, target: catalog.repositoryTarget, runtime: catalog.runtime, config: config)
        let plan = SessionPlan(
          mode: .unavailableAgent, hasAgentTool: false, agentIdentity: identity,
          agentBodyDefinition: nil, skills: [], agents: [], agentUnavailableReason: reason)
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
        blocks.append("# 利用可能なスキルとエージェント")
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

  private static func makeRuntimePlan(
    session: HarnessPromptSessionContext, runtime: HarnessExtensionRuntimeView
  ) -> SessionPlan {
    let mode: HarnessPromptTemplate.AgentMode
    let canSpawn: Bool
    switch session {
    case .root:
      (mode, canSpawn) = (.root, true)
    case .child(let agent, let canSpawnAgent):
      (mode, canSpawn) = (agent == nil ? .agentlessChild : .agentChild, canSpawnAgent)
    }
    return SessionPlan(
      mode: mode, hasAgentTool: canSpawn, agentIdentity: session.agentDefinition?.identity,
      agentBodyDefinition: session.agentDefinition, skills: runtime.skills,
      agents: canSpawn ? runtime.agents : [], agentUnavailableReason: nil)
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
    let priorityNotes = makeModelPriorityNotesSection(plan: plan, config: config)
    if let priorityNotes { sections.append(priorityNotes.section) }
    let agentBody = plan.agentBodyDefinition.flatMap {
      makeAgentBodySection(agent: $0, mcpNames: context.runtime.mcpConnectionNames)
    }
    if let agentBody { sections.append(agentBody) }
    return HarnessSystemPromptPreview(
      kind: kind, agent: plan.agentIdentity, repositoryTarget: context.repositoryTarget,
      sections: sections, sharedInstructions: context.sharedInstructions,
      skillCount: plan.skills.count, agentCount: plan.agents.count,
      modelPriorityNoteCount: priorityNotes?.noteCount ?? 0,
      agentUnavailableReason: plan.agentUnavailableReason, text: assemble(sections: sections))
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
    if !plan.agents.isEmpty {
      let lines = plan.agents.map(formatAgentLine).joined(separator: "\n")
      sections.append(.init(kind: .agents, text: "## 起動できるエージェント\n\n\(lines)", body: lines))
    }
  }

  private static func makeModelPriorityNotesSection(
    plan: SessionPlan, config: HarnessConfigSnapshot
  ) -> (section: HarnessPromptSection, noteCount: Int)? {
    guard plan.hasAgentTool else { return nil }
    let entries = config.globalFallbackPriority.map { candidate in
      let note = HarnessTextSanitizer.sanitizeOptionalTitle(
        candidate.note, limit: HarnessFallbackCandidate.maxNoteScalars)
      return (candidate: candidate, note: note)
    }
    let noteCount = entries.count { $0.note != nil }
    guard noteCount > 0 else { return nil }
    let lines = entries.enumerated().map { index, entry in
      let cli = markdownCodeSpan(entry.candidate.kind.rawValue)
      let line = "\(index + 1). cli: \(cli), model: \(markdownCodeSpan(entry.candidate.model))"
      return entry.note.map { "\(line) — \($0)" } ?? line
    }
    let body = """
      `Agent` で子エージェントを新規起動する際のモデル優先順と用途メモです。\
      以下の `cli` と `model` の組はそのまま指定できます。`ListModels` による事前確認は不要です。\
      `effort` を加える場合は、`ListModels` でそのモデルの選べる値を確認してください。\
      利用枠の不足やアダプタの未導入で起動できない場合は、Orbe が優先順に従って起動先を自動で切り替えます。\
      一覧にないモデルを指定する場合や利用枠を確認する場合は、`ListModels` を使用してください。

      \(lines.joined(separator: "\n"))
      """
    let section = HarnessPromptSection(
      kind: .modelPriorityNotes, text: "# 子エージェントのモデル使い分け（優先順）\n\n\(body)", body: body)
    return (section, noteCount)
  }

  private static func markdownCodeSpan(_ value: String) -> String {
    let scalars = value.unicodeScalars
    let longestRun = scalars.split { $0 != "`" }.map(\.count).max() ?? 0
    let fence = String(repeating: "`", count: longestRun + 1)
    let edges = [scalars.first, scalars.last]
    let losesEdgeSpaces = edges.allSatisfy { $0 == " " } && scalars.contains { $0 != " " }
    let padding = edges.contains("`") || losesEdgeSpaces ? " " : ""
    return fence + padding + value + padding + fence
  }

  private static func makeAgentBodySection(
    agent: HarnessAgentDefinition, mcpNames: HarnessMCPConnectionNames
  ) -> HarnessPromptSection? {
    guard let instructions = agent.instructions else { return nil }
    let trimmedBody = HarnessInstructionText.normalizeForPrompt(instructions)
    guard !trimmedBody.isEmpty else { return nil }
    let notes = HarnessMessages.pluginNotes(for: trimmedBody, plugin: agent.plugin)
    let body = (notes.isEmpty ? [] : [notes.joined(separator: "\n")]) + [trimmedBody]
    let content = HarnessMessages.explainingMCPServers(
      of: agent.plugin, connectedAs: mcpNames, before: body.joined(separator: "\n\n"))
    return HarnessPromptSection(
      kind: .agentBody(agent.identity), text: "# エージェントの指示: \(agent.name)\n\n\(content)",
      body: content)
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

  private static func formatAgentLine(_ agent: HarnessExtensionRuntimeAgent) -> String {
    formatLine(name: agent.name.rawValue, description: agent.description)
  }

  private static func formatLine(name: String, description raw: String) -> String {
    let description = sanitizeDescription(raw)
    return description.isEmpty ? "- \(name)" : "- \(name): \(description)"
  }

  static func sanitizeDescription(_ raw: String) -> String {
    HarnessTextSanitizer.sanitizeTitle(raw, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }
}
