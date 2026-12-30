import Foundation

enum HarnessDiagnosticSeverity: String, Equatable, Sendable {
  case error
  case warning
  case note
}

enum HarnessExtensionDiagnosticCode: Equatable, Sendable {
  case notFound
  case notADirectory
  case notARegularFile
  case unsupportedFileType
  case symlinkRejected
  case symlinkEscape
  case symlinkLoop
  case symlinkTargetInvalid
  case brokenSymlink
  case missingSkillFile
  case fileTooLarge
  case invalidEntryName
  case permissionDenied
  case unreadable
  case entryLimitExceeded
  case layerReadLimitExceeded
  case diagnosticLimitExceeded
  case invalidUTF8
  case bomNotAllowed
  case forbiddenCharacter
  case invalidJSON
  case missingFrontmatter
  case unterminatedFrontmatter
  case frontmatterTooLarge
  case tooManyFrontmatterKeys
  case invalidLineEnding
  case invalidSyntax
  case tabIndentation
  case invalidIndentation
  case unsupportedSyntax
  case invalidEscape
  case duplicateKey(String)
  case unknownKey(String)
  case missingRequiredKey(String)
  case typeMismatch(key: String)
  case emptyValue(key: String)
  case tooManyItems(key: String)
  case invalidPluginName(String)
  case invalidSkillName(String)
  case reservedSkillName(String)
  case invalidAgentName(String)
  case agentNameCollision(String)
  case skillNameCollision(String)
  case shadowedSkill(String)
  case unenforcedRestriction([String])
  case unsupportedComponent(String)
  case invalidMCPServerName(String)
  case reservedMCPServerName(String)
  case unsupportedMCPTransport(String)
  case unsupportedMCPField(String)
  case invalidMCPCommand
  case notExecutable
  case invalidMCPURL
  case invalidMCPHeaderName(String)
  case mcpServerNameCollision(String)
  case unsupportedHookEvent(String)
  case invalidHookCommand
  case unsupportedPlaceholder(String)
  case conflictingDefinitions
}

extension HarnessExtensionDiagnosticCode {
  var wireCode: String {
    switch self {
    case .notFound: "notFound"
    case .notADirectory: "notADirectory"
    case .notARegularFile: "notARegularFile"
    case .unsupportedFileType: "unsupportedFileType"
    case .symlinkRejected: "symlinkRejected"
    case .symlinkEscape: "symlinkEscape"
    case .symlinkLoop: "symlinkLoop"
    case .symlinkTargetInvalid: "symlinkTargetInvalid"
    case .brokenSymlink: "brokenSymlink"
    case .missingSkillFile: "missingSkillFile"
    case .fileTooLarge: "fileTooLarge"
    case .invalidEntryName: "invalidEntryName"
    case .permissionDenied: "permissionDenied"
    case .unreadable: "unreadable"
    case .entryLimitExceeded: "entryLimitExceeded"
    case .layerReadLimitExceeded: "layerReadLimitExceeded"
    case .diagnosticLimitExceeded: "diagnosticLimitExceeded"
    case .invalidUTF8: "invalidUTF8"
    case .bomNotAllowed: "bomNotAllowed"
    case .forbiddenCharacter: "forbiddenCharacter"
    case .invalidJSON: "invalidJSON"
    case .missingFrontmatter: "missingFrontmatter"
    case .unterminatedFrontmatter: "unterminatedFrontmatter"
    case .frontmatterTooLarge: "frontmatterTooLarge"
    case .tooManyFrontmatterKeys: "tooManyFrontmatterKeys"
    case .invalidLineEnding: "invalidLineEnding"
    case .invalidSyntax: "invalidSyntax"
    case .tabIndentation: "tabIndentation"
    case .invalidIndentation: "invalidIndentation"
    case .unsupportedSyntax: "unsupportedSyntax"
    case .invalidEscape: "invalidEscape"
    case .duplicateKey: "duplicateKey"
    case .unknownKey: "unknownKey"
    case .missingRequiredKey: "missingRequiredKey"
    case .typeMismatch: "typeMismatch"
    case .emptyValue: "emptyValue"
    case .tooManyItems: "tooManyItems"
    case .invalidPluginName: "invalidPluginName"
    case .invalidSkillName: "invalidSkillName"
    case .reservedSkillName: "reservedSkillName"
    case .invalidAgentName: "invalidAgentName"
    case .agentNameCollision: "agentNameCollision"
    case .skillNameCollision: "skillNameCollision"
    case .shadowedSkill: "shadowedSkill"
    case .unenforcedRestriction: "unenforcedRestriction"
    case .unsupportedComponent: "unsupportedComponent"
    case .invalidMCPServerName: "invalidMCPServerName"
    case .reservedMCPServerName: "reservedMCPServerName"
    case .unsupportedMCPTransport: "unsupportedMCPTransport"
    case .unsupportedMCPField: "unsupportedMCPField"
    case .invalidMCPCommand: "invalidMCPCommand"
    case .notExecutable: "notExecutable"
    case .invalidMCPURL: "invalidMCPURL"
    case .invalidMCPHeaderName: "invalidMCPHeaderName"
    case .mcpServerNameCollision: "mcpServerNameCollision"
    case .unsupportedHookEvent: "unsupportedHookEvent"
    case .invalidHookCommand: "invalidHookCommand"
    case .unsupportedPlaceholder: "unsupportedPlaceholder"
    case .conflictingDefinitions: "conflictingDefinitions"
    }
  }
}

