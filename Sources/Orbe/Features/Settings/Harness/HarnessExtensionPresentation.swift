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
  let pairs: HarnessExtensionPreviewSection<HarnessExtensionPair>
  let pairsAreHeaders: Bool
  let isInvalid: Bool
  let isConflicted: Bool
  let diagnostics: HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem>
  var badges: [HarnessExtensionBadge] = []
  /// 実行対象ではない（上書き済み・未信頼・定義エラー）。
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

/// 役割とスキルに共通する表示項目。`body` は役割の任意指示、またはスキル本文。
struct HarnessExtensionDocumentItem: Equatable {
  let name: HarnessExtensionText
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
  var roles = HarnessExtensionPreviewSection<HarnessExtensionDocumentItem>()
  var mcpServers = HarnessExtensionPreviewSection<HarnessExtensionMCPItem>()
  var hooks = HarnessExtensionPreviewSection<HarnessExtensionHookItem>()
  var diagnostics = HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem>()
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
/// 一覧の件数上限に加え、プレビュー全体で共有する描画行の予算（要素・環境変数とヘッダーの各組・診断を
/// 各 1 行と数える）を持ち、入れ子の一覧が掛け算で描画量を増やさないようにする。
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
  /// 件数上限または描画行の予算を超えた定義の走査中（出力は捨て、不可視文字の検出だけ行う）。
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

  /// 先頭 `limit` 件を描画行の予算の範囲で表示用に整形し、残りは不可視文字の検出だけ行う。
  mutating func section<Element, Item>(
    _ elements: [Element], limit: Int = Self.maxItemsPerSection,
    _ build: (inout Self, Element) -> Item
  ) -> HarnessExtensionPreviewSection<Item> {
    groupedSection(elements.map { [$0] }, limit: limit, build)
  }

  /// 同名の定義の組（グループ）単位で先頭 `limit` 組を描画行の予算の範囲で展開し（組を分断しない）、
  /// 残りの組は不可視文字の検出だけ行う。予算に収まらない組が出た時点で予算を使い切ったものとし、以降の
  /// 組と一覧も展開しない。`omitted` と見出しの件数は組の数で数える。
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
      isError: diagnostic.severity == .error,
      message: text(diagnostic.message, .description),
      location: optionalText(path.map(HarnessSettingsContext.abbreviateHomePath), .identifier),
      line: diagnostic.line)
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
        pairs: pairs(env.map { ($0.name, $0.value) }), pairsAreHeaders: false,
        isInvalid: server.validity == .invalid, isConflicted: isConflicted,
        diagnostics: diagnostics)
    case .http(let url, let headers):
      return HarnessExtensionMCPItem(
        name: name, transport: "HTTP", target: text(url, .command),
        pairs: pairs(headers.map { ($0.name, $0.value) }), pairsAreHeaders: true,
        isInvalid: server.validity == .invalid, isConflicted: isConflicted,
        diagnostics: diagnostics)
    case nil:
      return HarnessExtensionMCPItem(
        name: name, transport: nil, target: nil, pairs: HarnessExtensionPreviewSection(),
        pairsAreHeaders: false,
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

  private mutating func pairs(
    _ pairs: [(key: String, value: String)]
  ) -> HarnessExtensionPreviewSection<HarnessExtensionPair> {
    section(pairs, limit: Self.maxPairsPerItem) {
      HarnessExtensionPair(key: $0.text($1.key, .identifier), value: $0.text($1.value, .command))
    }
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
