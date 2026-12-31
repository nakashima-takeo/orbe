import Foundation

struct HarnessExtensionText: Equatable {
  let text: String
  let containsHiddenCharacters: Bool
  let truncated: Bool
}

struct HarnessExtensionPreviewSection<Item: Equatable>: Equatable {
  var items: [Item] = []
  var omitted = 0
  var displayCount: Int?

  var count: Int { items.count + omitted }
  var isEmpty: Bool { count == 0 }
}

struct HarnessExtensionDiagnosticItem: Equatable {
  let severity: HarnessDiagnosticSeverity
  let message: HarnessExtensionText
  let location: HarnessExtensionText?
  let line: Int?
}

struct HarnessExtensionBadge: Equatable {
  let text: String
  let tone: HarnessExtensionPill.Tone
}

struct HarnessExtensionPair: Equatable {
  let key: HarnessExtensionText
  let value: HarnessExtensionText
}

struct HarnessExtensionMCPItem: Equatable {
  let name: HarnessExtensionText
  let transport: String?
  let target: HarnessExtensionText?
  let pairs: HarnessExtensionPreviewSection<HarnessExtensionPair>
  let pairsAreHeaders: Bool
  let validity: HarnessExtensionValidity
  let connectedName: HarnessExtensionText?
  let diagnostics: HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem>
  var badges: [HarnessExtensionBadge] = []
  var isInactive = false
}

struct HarnessExtensionHookItem: Equatable {
  let event: String
  let target: HarnessExtensionText?
  let isInvalid: Bool
  let diagnostics: HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem>
  var badges: [HarnessExtensionBadge] = []
  var isInactive = false
}

struct HarnessExtensionDocumentItem: Equatable {
  let name: HarnessExtensionText
  let location: HarnessExtensionText?
  let description: HarnessExtensionText?
  let body: HarnessExtensionText?
  let rawBody: String?
  let isInvalid: Bool
  let diagnostics: HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem>
  var badges: [HarnessExtensionBadge] = []
  var isInactive = false
}

struct HarnessExtensionPackageItems: Equatable {
  var skills = HarnessExtensionPreviewSection<HarnessExtensionDocumentItem>()
  var agents = HarnessExtensionPreviewSection<HarnessExtensionDocumentItem>()
  var mcpServers = HarnessExtensionPreviewSection<HarnessExtensionMCPItem>()
  var hooks = HarnessExtensionPreviewSection<HarnessExtensionHookItem>()
  var diagnostics = HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem>()
  var incomplete = false
  var hooksNote: String?

  var isEmpty: Bool {
    skills.isEmpty && agents.isEmpty && mcpServers.isEmpty && hooks.isEmpty
  }
}

struct HarnessExtensionMetaField: Equatable {
  let labelKey: L10nKey
  let value: HarnessExtensionText
}

struct HarnessExtensionPreviewBuilder {
  static let identifierScalars = 512
  static let commandScalars = 4_096
  static let descriptionScalars = 1_024
  static let bodyScalars = HarnessTextSanitizer.defaultUntrustedDisplayScalars
  static let maxItemsPerSection = 50
  static let maxPairsPerItem = 20
  static let maxTotalRenderedLines = 400

  enum Kind {
    case identifier
    case command
    case description
    case body

    var mode: HarnessTextSanitizer.UntrustedDisplayMode {
      switch self {
      case .identifier, .command: .singleLineCommand
      case .description, .body: .multilineDocument
      }
    }

    var limit: Int {
      switch self {
      case .identifier: HarnessExtensionPreviewBuilder.identifierScalars
      case .command: HarnessExtensionPreviewBuilder.commandScalars
      case .description: HarnessExtensionPreviewBuilder.descriptionScalars
      case .body: HarnessExtensionPreviewBuilder.bodyScalars
      }
    }
  }

  private(set) var containsHiddenCharacters = false
  private(set) var hasTruncatedContent = false
  private var isDiscarding = false
  private var remainingLines: Int

  init(maxRenderedLines: Int = Self.maxTotalRenderedLines) {
    remainingLines = maxRenderedLines
  }

  mutating func text(_ raw: String, _ kind: Kind) -> HarnessExtensionText {
    let preview = HarnessTextSanitizer.formatForUntrustedDisplay(
      raw, maxScalars: isDiscarding ? 0 : kind.limit, mode: kind.mode)
    if preview.containsHiddenCharacters { containsHiddenCharacters = true }
    if preview.truncated && !isDiscarding { hasTruncatedContent = true }
    return HarnessExtensionText(
      text: preview.text, containsHiddenCharacters: preview.containsHiddenCharacters,
      truncated: preview.truncated)
  }

  mutating func optionalText(_ raw: String?, _ kind: Kind) -> HarnessExtensionText? {
    raw.map { text($0, kind) }
  }

