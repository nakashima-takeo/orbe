import Foundation

enum HarnessMCPManifestParser {
  struct Section {
    private var serversByName: [[UInt8]: HarnessExtensionMCPServer] = [:]
    private var hitLimit = false
    private(set) var incomplete = false
    private(set) var diagnostics: HarnessExtensionLayerDiagnosticList

    init(reader: HarnessExtensionPackageReader, plugin: String?) {
      diagnostics = .init(
        source: reader.source, plugin: plugin, section: .mcp, rootPath: reader.rootPath)
    }

    var servers: [HarnessExtensionMCPServer] {
      serversByName.sorted { $0.key.lexicographicallyPrecedes($1.key) }.map(\.value)
    }

    func hasRoom(for name: String) -> Bool {
      serversByName.count < maxServers || serversByName[Array(name.utf8)] != nil
    }

    mutating func store(_ server: HarnessExtensionMCPServer) {
      serversByName[Array(server.name.utf8)] = server
    }

    mutating func reportLimit(at path: String) {
      guard !hitLimit else { return }
      hitLimit = true
      reportIncomplete(
        .error(
          .entryLimitExceeded, "MCP サーバー数が上限（512 件）を超えたため、先頭 512 件だけを読み込みました。"),
        at: path)
    }

    mutating func reportIncomplete(_ diagnostic: HarnessExtensionDiagnostic, at path: String) {
      incomplete = true
      report(diagnostic, at: path)
    }

    mutating func report(_ diagnostic: HarnessExtensionDiagnostic, at path: String) {
      diagnostics.append(diagnostic, at: path)
    }
  }

  struct Context {
    let reader: HarnessExtensionPackageReader
    let plugin: String?
    let definitionPath: String

    var location: String { reader.locationPath(definitionPath) }
  }

  static let maxServers = 512

  private enum ServerOutcome {
    case parsed(HarnessExtensionMCPServer)
    case truncated
  }

  private enum TransportOutcome {
    case resolved(HarnessExtensionMCPTransport)
    case invalid([HarnessExtensionDiagnostic])
    case truncated
  }

  static func parse(
    data: Data, context: Context, budget: inout HarnessExtensionPackageReader.LayerBudget,
    into section: inout Section
  ) {
    let fileName = HarnessExtensionDiagnostic.safeLabel(context.definitionPath)
    switch HarnessExtensionJSONDocument.parseObject(data, fileName: fileName) {
    case .failure(let diagnostic):
      section.reportIncomplete(diagnostic, at: context.location)
    case .success(let object):
      parse(object, context: context, budget: &budget, into: &section)
    }
  }

  static func parse(
    _ object: [String: HarnessJSONValue], context: Context,
    budget: inout HarnessExtensionPackageReader.LayerBudget, into section: inout Section
  ) {
    guard let wrapped = object["mcpServers"] else {
      parseServers(
        object.filter { $0.key != "$schema" }, context: context, budget: &budget, into: &section)
      return
    }
    for key in HarnessExtensionJSONDocument.sortedKeys(object)
    where key != "mcpServers" && key != "$schema" {
      let label = HarnessExtensionDiagnostic.safeLabel(key)
      section.report(
        .warning(.unknownKey(key), "未定義のキー「\(label)」を無視しました。"), at: context.location)
    }
    guard let servers = wrapped.objectValue else {
      section.reportIncomplete(
        .error(.typeMismatch(key: "mcpServers"), "キー「mcpServers」はオブジェクトである必要があります。"),
        at: context.location)
      return
    }
    parseServers(servers, context: context, budget: &budget, into: &section)
  }

  private static func parseServers(
    _ servers: [String: HarnessJSONValue], context: Context,
    budget: inout HarnessExtensionPackageReader.LayerBudget, into section: inout Section
  ) {
    for key in HarnessExtensionJSONDocument.sortedKeys(servers) {
      guard let value = servers[key] else { continue }
      guard section.hasRoom(for: key) else {
        section.reportLimit(at: context.location)
        continue
      }
      switch parseServer(name: key, value: value, context: context, budget: &budget) {
      case .parsed(let server):
        section.store(server)
      case .truncated:
        section.reportIncomplete(.layerReadLimitExceeded(), at: context.location)
        return
      }
    }
  }

