import Foundation

extension HarnessExtensionCatalogLoader {
  struct PackageLoad {
    let package: HarnessExtensionPackage
    let hasUnsupportedHooks: Bool
  }

  private struct MCPLoad {
    let reader: Reader
    let plugin: String?
    var section: HarnessMCPManifestParser.Section
    private var knownIDs: Set<HarnessPOSIXFileID> = []

    init(reader: Reader, plugin: String?) {
      self.reader = reader
      self.plugin = plugin
      section = .init(reader: reader, plugin: plugin)
    }

    mutating func load(
      _ place: HarnessPackageLayout.MCPPlace, budget: inout Reader.LayerBudget
    ) {
      switch place {
      case .firstExisting(let names):
        guard let name = names.first(where: reader.hasOptionalChild) else { return }
        loadFile(name, declaredIn: nil, budget: &budget)
      case .declared(let path, let manifest):
        loadFile(path, declaredIn: manifest, budget: &budget)
      case .inline(let servers, let manifest):
        HarnessMCPManifestParser.parse(
          servers, context: context(manifest), budget: &budget, into: &section)
      }
    }

    private func context(_ path: String) -> HarnessMCPManifestParser.Context {
      let components = HarnessPackageLayout.relativeComponents(path)
      return .init(
        reader: reader, plugin: plugin, definitionPath: components?.joined(separator: "/") ?? path)
    }

    private mutating func loadFile(
      _ path: String, declaredIn manifest: String?, budget: inout Reader.LayerBudget
    ) {
      let context = context(path)
      if let diagnostic = manifest.flatMap({ unsupportedDeclaration(path, in: $0) }) {
        section.reportIncomplete(diagnostic, at: context.location)
        return
      }
      guard !budget.isExhausted else {
        section.reportIncomplete(.layerReadLimitExceeded(), at: context.location)
        return
      }
      do {
        guard let file = try reader.readOptionalFile(path, budget: &budget) else {
          if let manifest {
            section.reportIncomplete(missingDeclaration(path, in: manifest), at: context.location)
          }
          return
        }
        guard knownIDs.insert(file.id).inserted else { return }
        HarnessMCPManifestParser.parse(
          data: file.data, context: context, budget: &budget, into: &section)
      } catch is HarnessFileConfinement.LayerBudgetExceeded {
        section.reportIncomplete(.layerReadLimitExceeded(), at: context.location)
      } catch {
        let failure = (error as? HarnessFileConfinement.Failure) ?? .unreadable
        section.reportIncomplete(.fromConfinement(failure), at: context.location)
      }
    }
  }

  static func loadPackage(
    _ reader: Reader, plugin: String?, layout: HarnessPackageLayout,
    budget: inout Reader.LayerBudget
  ) -> PackageLoad {
    var mcp = MCPLoad(reader: reader, plugin: plugin)
    for place in layout.mcpServers { mcp.load(place, budget: &budget) }
    let hooks = loadHooksSection(
      .init(
        reader: reader, plugin: plugin, mayHoldOtherToolFormat: layout.mayHoldOtherToolHooks),
      budget: &budget)
    let agents = loadDocuments(
      .agent, places: layout.agents, from: reader, plugin: plugin, budget: &budget)
    let skills = loadDocuments(
      .skill, places: layout.skills, from: reader, plugin: plugin, budget: &budget)
    let hooksPath = reader.childPath(HarnessHooksManifestParser.fileName)
    let hookDiagnostics = hooks.diagnostics.map {
      HarnessExtensionLayerDiagnostic(
        source: reader.source, plugin: plugin, section: .hooks, path: hooksPath, diagnostic: $0)
    }
    let package = HarnessExtensionPackage(
      source: reader.source, plugin: plugin, resolvedRootPath: reader.rootPath,
      skills: skills.documents.map { skill($0, source: reader.source) },
      agents: agents.documents.map { agent($0, source: reader.source) },
      mcpServers: mcp.section.servers, hooks: hooks.handlers,
      skillsIncomplete: skills.incomplete, agentsIncomplete: agents.incomplete,
      mcpIncomplete: mcp.section.incomplete, hooksIncomplete: hooks.incomplete,
      diagnostics: mcp.section.diagnostics.items + hookDiagnostics + agents.diagnostics.items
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

  private static func loadHooksSection(
    _ context: HarnessHooksManifestParser.Context, budget: inout Reader.LayerBudget
  ) -> HarnessHooksManifestParser.Section {
    guard context.reader.hasOptionalChild(HarnessHooksManifestParser.fileName) else {
      return .init()
    }
    guard !budget.isExhausted else {
      return .init(incomplete: true, diagnostics: [.layerReadLimitExceeded()])
    }
    do {
      guard
        let file = try context.reader.readOptionalFile(
          HarnessHooksManifestParser.fileName, budget: &budget)
      else { return .init() }
      return HarnessHooksManifestParser.parse(
        data: file.data, context: context, budget: &budget)
    } catch is HarnessFileConfinement.LayerBudgetExceeded {
      return .init(incomplete: true, diagnostics: [.layerReadLimitExceeded()])
    } catch {
      let failure = (error as? HarnessFileConfinement.Failure) ?? .unreadable
      return .init(incomplete: true, diagnostics: [.fromConfinement(failure)])
    }
  }
}
