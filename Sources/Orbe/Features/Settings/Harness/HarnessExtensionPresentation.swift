import Foundation

/// 定義ファイル由来の表示文字列（不可視文字は `\u{XXXX}` で可視化済み）。
struct HarnessExtensionText: Equatable {
  let text: String
  let containsHiddenCharacters: Bool
  let truncated: Bool
}

/// 表示件数の上限で切り詰めた一覧。`omitted` は表示しなかった件数。
/// `displayCount` は見出しに出す件数（同名の定義を 1 件と数える一覧で、表示行数と異なるときだけ持つ）。
struct HarnessExtensionPreviewSection<Item: Equatable>: Equatable {
  var items: [Item] = []
  var omitted = 0
  var displayCount: Int?

  var count: Int { items.count + omitted }
  var isEmpty: Bool { count == 0 }
}

struct HarnessExtensionDiagnosticItem: Equatable {
  let isError: Bool
  let message: HarnessExtensionText
  let location: HarnessExtensionText?
  let line: Int?
}

/// 要素に添える補助ピル（2 層の関係など）。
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
  /// `stdio` / `HTTP`（不正な定義は `nil`）。
  let transport: String?
  /// stdio はコマンドと引数、HTTP は URL。
  let target: HarnessExtensionText?
  /// stdio は環境変数、HTTP はヘッダー。
  let pairs: [HarnessExtensionPair]
  let pairsAreHeaders: Bool
  let isInvalid: Bool
  let isConflicted: Bool
  let diagnostics: [HarnessExtensionDiagnosticItem]
  var badges: [HarnessExtensionBadge] = []
  /// 実行対象ではない（上書き済み・未信頼・定義エラー）。
  var isInactive = false
}

struct HarnessExtensionHookItem: Equatable {
  let event: String
  let target: HarnessExtensionText?
  let isInvalid: Bool
  let diagnostics: [HarnessExtensionDiagnosticItem]
  var badges: [HarnessExtensionBadge] = []
  var isInactive = false
}

/// 役割とスキルに共通する表示項目。`body` は役割の任意指示、またはスキル本文。
struct HarnessExtensionDocumentItem: Equatable {
  let name: HarnessExtensionText
  let description: HarnessExtensionText?
  let body: HarnessExtensionText?
  let rawBody: String?
  let isInvalid: Bool
  let diagnostics: [HarnessExtensionDiagnosticItem]
  var badges: [HarnessExtensionBadge] = []
  var isInactive = false
}

struct HarnessExtensionPackageItems: Equatable {
  var skills = HarnessExtensionPreviewSection<HarnessExtensionDocumentItem>()
  var roles = HarnessExtensionPreviewSection<HarnessExtensionDocumentItem>()
  var mcpServers = HarnessExtensionPreviewSection<HarnessExtensionMCPItem>()
  var hooks = HarnessExtensionPreviewSection<HarnessExtensionHookItem>()
  var diagnostics: [HarnessExtensionDiagnosticItem] = []
  var incomplete = false
  /// フックの見出し直下の注記。
  var hooksNote: String?

  var isEmpty: Bool {
    skills.isEmpty && roles.isEmpty && mcpServers.isEmpty && hooks.isEmpty
  }
}

struct HarnessExtensionMetaField: Equatable {
  let labelKey: L10nKey
  let value: HarnessExtensionText
}

/// 未信頼の定義を表示用へ整形する。実行・識別子系は厳格な単一行、自然文は複数行（絵文字合成を許容）で
/// 不可視文字を可視化し、件数上限で表示しなかった定義も含めて不可視文字の有無を全件走査する。
struct HarnessExtensionPreviewBuilder {
  static let identifierScalars = 512
  static let commandScalars = 4_096
  static let descriptionScalars = 1_024
  static let bodyScalars = HarnessTextSanitizer.defaultUntrustedDisplayScalars
  static let maxItemsPerSection = 50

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
  /// 件数上限を超えた定義の走査中（出力は捨て、不可視文字の検出だけ行う）。
  private var isDiscarding = false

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

  /// 先頭 `maxItemsPerSection` 件を表示用に整形し、残りは不可視文字の検出だけ行う。
  mutating func section<Element, Item>(
    _ elements: [Element], _ build: (inout Self, Element) -> Item
  ) -> HarnessExtensionPreviewSection<Item> {
    groupedSection(elements.map { [$0] }, build)
  }

  /// 同名の定義の組（グループ）単位で先頭 `maxItemsPerSection` 組を展開し（組を分断しない）、残りの組は
  /// 不可視文字の検出だけ行う。`omitted` と見出しの件数は組の数で数える。
  mutating func groupedSection<Element, Item>(
    _ groups: [[Element]], _ build: (inout Self, Element) -> Item
  ) -> HarnessExtensionPreviewSection<Item> {
    var result = HarnessExtensionPreviewSection<Item>()
    for (index, group) in groups.enumerated() {
      if index < Self.maxItemsPerSection {
        result.items += group.map { build(&self, $0) }
      } else {
        let wasDiscarding = isDiscarding
        isDiscarding = true
        group.forEach { _ = build(&self, $0) }
        isDiscarding = wasDiscarding
        result.omitted += 1
      }
    }
    if groups.contains(where: { $0.count > 1 }) { result.displayCount = groups.count }
    if result.omitted > 0 { hasTruncatedContent = true }
    return result
  }

