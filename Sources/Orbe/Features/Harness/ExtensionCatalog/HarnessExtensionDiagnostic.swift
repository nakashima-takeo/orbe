import Foundation

enum HarnessDiagnosticSeverity: String, Equatable, Sendable {
  case error
  case warning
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
  case invalidRoleName(String)
  case pluginNameMismatch(expected: String, actual: String)
  case skillNameMismatch(expected: String, actual: String)
  case conflictingRoleInstructions
  case invalidInstructionsFile
  case missingInstructionsFile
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
}

extension HarnessExtensionDiagnosticCode {
  /// 制御 API へ出す安定した識別子（付随値は含めない）。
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
    case .invalidRoleName: "invalidRoleName"
    case .pluginNameMismatch: "pluginNameMismatch"
    case .skillNameMismatch: "skillNameMismatch"
    case .conflictingRoleInstructions: "conflictingRoleInstructions"
    case .invalidInstructionsFile: "invalidInstructionsFile"
    case .missingInstructionsFile: "missingInstructionsFile"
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
    }
  }
}

/// 拡張カタログ（プラグイン・単発のスキル・役割・MCP サーバー・フック）とチーム共有ファイル（`CLAUDE.md`／`AGENTS.md`）の定義診断。
/// 解析処理ではそのまま投げて中断に使う。
struct HarnessExtensionDiagnostic: Error, Equatable, Sendable {
  let severity: HarnessDiagnosticSeverity
  let code: HarnessExtensionDiagnosticCode
  let message: String
  let line: Int?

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

  /// 上限（64 件）まで追加する。超過時は末尾を `.diagnosticLimitExceeded` へ差し替えて `false` を返す。
  @discardableResult
  static func appendBounded(_ diagnostic: Self, into list: inout [Self]) -> Bool {
    let limit = HarnessFileConfinement.Limits.maxEntryDiagnostics
    if list.count < limit {
      list.append(diagnostic)
      return true
    }
    if list[limit - 1].code != .diagnosticLimitExceeded {
      list[limit - 1] = .error(
        .diagnosticLimitExceeded, "診断件数が上限（64 件）を超えたため、以降の診断を省略しました。")
    }
    return false
  }

  static func safeLabel(_ raw: String) -> String {
    let cleaned = HarnessTextSanitizer.sanitizeTitle(raw, limit: 120)
    return cleaned.isEmpty ? "（空）" : cleaned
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
      .error(.symlinkRejected, "リポジトリ層ではこの位置のシンボリックリンクを許可していません。")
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

/// 診断の発生箇所。`root` は層のルート、`plugins` はプラグイン一覧、`skills`・`roles`・`mcp`・`hooks` は各パッケージのセクション。
enum HarnessExtensionSection: String, Equatable, Sendable {
  case root
  case plugins
  case skills
  case roles
  case mcp
  case hooks
}

/// 個々の定義に属さない層・セクション単位の診断。`plugin` が `nil` のときは単発パッケージまたは層全体。
struct HarnessExtensionLayerDiagnostic: Equatable, Sendable {
  let source: HarnessRoleSource
  let plugin: String?
  let section: HarnessExtensionSection
  let path: String
  let diagnostic: HarnessExtensionDiagnostic
}
