import Foundation

/// 設定 UI 向けに、統一カタログの層別プラグインをプラグイン名単位へ束ねた投影。
/// 有効／無効はプラグイン名単位で両層へ同時に効くため、一覧と詳細は 1 プラグイン 1 件で扱う。
struct HarnessPluginGroup: Equatable {
  let name: String
  /// 実行実体の代表。信頼済みでリポジトリ層があればリポジトリ層（不正でもユーザー層へ退避しない）、
  /// それ以外はユーザー層があればユーザー層、無ければリポジトリ層。
  let primary: HarnessExtensionPluginEntry
  /// もう一方の層（置換されたユーザー層、または未信頼リポジトリの置換候補）。
  let secondary: HarnessExtensionPluginEntry?
  let isRepositoryTrusted: Bool

  enum Severity: Equatable {
    case ok
    case warning
    case error
  }

  /// 名前の生 UTF-8 昇順（カタログの並びを保つ）。
  static func groups(from view: HarnessExtensionCatalogView) -> [HarnessPluginGroup] {
    let trusted = view.repositoryTarget != nil && view.policy.isRepositoryTrusted
    var order: [String] = []
    var byName: [String: [HarnessExtensionPluginEntry]] = [:]
    for entry in view.plugins {
      if byName[entry.plugin.name] == nil { order.append(entry.plugin.name) }
      byName[entry.plugin.name, default: []].append(entry)
    }
    return order.compactMap { name in
      let entries = byName[name] ?? []
      let repository = entries.first { $0.plugin.source == .repository }
      let user = entries.first { $0.plugin.source == .user }
      let primary: HarnessExtensionPluginEntry?
      let secondary: HarnessExtensionPluginEntry?
      if trusted, let repository {
        (primary, secondary) = (repository, user)
      } else if let user {
        (primary, secondary) = (user, repository)
      } else {
        (primary, secondary) = (repository, nil)
      }
      return primary.map {
        HarnessPluginGroup(
          name: name, primary: $0, secondary: secondary, isRepositoryTrusted: trusted)
      }
    }
  }

  var manifest: HarnessPluginManifest? { primary.plugin.manifest }
  var package: HarnessExtensionPackage? { primary.plugin.package }
  var isEnabled: Bool { primary.isEnabled }
  var isInvalid: Bool { primary.plugin.validity == .invalid }

  /// 信頼済みリポジトリ層がユーザー層の同名プラグインを置き換えているか。
  var replacesUser: Bool {
    isRepositoryTrusted && primary.plugin.source == .repository
      && secondary?.plugin.source == .user
  }

  /// 未信頼リポジトリ層に、このプラグイン名の定義があるか。
  var hasUntrustedRepository: Bool {
    !isRepositoryTrusted
      && (primary.plugin.source == .repository || secondary?.plugin.source == .repository)
  }

  /// 代表が未信頼リポジトリ層だけにあるか（ユーザー層の同名プラグインが無い）。
  var isUntrustedRepositoryOnly: Bool {
    !isRepositoryTrusted && primary.plugin.source == .repository
  }

  /// 優先順の編集対象として公開する役割（有効・信頼済み・正常なプラグインの正常な役割だけ）。
  var editableRoles: [HarnessExtensionRole] {
    guard primary.isActive, let package else { return [] }
    return package.roles.filter { $0.validity == .valid }
  }

  /// 代表が関わる MCP サーバー名の衝突。
  func collisions(in view: HarnessExtensionCatalogView) -> [HarnessExtensionMCPCollision] {
    let origin = HarnessExtensionMCPSource(source: primary.plugin.source, plugin: name)
    return view.mcpCollisions.filter { $0.sources.contains(origin) }
  }

  /// 代表のプラグイン・パッケージ・要素の診断すべて。
  var allDiagnostics: [HarnessExtensionDiagnostic] {
    var result = primary.plugin.diagnostics
    guard let package else { return result }
    result += package.diagnostics.map(\.diagnostic)
    result += package.skills.flatMap(\.diagnostics)
    result += package.roles.flatMap(\.diagnostics)
    result += package.mcpServers.flatMap(\.diagnostics)
    result += package.hooks.flatMap(\.diagnostics)
    return result
  }

  /// 一覧の先頭アイコンと要確認判定に使う重大度。
  func severity(in view: HarnessExtensionCatalogView) -> Severity {
    let diagnostics = allDiagnostics
    if isInvalid || diagnostics.contains(where: { $0.severity == .error })
      || !collisions(in: view).isEmpty
    {
      return .error
    }
    if hasUntrustedRepository || package?.incomplete == true || !diagnostics.isEmpty {
      return .warning
    }
    return .ok
  }

  /// 名前・表示名・説明・キーワードのいずれかに部分一致するか（大文字小文字を区別しない）。
  func matches(_ query: String) -> Bool {
    guard !query.isEmpty else { return true }
    let fields =
      [name, manifest?.displayName, manifest?.description].compactMap { $0 }
      + (manifest?.keywords ?? [])
    return fields.contains { $0.localizedCaseInsensitiveContains(query) }
  }
}