  mutating func diagnostics(
    _ diagnostics: [HarnessExtensionDiagnostic], path: String? = nil
  ) -> [HarnessExtensionDiagnosticItem] {
    diagnostics.map { diagnostic in
      HarnessExtensionDiagnosticItem(
        isError: diagnostic.severity == .error,
        message: text(diagnostic.message, .description),
        location: optionalText(path.map(HarnessSettingsContext.abbreviateHomePath), .identifier),
        line: diagnostic.line)
    }
  }

  mutating func layerDiagnostics(
    _ diagnostics: [HarnessExtensionLayerDiagnostic]
  ) -> [HarnessExtensionDiagnosticItem] {
    diagnostics.flatMap { self.diagnostics([$0.diagnostic], path: $0.path) }
  }

  mutating func mcpServer(
    _ server: HarnessExtensionMCPServer, isConflicted: Bool
  ) -> HarnessExtensionMCPItem {
    let name = text(server.name, .identifier)
    let diagnostics = diagnostics(server.diagnostics)
    switch server.transport {
    case .stdio(let command, let args, let env):
      return HarnessExtensionMCPItem(
        name: name, transport: "stdio",
        target: text(Self.commandLine(command, args: args), .command),
        pairs: env.map { pair($0.name, $0.value) }, pairsAreHeaders: false,
        isInvalid: server.validity == .invalid, isConflicted: isConflicted,
        diagnostics: diagnostics)
    case .http(let url, let headers):
      return HarnessExtensionMCPItem(
        name: name, transport: "HTTP", target: text(url, .command),
        pairs: headers.map { pair($0.name, $0.value) }, pairsAreHeaders: true,
        isInvalid: server.validity == .invalid, isConflicted: isConflicted,
        diagnostics: diagnostics)
    case nil:
      return HarnessExtensionMCPItem(
        name: name, transport: nil, target: nil, pairs: [], pairsAreHeaders: false,
        isInvalid: true, isConflicted: isConflicted, diagnostics: diagnostics)
    }
  }

  mutating func hook(_ handler: HarnessExtensionHookHandler) -> HarnessExtensionHookItem {
    HarnessExtensionHookItem(
      event: handler.event.rawValue,
      target: handler.command.map { text(Self.commandLine($0, args: handler.args), .command) },
      isInvalid: handler.validity == .invalid, diagnostics: diagnostics(handler.diagnostics))
  }

  mutating func role(_ role: HarnessExtensionRole) -> HarnessExtensionDocumentItem {
    HarnessExtensionDocumentItem(
      name: text(role.name.rawValue, .identifier),
      description: optionalText(role.description, .description),
      body: optionalText(role.instructions, .body), rawBody: role.instructions,
      isInvalid: role.validity == .invalid, diagnostics: diagnostics(role.diagnostics))
  }

  mutating func skill(_ skill: HarnessExtensionSkill) -> HarnessExtensionDocumentItem {
    HarnessExtensionDocumentItem(
      name: text(skill.name.rawValue, .identifier),
      description: optionalText(skill.description, .description),
      body: optionalText(skill.body, .body), rawBody: skill.body,
      isInvalid: skill.validity == .invalid, diagnostics: diagnostics(skill.diagnostics))
  }

  /// `conflictedServers` は異なる供給源と同名のため接続しない MCP サーバー名。
  mutating func package(
    _ package: HarnessExtensionPackage, conflictedServers: Set<String>
  ) -> HarnessExtensionPackageItems {
    HarnessExtensionPackageItems(
      skills: section(package.skills) { $0.skill($1) },
      roles: section(package.roles) { $0.role($1) },
      mcpServers: section(package.mcpServers) {
        $0.mcpServer($1, isConflicted: conflictedServers.contains($1.name))
      },
      hooks: section(package.hooks) { $0.hook($1) },
      diagnostics: layerDiagnostics(package.diagnostics),
      incomplete: package.incomplete)
  }

  /// `plugin.json` の存在する項目。機械項目は単一行、人向けの自然文は複数行で可視化する。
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

  private mutating func pair(_ key: String, _ value: String) -> HarnessExtensionPair {
    HarnessExtensionPair(key: text(key, .identifier), value: text(value, .command))
  }

  /// 記述どおりのコマンドと引数。空白を含む引数と空の引数は二重引用符で囲み、区切りを読めるようにする。
  static func commandLine(_ command: HarnessExtensionCommand, args: [String]) -> String {
    let head: String
    switch command {
    case .packageRelative(_, let raw): head = raw
    case .absolutePath(let path): head = path
    case .bareCommand(let name): head = name
    }
    return ([head] + args.map(quoted)).joined(separator: " ")
  }

  private static func quoted(_ arg: String) -> String {
    guard arg.isEmpty || arg.contains(where: \.isWhitespace) || arg.contains("\"") else {
      return arg
    }
    return "\"" + arg.replacingOccurrences(of: "\"", with: "\\\"") + "\""
  }
}