  mutating func section<Element, Item>(
    _ elements: [Element], limit: Int = Self.maxItemsPerSection,
    _ build: (inout Self, Element) -> Item
  ) -> HarnessExtensionPreviewSection<Item> {
    groupedSection(elements.map { [$0] }, limit: limit, build)
  }

  mutating func groupedSection<Element, Item>(
    _ groups: [[Element]], limit: Int = Self.maxItemsPerSection,
    _ build: (inout Self, Element) -> Item
  ) -> HarnessExtensionPreviewSection<Item> {
    var result = HarnessExtensionPreviewSection<Item>()
    for (index, group) in groups.enumerated() {
      guard !isDiscarding, index < limit, group.count <= remainingLines else {
        if !isDiscarding, index < limit { remainingLines = 0 }
        scanOnly(group, build)
        result.omitted += 1
        continue
      }
      remainingLines -= group.count
      result.items += group.map { build(&self, $0) }
    }
    if groups.contains(where: { $0.count > 1 }) { result.displayCount = groups.count }
    if result.omitted > 0 { hasTruncatedContent = true }
    return result
  }

  private mutating func scanOnly<Element, Item>(
    _ elements: [Element], _ build: (inout Self, Element) -> Item
  ) {
    let wasDiscarding = isDiscarding
    isDiscarding = true
    elements.forEach { _ = build(&self, $0) }
    isDiscarding = wasDiscarding
  }

  mutating func diagnostics(
    _ diagnostics: [HarnessExtensionDiagnostic], path: String? = nil
  ) -> HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem> {
    section(diagnostics) { $0.diagnostic($1, path: path) }
  }

  mutating func layerDiagnostics(
    _ diagnostics: [HarnessExtensionLayerDiagnostic]
  ) -> HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem> {
    section(diagnostics) { $0.diagnostic($1.diagnostic, path: $1.path) }
  }

  private mutating func diagnostic(
    _ diagnostic: HarnessExtensionDiagnostic, path: String?
  ) -> HarnessExtensionDiagnosticItem {
    HarnessExtensionDiagnosticItem(
      severity: diagnostic.severity,
      message: text(diagnostic.message, .description),
      location: optionalText(path.map(HarnessSettingsContext.abbreviateHomePath), .identifier),
      line: diagnostic.line)
  }

  mutating func mcpServer(
    _ entry: HarnessExtensionMCPServerEntry
  ) -> HarnessExtensionMCPItem {
    let server = entry.server
    let name = text(server.name, .identifier)
    let connectedName = optionalText(
      entry.connectedName == server.name ? nil : entry.connectedName, .identifier)
    let diagnostics = diagnostics(server.diagnostics)
    switch server.transport {
    case .stdio(let command, let args, let env):
      return HarnessExtensionMCPItem(
        name: name, transport: "stdio",
        target: text(Self.commandLine(command, args: args), .command),
        pairs: pairs(env.map { ($0.name, $0.value) }), pairsAreHeaders: false,
        validity: server.validity, connectedName: connectedName,
        diagnostics: diagnostics)
    case .http(let url, let headers):
      return HarnessExtensionMCPItem(
        name: name, transport: "HTTP", target: text(url, .command),
        pairs: pairs(headers.map { ($0.name, $0.value) }), pairsAreHeaders: true,
        validity: server.validity, connectedName: connectedName,
        diagnostics: diagnostics)
    case nil:
      return HarnessExtensionMCPItem(
        name: name, transport: nil, target: nil, pairs: HarnessExtensionPreviewSection(),
        pairsAreHeaders: false,
        validity: server.validity, connectedName: connectedName, diagnostics: diagnostics)
    }
  }

  mutating func hook(_ handler: HarnessExtensionHookHandler) -> HarnessExtensionHookItem {
    HarnessExtensionHookItem(
      event: handler.event.rawValue,
      target: handler.command.map { text(Self.commandLine($0, args: handler.args), .command) },
      isInvalid: handler.validity == .invalid, diagnostics: diagnostics(handler.diagnostics))
  }

  mutating func agent(_ agent: HarnessExtensionAgent) -> HarnessExtensionDocumentItem {
    HarnessExtensionDocumentItem(
      name: text(agent.name.rawValue, .identifier),
      location: text(agent.relativePath, .identifier),
      description: optionalText(agent.description, .description),
      body: optionalText(agent.instructions, .body), rawBody: agent.instructions,
      isInvalid: agent.validity == .invalid, diagnostics: diagnostics(agent.diagnostics))
  }

  mutating func skill(_ skill: HarnessExtensionSkill) -> HarnessExtensionDocumentItem {
    HarnessExtensionDocumentItem(
      name: text(skill.name.rawValue, .identifier),
      location: text(skill.relativePath, .identifier),
      description: optionalText(skill.description, .description),
      body: optionalText(skill.body, .body), rawBody: skill.body,
      isInvalid: skill.validity == .invalid, diagnostics: diagnostics(skill.diagnostics))
  }

