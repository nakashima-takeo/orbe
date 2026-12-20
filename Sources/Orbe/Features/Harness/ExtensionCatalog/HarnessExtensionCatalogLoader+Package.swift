import Foundation

extension HarnessExtensionCatalogLoader {
  private struct SkillsSection {
    var skills: [HarnessExtensionSkill] = []
    var incomplete = false
    var diagnostics: [HarnessExtensionLayerDiagnostic] = []
  }

  private enum SkillRead {
    case loaded(HarnessExtensionSkill)
    case truncated
  }

  /// 単発とプラグインに共通のパッケージ読込（`roles.json` → `mcp.json` → `hooks.json` → `skills/`）。
  static func loadPackage(
    _ reader: HarnessExtensionPackageReader, plugin: String?,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> HarnessExtensionPackage {
    let roles = loadRolesSection(reader, plugin: plugin, budget: &budget)
    let mcp = loadMCPSection(reader, plugin: plugin, budget: &budget)
    let hooks = loadHooksSection(reader, plugin: plugin, budget: &budget)
    let skills = loadSkillsSection(reader, plugin: plugin, budget: &budget)
    let diagnostics =
      roles.diagnostics.map {
        layerDiagnostic(
          reader, plugin: plugin, section: .roles, name: HarnessRolesManifestParser.fileName, $0)
      }
      + mcp.diagnostics.map {
        layerDiagnostic(
          reader, plugin: plugin, section: .mcp, name: HarnessMCPManifestParser.fileName, $0)
      }
      + hooks.diagnostics.map {
        layerDiagnostic(
          reader, plugin: plugin, section: .hooks, name: HarnessHooksManifestParser.fileName, $0)
      }
    return HarnessExtensionPackage(
      source: reader.source, plugin: plugin, resolvedRootPath: reader.rootPath,
      skills: skills.skills, roles: roles.roles, mcpServers: mcp.servers, hooks: hooks.handlers,
      skillsIncomplete: skills.incomplete, rolesIncomplete: roles.incomplete,
      mcpIncomplete: mcp.incomplete, hooksIncomplete: hooks.incomplete,
      diagnostics: diagnostics + skills.diagnostics)
  }

  /// 予算が尽きた時点の候補以降は本文を読まず不正プラグインとして計上し、同名ユーザー層プラグインへの暗黙の切替を防ぐ。
  static func loadPlugins(
    _ candidates: [HarnessExtensionPackageReader.Candidate],
    from pluginsReader: HarnessExtensionPackageReader,
    into load: inout PluginsLoad,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) {
    var truncated = false
    for candidate in candidates {
      let loaded = loadPlugin(candidate, from: pluginsReader, budget: &budget)
      truncated = truncated || loaded.truncated
      if let plugin = loaded.plugin {
        load.plugins.append(plugin)
      }
    }
    guard truncated else { return }
    load.isListIncomplete = true
    load.diagnostics.append(
      HarnessExtensionLayerDiagnostic(
        source: pluginsReader.source, plugin: nil, section: .plugins, path: pluginsReader.rootPath,
        diagnostic: .layerReadLimitExceeded()))
  }

  private static func loadPlugin(
    _ candidate: HarnessExtensionPackageReader.Candidate,
    from pluginsReader: HarnessExtensionPackageReader,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> (plugin: HarnessExtensionPlugin?, truncated: Bool) {
    let name = candidate.name
    let invalid = { (diagnostic: HarnessExtensionDiagnostic) in
      invalidPlugin(
        name, source: pluginsReader.source, path: pluginsReader.childPath(name), [diagnostic])
    }
    if let failure = candidate.prefailure {
      return (invalid(.fromConfinement(failure)), false)
    }
    guard HarnessIdentifier.isValidPluginName(name) else {
      let label = HarnessExtensionDiagnostic.safeLabel(name)
      return (invalid(.error(.invalidPluginName(name), "プラグイン名「\(label)」が規約に違反しています。")), false)
    }
    guard !budget.isExhausted else { return (invalid(.layerReadLimitExceeded()), true) }
    switch pluginsReader.withSubdirectory(name, { loadPluginBody($0, name: name, budget: &budget) })
    {
    case .opened(let loaded):
      return loaded
    case .absent:
      return (nil, false)
    case .failed(let failure):
      return (invalid(.fromConfinement(failure)), false)
    }
  }

  /// `plugin.json` が壊れたプラグインは配下（`roles.json`・`mcp.json`・`hooks.json`・`skills/`）を読まない。
  private static func loadPluginBody(
    _ reader: HarnessExtensionPackageReader, name: String,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> (plugin: HarnessExtensionPlugin?, truncated: Bool) {
    var manifest: HarnessPluginManifest?
    var diagnostics: [HarnessExtensionDiagnostic] = []
    do {
      if let file = try reader.readOptionalFile(
        HarnessPluginManifestParser.fileName, budget: &budget)
      {
        let outcome = HarnessPluginManifestParser.parse(data: file.data, directoryName: name)
        diagnostics = outcome.diagnostics
        guard let parsed = outcome.manifest else {
          return (
            invalidPlugin(name, source: reader.source, path: reader.rootPath, diagnostics), false
          )
        }
        manifest = parsed
      }
    } catch is HarnessFileConfinement.LayerBudgetExceeded {
      return (
        invalidPlugin(
          name, source: reader.source, path: reader.rootPath, [.layerReadLimitExceeded()]),
        true
      )
    } catch {
      let diagnostic = HarnessExtensionDiagnostic.fromConfinement(
        (error as? HarnessFileConfinement.Failure) ?? .unreadable)
      return (
        invalidPlugin(name, source: reader.source, path: reader.rootPath, [diagnostic]), false
      )
    }
    let package = loadPackage(reader, plugin: name, budget: &budget)
    let plugin = HarnessExtensionPlugin(
      name: name, source: reader.source, resolvedRootPath: reader.rootPath, manifest: manifest,
      validity: .valid, diagnostics: diagnostics, package: package)
    return (plugin, false)
  }

  private static func invalidPlugin(
    _ name: String, source: HarnessRoleSource, path: String,
    _ diagnostics: [HarnessExtensionDiagnostic]
  ) -> HarnessExtensionPlugin {
    HarnessExtensionPlugin(
      name: name, source: source, resolvedRootPath: path, manifest: nil, validity: .invalid,
      diagnostics: diagnostics, package: nil)
  }

  private static func loadRolesSection(
    _ reader: HarnessExtensionPackageReader, plugin: String?,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> HarnessRolesManifestParser.Section {
    guard !budget.isExhausted else {
      return .init(incomplete: true, diagnostics: [.layerReadLimitExceeded()])
    }
    do {
      guard
        let file = try reader.readOptionalFile(
          HarnessRolesManifestParser.fileName, budget: &budget)
      else { return .init() }
      return HarnessRolesManifestParser.parse(
        data: file.data, context: .init(reader: reader, plugin: plugin), budget: &budget)
    } catch is HarnessFileConfinement.LayerBudgetExceeded {
      return .init(incomplete: true, diagnostics: [.layerReadLimitExceeded()])
    } catch {
      let failure = (error as? HarnessFileConfinement.Failure) ?? .unreadable
      return .init(incomplete: true, diagnostics: [.fromConfinement(failure)])
    }
  }

  /// `mcp.json` が無いパッケージは予算を消費せず、尽きた予算の診断も出さない。
  private static func loadMCPSection(
    _ reader: HarnessExtensionPackageReader, plugin: String?,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> HarnessMCPManifestParser.Section {
    guard reader.hasOptionalChild(HarnessMCPManifestParser.fileName) else { return .init() }
    guard !budget.isExhausted else {
      return .init(incomplete: true, diagnostics: [.layerReadLimitExceeded()])
    }
    do {
      guard
        let file = try reader.readOptionalFile(HarnessMCPManifestParser.fileName, budget: &budget)
      else { return .init() }
      return HarnessMCPManifestParser.parse(
        data: file.data, context: .init(reader: reader, plugin: plugin), budget: &budget)
    } catch is HarnessFileConfinement.LayerBudgetExceeded {
      return .init(incomplete: true, diagnostics: [.layerReadLimitExceeded()])
    } catch {
      let failure = (error as? HarnessFileConfinement.Failure) ?? .unreadable
      return .init(incomplete: true, diagnostics: [.fromConfinement(failure)])
    }
  }

  /// `hooks.json` が無いパッケージは予算を消費せず、尽きた予算の診断も出さない。
  private static func loadHooksSection(
    _ reader: HarnessExtensionPackageReader, plugin: String?,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> HarnessHooksManifestParser.Section {
    guard reader.hasOptionalChild(HarnessHooksManifestParser.fileName) else { return .init() }
    guard !budget.isExhausted else {
      return .init(incomplete: true, diagnostics: [.layerReadLimitExceeded()])
    }
    do {
      guard
        let file = try reader.readOptionalFile(
          HarnessHooksManifestParser.fileName, budget: &budget)
      else { return .init() }
      return HarnessHooksManifestParser.parse(
        data: file.data, context: .init(reader: reader, plugin: plugin), budget: &budget)
    } catch is HarnessFileConfinement.LayerBudgetExceeded {
      return .init(incomplete: true, diagnostics: [.layerReadLimitExceeded()])
    } catch {
      let failure = (error as? HarnessFileConfinement.Failure) ?? .unreadable
      return .init(incomplete: true, diagnostics: [.fromConfinement(failure)])
    }
  }

  private static func loadSkillsSection(
    _ reader: HarnessExtensionPackageReader, plugin: String?,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> SkillsSection {
    var section = SkillsSection()
    let diagnostic = { (diagnostic: HarnessExtensionDiagnostic) in
      layerDiagnostic(reader, plugin: plugin, section: .skills, name: "skills", diagnostic)
    }
    let outcome = reader.withSubdirectory("skills") { skillsReader in
      let scan = skillsReader.scanContainer(plugin == nil ? .standaloneSkills : .pluginSkills)
      section.incomplete = scan.incomplete
      section.diagnostics += scan.diagnostics.map(diagnostic)
      for candidate in scan.candidates {
        switch loadSkill(candidate, from: skillsReader, plugin: plugin, budget: &budget) {
        case .loaded(let skill):
          section.skills.append(skill)
        case .truncated:
          section.incomplete = true
          section.diagnostics.append(diagnostic(.layerReadLimitExceeded()))
          return
        }
      }
    }
    if case .failed(let failure) = outcome {
      section.incomplete = true
      section.diagnostics.append(diagnostic(.fromConfinement(failure)))
    }
    return section
  }

  private static func loadSkill(
    _ candidate: HarnessExtensionPackageReader.Candidate,
    from skillsReader: HarnessExtensionPackageReader,
    plugin: String?,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> SkillRead {
    let name = HarnessIdentifier.QualifiedName(plugin: plugin, localName: candidate.name)
    let invalid = { (path: String, diagnostics: [HarnessExtensionDiagnostic]) in
      SkillRead.loaded(
        HarnessExtensionSkill(
          name: name, source: skillsReader.source, directoryPath: path, description: nil,
          body: nil, validity: .invalid, diagnostics: diagnostics))
    }
    let path = skillsReader.childPath(candidate.name)
    if let failure = candidate.prefailure {
      return invalid(path, [.fromConfinement(failure)])
    }
    if let diagnostic = skillNameDiagnostic(candidate.name, isPluginScoped: plugin != nil) {
      return invalid(path, [diagnostic])
    }
    guard !budget.isExhausted else { return .truncated }
    let outcome = skillsReader.withSubdirectory(candidate.name) { skillReader -> SkillRead in
      do {
        guard let file = try skillReader.readOptionalFile("SKILL.md", budget: &budget) else {
          return invalid(skillReader.rootPath, [.error(.missingSkillFile, "SKILL.md が見つかりません。")])
        }
        let parsed = HarnessSkillDocumentParser.parse(
          data: file.data, expectedLocalName: candidate.name, isPluginScoped: plugin != nil)
        return .loaded(
          HarnessExtensionSkill(
            name: name, source: skillsReader.source, directoryPath: skillReader.rootPath,
            description: parsed.description, body: parsed.body,
            validity: parsed.body == nil ? .invalid : .valid, diagnostics: parsed.diagnostics))
      } catch is HarnessFileConfinement.LayerBudgetExceeded {
        return .truncated
      } catch {
        let failure = (error as? HarnessFileConfinement.Failure) ?? .unreadable
        return invalid(skillReader.rootPath, [.fromConfinement(failure)])
      }
    }
    switch outcome {
    case .opened(let read):
      return read
    case .absent:
      return invalid(path, [.fromConfinement(.notFound)])
    case .failed(let failure):
      return invalid(path, [.fromConfinement(failure)])
    }
  }

  private static func skillNameDiagnostic(
    _ name: String, isPluginScoped: Bool
  ) -> HarnessExtensionDiagnostic? {
    let label = HarnessExtensionDiagnostic.safeLabel(name)
    if !isPluginScoped, HarnessIdentifier.isReservedStandaloneSkillName(name) {
      return .error(.reservedSkillName(name), "スキル名「\(label)」は予約されているため使用できません。")
    }
    guard HarnessIdentifier.isValidSegment(name) else {
      return .error(.invalidSkillName(name), "スキル名「\(label)」が規約に違反しています。")
    }
    return nil
  }

  private static func layerDiagnostic(
    _ reader: HarnessExtensionPackageReader, plugin: String?, section: HarnessExtensionSection,
    name: String, _ diagnostic: HarnessExtensionDiagnostic
  ) -> HarnessExtensionLayerDiagnostic {
    HarnessExtensionLayerDiagnostic(
      source: reader.source, plugin: plugin, section: section, path: reader.childPath(name),
      diagnostic: diagnostic)
  }
}