  private static func parseServer(
    name: String, value: HarnessJSONValue, context: Context,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> ServerOutcome {
    let invalid = { (diagnostics: [HarnessExtensionDiagnostic]) in
      server(name: name, context: context, validity: .invalid, diagnostics: diagnostics)
    }
    let nameDiagnostic = nameDiagnostic(name)
    guard let object = value.objectValue else {
      let label = HarnessExtensionDiagnostic.safeLabel(name)
      return invalid([
        nameDiagnostic
          ?? .error(.typeMismatch(key: name), "MCP サーバー「\(label)」の定義はオブジェクトである必要があります。")
      ])
    }
    switch HarnessMCPServerReview.review(object) {
    case .skipped(let reasons):
      return server(name: name, context: context, validity: .skipped, diagnostics: reasons)
    case .invalid(let diagnostics):
      return invalid(nameDiagnostic.map { [$0] } ?? diagnostics)
    case .launchable(let kind, let notes):
      if let nameDiagnostic { return invalid([nameDiagnostic]) }
      switch resolveTransport(kind, object, context: context, budget: &budget) {
      case .resolved(let transport):
        return server(
          name: name, context: context, validity: .valid, transport: transport,
          diagnostics: notes)
      case .invalid(let diagnostics):
        return invalid(diagnostics)
      case .truncated:
        return .truncated
      }
    }
  }

  private static func resolveTransport(
    _ kind: HarnessMCPServerReview.Transport, _ object: [String: HarnessJSONValue],
    context: Context, budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> TransportOutcome {
    switch kind {
    case .http:
      switch HarnessMCPServerFields.http(object) {
      case .invalid(let diagnostics): return .invalid(diagnostics)
      case .valid(let transport): return .resolved(transport)
      }
    case .stdio:
      let fields: HarnessMCPServerFields.Stdio
      switch HarnessMCPServerFields.stdio(object, pluginRoot: context.reader.rootPath) {
      case .invalid(let diagnostics): return .invalid(diagnostics)
      case .valid(let parsed): fields = parsed
      }
      switch HarnessExtensionCommandResolver.resolve(
        fields.command, malformed: .invalidMCPCommand,
        rootVariables: HarnessPluginRootVariable.allCases, reader: context.reader,
        budget: &budget)
      {
      case .resolved(let command):
        return .resolved(.stdio(command: command, args: fields.args, env: fields.env))
      case .invalid(let diagnostic): return .invalid([diagnostic])
      case .truncated: return .truncated
      }
    }
  }

  private static func server(
    name: String, context: Context, validity: HarnessExtensionValidity,
    transport: HarnessExtensionMCPTransport? = nil, diagnostics: [HarnessExtensionDiagnostic]
  ) -> ServerOutcome {
    .parsed(
      HarnessExtensionMCPServer(
        name: name, source: context.reader.source, plugin: context.plugin,
        pluginRootPath: context.reader.rootPath, transport: transport, validity: validity,
        diagnostics: diagnostics.map { located($0, in: context.definitionPath) }))
  }

  private static func located(
    _ diagnostic: HarnessExtensionDiagnostic, in path: String
  ) -> HarnessExtensionDiagnostic {
    let label = HarnessExtensionDiagnostic.safeLabel(path)
    return HarnessExtensionDiagnostic(
      severity: diagnostic.severity, code: diagnostic.code,
      message: "\(label): \(diagnostic.message)", line: diagnostic.line)
  }

  private static func nameDiagnostic(_ name: String) -> HarnessExtensionDiagnostic? {
    let label = HarnessExtensionDiagnostic.safeLabel(name)
    guard HarnessIdentifier.isValidMCPServerName(name) else {
      return .error(.invalidMCPServerName(name), "MCP サーバー名「\(label)」が規約に違反しています。")
    }
    guard !HarnessIdentifier.isReservedMCPServerName(name) else {
      return .error(.reservedMCPServerName(name), "MCP サーバー名「\(label)」は予約されているため使用できません。")
    }
    return nil
  }
}
