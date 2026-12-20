import Foundation

/// 拡張カタログ読込の入力ポリシー。設定 DB の状態を純粋値で受け取り、利用不可と信頼済みの矛盾を型で排除する。
enum HarnessExtensionCatalogPolicy: Equatable, Sendable {
  case available(isRepositoryTrusted: Bool, disabledPlugins: Set<String>)
  case unavailable(reason: String)

  var isRepositoryTrusted: Bool {
    if case .available(let trusted, _) = self { return trusted }
    return false
  }

  var disabledPlugins: Set<String> {
    if case .available(_, let disabled) = self { return disabled }
    return []
  }
}

enum HarnessExtensionValidity: String, Equatable, Sendable {
  case valid
  case invalid
}

/// 2 層間の関係だけを表す。実行有効性（`isActive`）・有効/無効（`isEnabled`）・健全性（`validity`）とは直交する。
enum HarnessExtensionOverrideStatus: Equatable, Sendable {
  case none
  case overridesUser
  case overriddenByRepository
  case overrideCandidate
  case protectedFromCandidate

  /// 制御 API へ出す安定した識別子。
  var wireName: String {
    switch self {
    case .none: "none"
    case .overridesUser: "overridesUser"
    case .overriddenByRepository: "overriddenByRepository"
    case .overrideCandidate: "overrideCandidate"
    case .protectedFromCandidate: "protectedFromCandidate"
    }
  }
}

/// `plugin.json`（agent-plugins.org v1.1）の既知項目。すべて任意。
struct HarnessPluginManifest: Equatable, Sendable {
  struct Author: Equatable, Sendable {
    var name: String?
    var email: String?
    var url: String?
  }

  var schema: String?
  var name: String?
  var displayName: String?
  var version: String?
  var description: String?
  var author: Author?
  var homepage: String?
  var repository: String?
  var license: String?
  var privacyPolicyUrl: String?
  var termsOfServiceUrl: String?
  var keywords: [String] = []
}

struct HarnessExtensionSkill: Equatable, Sendable {
  let name: HarnessIdentifier.QualifiedName
  let source: HarnessRoleSource
  let directoryPath: String
  let description: String?
  let body: String?
  let validity: HarnessExtensionValidity
  let diagnostics: [HarnessExtensionDiagnostic]
}

struct HarnessExtensionRole: Equatable, Sendable {
  let name: HarnessIdentifier.QualifiedName
  let source: HarnessRoleSource
  let description: String?
  /// 正規化済みの指示。`nil` は指示なし（子システムプロンプトへ追記しない）。
  let instructions: String?
  let instructionsFilePath: String?
  let validity: HarnessExtensionValidity
  let diagnostics: [HarnessExtensionDiagnostic]
}

/// 単発（`plugin == nil`）とプラグインに共通の中身。`resolvedRootPath` は `${PLUGIN_ROOT}` の基準になる正準絶対パス。
struct HarnessExtensionPackage: Equatable, Sendable {
  let source: HarnessRoleSource
  let plugin: String?
  let resolvedRootPath: String
  let skills: [HarnessExtensionSkill]
  let roles: [HarnessExtensionRole]
  /// サーバー名の生 UTF-8 昇順。
  let mcpServers: [HarnessExtensionMCPServer]
  /// イベント名の生 UTF-8 昇順、同じイベントは定義順。
  let hooks: [HarnessExtensionHookHandler]
  let skillsIncomplete: Bool
  let rolesIncomplete: Bool
  let mcpIncomplete: Bool
  let hooksIncomplete: Bool
  let diagnostics: [HarnessExtensionLayerDiagnostic]

  var incomplete: Bool { skillsIncomplete || rolesIncomplete || mcpIncomplete || hooksIncomplete }

  static func empty(
    source: HarnessRoleSource, path: String, incomplete: Bool
  ) -> HarnessExtensionPackage {
    HarnessExtensionPackage(
      source: source, plugin: nil, resolvedRootPath: path, skills: [], roles: [], mcpServers: [],
      hooks: [], skillsIncomplete: incomplete, rolesIncomplete: incomplete,
      mcpIncomplete: incomplete, hooksIncomplete: incomplete,
      diagnostics: [])
  }
}

/// 読み込んだプラグイン 1 件。`invalid` のとき `package` は `nil`（配下を読まない）。
struct HarnessExtensionPlugin: Equatable, Sendable {
  let name: String
  let source: HarnessRoleSource
  let resolvedRootPath: String
  let manifest: HarnessPluginManifest?
  let validity: HarnessExtensionValidity
  let diagnostics: [HarnessExtensionDiagnostic]
  let package: HarnessExtensionPackage?
}

struct HarnessExtensionPluginEntry: Equatable, Sendable {
  let plugin: HarnessExtensionPlugin
  let isEnabled: Bool
  let isActive: Bool
  let overrideStatus: HarnessExtensionOverrideStatus
  /// 同梱 `mcp.json` のサーバー。2 層関係はプラグインのものを引き継ぐ。
  let mcpServers: [HarnessExtensionMCPServerEntry]
}

struct HarnessExtensionSkillEntry: Equatable, Sendable {
  let skill: HarnessExtensionSkill
  let isActive: Bool
  let overrideStatus: HarnessExtensionOverrideStatus
}

struct HarnessExtensionRoleEntry: Equatable, Sendable {
  let role: HarnessExtensionRole
  let isActive: Bool
  let overrideStatus: HarnessExtensionOverrideStatus
}

struct HarnessExtensionStandaloneView: Equatable, Sendable {
  let source: HarnessRoleSource
  let resolvedRootPath: String
  let skills: [HarnessExtensionSkillEntry]
  let roles: [HarnessExtensionRoleEntry]
  let mcpServers: [HarnessExtensionMCPServerEntry]
  let hooks: [HarnessExtensionHookEntry]
  let skillsIncomplete: Bool
  let rolesIncomplete: Bool
  let mcpIncomplete: Bool
  let hooksIncomplete: Bool
  let diagnostics: [HarnessExtensionLayerDiagnostic]
}

/// 設定確認用の全件ビュー。未信頼リポジトリと無効プラグインも静的に読み込んだ結果を含む。
struct HarnessExtensionCatalogView: Equatable, Sendable {
  let repositoryTarget: HarnessRepositoryTarget?
  let policy: HarnessExtensionCatalogPolicy
  /// 名前の生 UTF-8 昇順、同名はリポジトリ層を先に並べる。
  let plugins: [HarnessExtensionPluginEntry]
  let userStandalone: HarnessExtensionStandaloneView
  let repositoryStandalone: HarnessExtensionStandaloneView?
  let layerDiagnostics: [HarnessExtensionLayerDiagnostic]
  /// 実行対象の MCP サーバー間の同名衝突（実行用ビューと同じ判定）。サーバー名の生 UTF-8 昇順。
  let mcpCollisions: [HarnessExtensionMCPCollision]
  let userRuntimeIncomplete: Bool
  let repositoryRuntimeIncomplete: Bool
  let userInspectionIncomplete: Bool
  let repositoryInspectionIncomplete: Bool
  /// 層のプラグイン一覧（実行用・検査用の両予算）に欠落・打切りがあるか。`true` の層ではプラグインの不在を証明できない。
  let userPluginsListIncomplete: Bool
  let repositoryPluginsListIncomplete: Bool
}