  mutating func package(
    _ package: HarnessExtensionPackage, mcpServers: [HarnessExtensionMCPServerEntry]
  ) -> HarnessExtensionPackageItems {
    let mcpServers = section(mcpServers) { $0.mcpServer($1) }
    let hooks = section(package.hooks) { $0.hook($1) }
    let agents = groupedSection(package.agentGroups) { $0.agent($1) }
    let skills = groupedSection(package.skillGroups) { $0.skill($1) }
    return HarnessExtensionPackageItems(
      skills: skills, agents: agents, mcpServers: mcpServers, hooks: hooks,
      diagnostics: layerDiagnostics(package.diagnostics),
      incomplete: package.incomplete)
  }

  mutating func manifest(_ manifest: HarnessPluginManifest?) -> [HarnessExtensionMetaField] {
    guard let manifest else { return [] }
    var fields: [HarnessExtensionMetaField] = []
    func add(_ key: L10nKey, _ raw: String?, _ kind: Kind) {
      guard let raw, !raw.isEmpty else { return }
      fields.append(HarnessExtensionMetaField(labelKey: key, value: text(raw, kind)))
    }
    add(.settingsHarnessExtMetaDisplayName, manifest.displayName, .description)
    add(.settingsHarnessExtMetaVersion, manifest.version, .identifier)
    add(.settingsHarnessExtMetaDescription, manifest.description, .description)
    if let author = manifest.author {
      let parts =
        [author.name.map { text($0, .description) }].compactMap { $0 }
        + [author.email, author.url].compactMap { $0 }.map { text($0, .identifier) }
      if !parts.isEmpty {
        fields.append(
          HarnessExtensionMetaField(
            labelKey: .settingsHarnessExtMetaAuthor, value: Self.joined(parts, " · ")))
      }
    }
    add(.settingsHarnessExtMetaHomepage, manifest.homepage, .identifier)
    add(.settingsHarnessExtMetaRepository, manifest.repository, .identifier)
    add(.settingsHarnessExtMetaLicense, manifest.license, .identifier)
    add(.settingsHarnessExtMetaPrivacyPolicy, manifest.privacyPolicyUrl, .identifier)
    add(.settingsHarnessExtMetaTerms, manifest.termsOfServiceUrl, .identifier)
    if !manifest.keywords.isEmpty {
      let keywords = manifest.keywords.map { text($0, .identifier) }
      fields.append(
        HarnessExtensionMetaField(
          labelKey: .settingsHarnessExtMetaKeywords, value: Self.joined(keywords, ", ")))
    }
    return fields
  }

  private static func joined(
    _ parts: [HarnessExtensionText], _ separator: String
  ) -> HarnessExtensionText {
    HarnessExtensionText(
      text: parts.map(\.text).joined(separator: separator),
      containsHiddenCharacters: parts.contains(where: \.containsHiddenCharacters),
      truncated: parts.contains(where: \.truncated))
  }

  private mutating func pairs(
    _ pairs: [(key: String, value: String)]
  ) -> HarnessExtensionPreviewSection<HarnessExtensionPair> {
    section(pairs, limit: Self.maxPairsPerItem) {
      HarnessExtensionPair(key: $0.text($1.key, .identifier), value: $0.text($1.value, .command))
    }
  }

  static func commandLine(_ command: HarnessExtensionCommand, args: [String]) -> String {
    let head: String
    switch command {
    case .packageRelative(_, let raw): head = raw
    case .absolutePath(let path): head = path
    case .bareCommand(let name): head = name
    }
    return ([head] + args).map(quoted).joined(separator: " ")
  }

  private static func quoted(_ arg: String) -> String {
    let scalars = arg.unicodeScalars
    guard arg.isEmpty || scalars.contains(where: { $0.properties.isWhitespace || $0 == "\"" })
    else {
      return arg
    }
    var escaped = String.UnicodeScalarView()
    for scalar in scalars {
      if scalar == "\\" || scalar == "\"" { escaped.append("\\") }
      escaped.append(scalar)
    }
    return "\"\(String(escaped))\""
  }
}

extension HarnessExtensionPackage {
  var skillGroups: [[HarnessExtensionSkill]] {
    Dictionary(grouping: skills, by: \.name.rawValue).values.sorted {
      $0[0].name < $1[0].name
    }
  }

  var agentGroups: [[HarnessExtensionAgent]] {
    Dictionary(grouping: agents, by: \.name.rawValue).values.sorted {
      $0[0].name < $1[0].name
    }
  }
}

extension HarnessExtensionStandaloneView {
  var skillGroups: [[HarnessExtensionSkillEntry]] {
    Dictionary(grouping: skills, by: \.skill.name.rawValue).values.sorted {
      $0[0].skill.name < $1[0].skill.name
    }
  }

  var agentGroups: [[HarnessExtensionAgentEntry]] {
    Dictionary(grouping: agents, by: \.agent.name.rawValue).values.sorted {
      $0[0].agent.name < $1[0].agent.name
    }
  }
}
