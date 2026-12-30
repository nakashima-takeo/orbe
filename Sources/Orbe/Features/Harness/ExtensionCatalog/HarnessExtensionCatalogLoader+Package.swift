import Foundation

extension HarnessExtensionCatalogLoader {
  struct PackageLoad {
    let package: HarnessExtensionPackage
    let hasUnsupportedHooks: Bool
  }

  private struct MCPSection {
    var servers: [HarnessExtensionMCPServer] = []
    var incomplete = false
    var diagnostics: [HarnessExtensionLayerDiagnostic] = []

    mutating func merge(
      _ parsed: HarnessMCPManifestParser.Section, from reader: Reader,
      plugin: String?, at path: String
    ) {
      for server in parsed.servers {
        servers.removeAll { $0.name.utf8.elementsEqual(server.name.utf8) }
        servers.append(server)
      }
      servers.sort { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
      incomplete = incomplete || parsed.incomplete
      diagnostics += parsed.diagnostics.map {
        layerDiagnostic(reader, plugin: plugin, section: .mcp, name: path, $0)
      }
    }
  }

  static func loadPackage(
    _ reader: Reader, plugin: String?, layout: HarnessPackageLayout,
    budget: inout Reader.LayerBudget
  ) -> PackageLoad {
    let mcp = loadMCPSection(reader, plugin: plugin, places: layout.mcpServers, budget: &budget)
    let hooks = loadHooksSection(reader, plugin: plugin, budget: &budget)
    let agents = loadDocuments(
      .agent, places: layout.agents, from: reader, plugin: plugin, budget: &budget)
    let skills = loadDocuments(
      .skill, places: layout.skills, from: reader, plugin: plugin, budget: &budget)
    let hookDiagnostics = hooks.diagnostics.map {
      layerDiagnostic(
        reader, plugin: plugin, section: .hooks, name: HarnessHooksManifestParser.fileName, $0)
    }
    let package = HarnessExtensionPackage(
      source: reader.source, plugin: plugin, resolvedRootPath: reader.rootPath,
      skills: skills.documents.map { skill($0, source: reader.source) },
      agents: agents.documents.map { agent($0, source: reader.source) },
      mcpServers: mcp.servers, hooks: hooks.handlers,
      skillsIncomplete: skills.incomplete, agentsIncomplete: agents.incomplete,
      mcpIncomplete: mcp.incomplete, hooksIncomplete: hooks.incomplete,
      diagnostics: mcp.diagnostics + hookDiagnostics + agents.diagnostics.items
        + skills.diagnostics.items)
    return PackageLoad(package: package, hasUnsupportedHooks: hooks.isUnsupportedFormat)
  }

  static func missingDeclaration(
    _ path: String, in manifest: String
  ) -> HarnessExtensionDiagnostic {
    let label = HarnessExtensionDiagnostic.safeLabel(path)
    return .warning(.notFound, "\(manifest) で指定した「\(label)」が見つかりません。")
  }

  static func unsupportedDeclaration(
    _ path: String, in manifest: String
  ) -> HarnessExtensionDiagnostic? {
    let isPattern = path.unicodeScalars.contains { "*?[{".unicodeScalars.contains($0) }
    let isURL = path.range(of: "://", options: .literal) != nil
    let isBundle = [".mcpb", ".dxt"].contains { path.lowercased().hasSuffix($0) }
    guard isPattern || isURL || isBundle else { return nil }
    let label = HarnessExtensionDiagnostic.safeLabel(path)
    return .warning(.unsupportedSyntax, "\(manifest) の「\(label)」は対応していない形式の指定です。")
  }

  private static func skill(
    _ document: LoadedDocument, source: HarnessExtensionSource
  ) -> HarnessExtensionSkill {
    HarnessExtensionSkill(
      name: document.name, source: source, directoryPath: document.directoryPath,
      relativePath: document.relativePath, description: document.description, body: document.body,
      validity: document.validity, diagnostics: document.diagnostics)
  }

  private static func agent(
    _ document: LoadedDocument, source: HarnessExtensionSource
  ) -> HarnessExtensionAgent {
    HarnessExtensionAgent(
      name: document.name, source: source, filePath: document.filePath,
      relativePath: document.relativePath, description: document.description,
      instructions: document.body.flatMap { $0.isEmpty ? nil : $0 },
      validity: document.validity, diagnostics: document.diagnostics)
  }

  private static func loadMCPSection(
    _ reader: Reader, plugin: String?, places: [HarnessPackageLayout.MCPPlace],
    budget: inout Reader.LayerBudget
  ) -> MCPSection {
    var section = MCPSection()
    var knownIDs: Set<HarnessPOSIXFileID> = []
    for place in places {
      let path: String
      let manifest: String?
      switch place {
      case .firstExisting(let names):
        guard let name = names.first(where: reader.hasOptionalChild) else { continue }
        (path, manifest) = (name, nil)
      case .declared(let declared, let declaring):
        (path, manifest) = (declared, declaring)
      case .inline(let servers, let file):
        let parsed = HarnessMCPManifestParser.parse(
          servers, context: .init(reader: reader, plugin: plugin, definitionPath: file),
          budget: &budget)
        section.merge(parsed, from: reader, plugin: plugin, at: file)
        continue
      }
      let parsed = loadMCPFile(
        path, declaredIn: manifest,
        context: .init(
          reader: reader, plugin: plugin,
          definitionPath: HarnessPackageLayout.relativeComponents(path)?.joined(separator: "/")
            ?? path), knownIDs: &knownIDs,
        budget: &budget)
      section.merge(parsed, from: reader, plugin: plugin, at: path)
    }
    return section
  }

  private static func loadMCPFile(
    _ path: String, declaredIn manifest: String?, context: HarnessMCPManifestParser.Context,
    knownIDs: inout Set<HarnessPOSIXFileID>, budget: inout Reader.LayerBudget
  ) -> HarnessMCPManifestParser.Section {
    let failed = { (diagnostic: HarnessExtensionDiagnostic) in
      HarnessMCPManifestParser.Section(incomplete: true, diagnostics: [diagnostic])
    }
    if let diagnostic = manifest.flatMap({ unsupportedDeclaration(path, in: $0) }) {
      return failed(diagnostic)
    }
    guard !budget.isExhausted else { return failed(.layerReadLimitExceeded()) }
    do {
      guard let file = try context.reader.readOptionalFile(path, budget: &budget) else {
        return manifest.map { failed(missingDeclaration(path, in: $0)) } ?? .init()
      }
      guard knownIDs.insert(file.id).inserted else { return .init() }
      return HarnessMCPManifestParser.parse(data: file.data, context: context, budget: &budget)
    } catch is HarnessFileConfinement.LayerBudgetExceeded {
      return failed(.layerReadLimitExceeded())
    } catch {
      return failed(.fromConfinement((error as? HarnessFileConfinement.Failure) ?? .unreadable))
    }
  }

  private static func loadHooksSection(
    _ reader: Reader, plugin: String?, budget: inout Reader.LayerBudget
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

  private static func layerDiagnostic(
    _ reader: Reader, plugin: String?, section: HarnessExtensionSection, name: String,
    _ diagnostic: HarnessExtensionDiagnostic
  ) -> HarnessExtensionLayerDiagnostic {
    HarnessExtensionLayerDiagnostic(
      source: reader.source, plugin: plugin, section: section, path: reader.locationPath(name),
      diagnostic: diagnostic)
  }
}