struct HarnessExtensionDiagnostic: Error, Equatable, Sendable {
  let severity: HarnessDiagnosticSeverity
  let code: HarnessExtensionDiagnosticCode
  let message: String
  let line: Int?

  var needsReview: Bool { severity != .note }

  static func error(
    _ code: HarnessExtensionDiagnosticCode, _ message: String, line: Int? = nil
  ) -> Self {
    Self(severity: .error, code: code, message: message, line: line)
  }

  static func warning(
    _ code: HarnessExtensionDiagnosticCode, _ message: String, line: Int? = nil
  ) -> Self {
    Self(severity: .warning, code: code, message: message, line: line)
  }

  static func note(
    _ code: HarnessExtensionDiagnosticCode, _ message: String, line: Int? = nil
  ) -> Self {
    Self(severity: .note, code: code, message: message, line: line)
  }

  func loweredToWarning() -> Self {
    .warning(code, message, line: line)
  }

  @discardableResult
  static func appendBounded(_ diagnostic: Self, into list: inout [Self]) -> Bool {
    let limit = HarnessFileConfinement.Limits.maxEntryDiagnostics
    if list.count < limit {
      list.append(diagnostic)
      return true
    }
    if list[limit - 1].code != .diagnosticLimitExceeded {
      list[limit - 1] = .diagnosticLimitExceeded()
    }
    return false
  }

  static func safeLabel(_ raw: String) -> String {
    let cleaned = HarnessTextSanitizer.sanitizeTitle(raw, limit: 120)
    return cleaned.isEmpty ? "（空）" : cleaned
  }

  static func diagnosticLimitExceeded() -> Self {
    .error(.diagnosticLimitExceeded, "診断件数が上限（64 件）を超えたため、以降の診断を省略しました。")
  }

  static func layerReadLimitExceeded() -> Self {
    .error(
      .layerReadLimitExceeded,
      "層の読み込み量が上限（合計 64 MiB、またはパス解決 65,536 成分）を超えたため読み込みを打ち切りました。")
  }

  static func fromConfinement(_ failure: HarnessFileConfinement.Failure) -> Self {
    switch failure {
    case .notFound:
      .error(.notFound, "対象のファイルまたはディレクトリが見つかりません。")
    case .notADirectory:
      .error(.notADirectory, "ディレクトリではありません。")
    case .notARegularFile:
      .error(.notARegularFile, "通常ファイルではありません。")
    case .unsupportedFileType:
      .error(.unsupportedFileType, "未対応のファイル種別です。")
    case .symlinkRejected:
      .error(.symlinkRejected, "この位置のシンボリックリンクは許可していません。")
    case .symlinkEscape:
      .error(.symlinkEscape, "許可境界外を指すパスです。")
    case .symlinkLoop:
      .error(.symlinkLoop, "シンボリックリンクが循環しているか展開上限を超えています。")
    case .symlinkTargetInvalid:
      .error(.symlinkTargetInvalid, "パスまたはシンボリックリンクの参照先が不正です。")
    case .brokenSymlink:
      .error(.brokenSymlink, "参照先が存在しないシンボリックリンクです。")
    case .fileTooLarge:
      .error(.fileTooLarge, "ファイルサイズが上限（1 MiB）を超えています。")
    case .invalidUTF8Path:
      .error(.invalidEntryName, "UTF-8 として解釈できないファイル名またはリンク先が含まれています。")
    case .permissionDenied:
      .error(.permissionDenied, "読み取り権限がありません。")
    case .unreadable:
      .error(.unreadable, "ファイルまたはディレクトリを読み取れません。")
    }
  }
}

enum HarnessExtensionSection: String, Equatable, Sendable {
  case root
  case plugins
  case skills
  case agents
  case mcp
  case hooks
}

struct HarnessExtensionLayerDiagnostic: Equatable, Sendable {
  let source: HarnessExtensionSource
  let plugin: String?
  let section: HarnessExtensionSection
  let path: String
  let diagnostic: HarnessExtensionDiagnostic
}

struct HarnessExtensionLayerDiagnosticList {
  let source: HarnessExtensionSource
  let plugin: String?
  let section: HarnessExtensionSection
  let rootPath: String
  private(set) var items: [HarnessExtensionLayerDiagnostic] = []

  mutating func append(_ diagnostic: HarnessExtensionDiagnostic, at path: String) {
    let limit = HarnessFileConfinement.Limits.maxEntryDiagnostics
    if items.count < limit {
      items.append(located(diagnostic, at: path))
    } else if items[limit - 1].diagnostic.code != .diagnosticLimitExceeded {
      items[limit - 1] = located(.diagnosticLimitExceeded(), at: rootPath)
    }
  }

  private func located(
    _ diagnostic: HarnessExtensionDiagnostic, at path: String
  ) -> HarnessExtensionLayerDiagnostic {
    .init(source: source, plugin: plugin, section: section, path: path, diagnostic: diagnostic)
  }
}
