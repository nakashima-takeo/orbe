import Foundation

struct HarnessExtensionRuntimeLoadResult: Equatable, Sendable {
  let repositoryTarget: HarnessRepositoryTarget?
  let runtime: HarnessExtensionRuntimeView
}

/// ユーザー層（`<HomeFolder>/`）とリポジトリ層（`<worktree>/.orbe/`）から、単発 1 件とプラグイン N 件を共通の
/// パッケージ単位で読み込む。
///
/// 第 1 フェーズ（両経路共通）は、ユーザー層と信頼済みリポジトリ層の単発と有効プラグインを、層ごとの実行用予算で
/// 「単発 → 有効プラグイン（生 UTF-8 昇順）」の順に読む。第 2 フェーズ（`loadForInspection` のみ）は、未信頼
/// リポジトリ層全体と各層の無効プラグインを、独立した検査用予算で読む。第 2 フェーズの結果は実行用ビューへ
/// 反映しないため、両経路の実行用ビューは常に一致する。
enum HarnessExtensionCatalogLoader {
  /// 1 つの予算で読み込んだプラグイン群。
  struct PluginsLoad: Equatable, Sendable {
    var plugins: [HarnessExtensionPlugin] = []
    /// 一覧の欠落（`plugins/` を開けなかった場合・走査上限）または予算による打切りがあるか。
    var isListIncomplete = false
    var diagnostics: [HarnessExtensionLayerDiagnostic] = []

    var incomplete: Bool {
      isListIncomplete || plugins.contains { $0.package?.incomplete ?? false }
    }
  }

  /// 1 つの層を 1 つの予算で読み込んだ結果。
  struct LayerLoad: Equatable, Sendable {
    let source: HarnessRoleSource
    var standalone: HarnessExtensionPackage
    var plugins = PluginsLoad()
    var diagnostics: [HarnessExtensionLayerDiagnostic] = []

    var incomplete: Bool {
      standalone.incomplete || plugins.incomplete
    }

    static func absent(source: HarnessRoleSource, path: String) -> LayerLoad {
      LayerLoad(source: source, standalone: .empty(source: source, path: path, incomplete: false))
    }

    static func failed(
      source: HarnessRoleSource, path: String, diagnostic: HarnessExtensionDiagnostic
    ) -> LayerLoad {
      LayerLoad(
        source: source,
        standalone: .empty(source: source, path: path, incomplete: true),
        plugins: PluginsLoad(isListIncomplete: true),
        diagnostics: [
          HarnessExtensionLayerDiagnostic(
            source: source, plugin: nil, section: .root, path: path, diagnostic: diagnostic)
        ])
    }
  }

  /// 読込結果一式。`user`・`repository` が第 1 フェーズ、`*DisabledPlugins`・`untrustedRepository` が第 2 フェーズ。
  struct LoadedLayers: Equatable, Sendable {
    let repositoryTarget: HarnessRepositoryTarget?
    let policy: HarnessExtensionCatalogPolicy
    let user: LayerLoad
    /// 信頼済みリポジトリ層（パスを解決できなかった場合は読込失敗の層）。
    let repository: LayerLoad?
    let userDisabledPlugins: PluginsLoad?
    let repositoryDisabledPlugins: PluginsLoad?
    let untrustedRepository: LayerLoad?
  }

  private struct LayerOutcome {
    let layer: LayerLoad
    let excludedPlugins: PluginsLoad?
  }

  static func loadRuntime(
    userRoot: URL = HomeFolder.url,
    repositoryPath: String?,
    policyForTarget: (HarnessRepositoryTarget?) -> HarnessExtensionCatalogPolicy
  ) -> HarnessExtensionRuntimeLoadResult {
    let target = repositoryPath.flatMap(HarnessRepositoryTarget.resolve(path:))
    return runtimeResult(
      load(
        userRoot: userRoot, target: target, unresolvedPath: target == nil ? repositoryPath : nil,
        policy: policyForTarget(target), inspects: false))
  }

  /// 事前に解決した対象リポジトリへ固定して読み込む（設定画面の開封時に解決した対象を使い続けるため）。
  static func loadRuntime(
    userRoot: URL = HomeFolder.url,
    repositoryTarget: HarnessRepositoryTarget,
    policy: HarnessExtensionCatalogPolicy
  ) -> HarnessExtensionRuntimeLoadResult {
    runtimeResult(
      load(
        userRoot: userRoot, target: repositoryTarget, unresolvedPath: nil, policy: policy,
        inspects: false))
  }

  static func loadForInspection(
    userRoot: URL = HomeFolder.url,
    repositoryPath: String?,
    policyForTarget: (HarnessRepositoryTarget?) -> HarnessExtensionCatalogPolicy
  ) -> HarnessExtensionCatalog {
    let target = repositoryPath.flatMap(HarnessRepositoryTarget.resolve(path:))
    return HarnessExtensionCatalogResolver.catalog(
      load(
        userRoot: userRoot, target: target, unresolvedPath: target == nil ? repositoryPath : nil,
        policy: policyForTarget(target), inspects: true))
  }

  /// 事前に解決した対象リポジトリへ固定して読み込む（設定画面の開封時に解決した対象を使い続けるため）。
  static func loadForInspection(
    userRoot: URL = HomeFolder.url,
    repositoryTarget: HarnessRepositoryTarget,
    policy: HarnessExtensionCatalogPolicy
  ) -> HarnessExtensionCatalog {
    HarnessExtensionCatalogResolver.catalog(
      load(
        userRoot: userRoot, target: repositoryTarget, unresolvedPath: nil, policy: policy,
        inspects: true))
  }

  /// 対象リポジトリとして解決しないと判定済みのパスで読み込む（親ディレクトリの `.git` へ遡上させない）。リポジトリ層は読込失敗として扱う。
  static func loadForInspection(
    userRoot: URL = HomeFolder.url,
    unresolvedRepositoryPath: String,
    policy: HarnessExtensionCatalogPolicy
  ) -> HarnessExtensionCatalog {
    HarnessExtensionCatalogResolver.catalog(
      load(
        userRoot: userRoot, target: nil, unresolvedPath: unresolvedRepositoryPath, policy: policy,
        inspects: true))
  }

  /// 実行用ビューに入りうる単発と有効プラグインの直下に `hooks.json` が存在しうるかを、本文を読まずに判定する。
  /// 未信頼リポジトリ層には触れない。`false` のとき実行用ビューのフックは必ず空。
  static func hasAnyPotentialHooksManifest(
    userRoot: URL = HomeFolder.url,
    repositoryPath: String?,
    policyForTarget: (HarnessRepositoryTarget?) -> HarnessExtensionCatalogPolicy
  ) -> Bool {
    let target = repositoryPath.flatMap(HarnessRepositoryTarget.resolve(path:))
    let policy = policyForTarget(target)
    let excluded = policy.disabledPlugins
    let user = HarnessExtensionPackageReader.withUserRoot(userRoot) {
      mayHaveHooks($0, excluded: excluded)
    }
    if case .opened(true) = user { return true }
    guard let target, policy.isRepositoryTrusted else { return false }
    let repository = HarnessExtensionPackageReader.withRepositoryRoot(target) {
      mayHaveHooks($0, excluded: excluded)
    }
    if case .opened(true) = repository { return true }
    return false
  }

  /// 層の読込で扱われないもの（開けない層・壊れたプラグイン一覧・不正なプラグイン名）は不在とみなす。
  private static func mayHaveHooks(
    _ reader: HarnessExtensionPackageReader, excluded: Set<String>
  ) -> Bool {
    let fileName = HarnessHooksManifestParser.fileName
    if reader.hasOptionalChild(fileName) { return true }
    let outcome = reader.withSubdirectory("plugins") { pluginsReader -> Bool in
      let scan = pluginsReader.scanContainer(.plugins)
      if scan.incomplete { return true }
      return scan.candidates.contains { candidate in
        guard candidate.prefailure == nil, !excluded.contains(candidate.name),
          HarnessIdentifier.isValidPluginName(candidate.name)
        else { return false }
        let plugin = pluginsReader.withSubdirectory(candidate.name) {
          $0.hasOptionalChild(fileName)
        }
        if case .opened(true) = plugin { return true }
        return false
      }
    }
    if case .opened(true) = outcome { return true }
    return false
  }

  private static func runtimeResult(_ layers: LoadedLayers) -> HarnessExtensionRuntimeLoadResult {
    HarnessExtensionRuntimeLoadResult(
      repositoryTarget: layers.repositoryTarget,
      runtime: HarnessExtensionCatalogResolver.runtimeView(layers))
  }

  /// `unresolvedPath` は対象リポジトリとして解決できなかったパス（リポジトリ層を読込失敗として扱う）。
  private static func load(
    userRoot: URL,
    target: HarnessRepositoryTarget?,
    unresolvedPath: String?,
    policy: HarnessExtensionCatalogPolicy,
    inspects: Bool
  ) -> LoadedLayers {
    let disabled = policy.disabledPlugins
    let user = loadUserLayer(userRoot, excluded: disabled, loadsExcluded: inspects)
    var repository: LayerOutcome?
    var untrustedRepository: LayerLoad?
    if let target {
      if policy.isRepositoryTrusted {
        repository = loadRepositoryLayer(target, excluded: disabled, loadsExcluded: inspects)
      } else if inspects {
        untrustedRepository = loadRepositoryLayer(target, excluded: [], loadsExcluded: false).layer
      }
    } else if let unresolvedPath {
      let failed = LayerLoad.failed(
        source: .repository, path: unresolvedPath,
        diagnostic: .error(.unreadable, "リポジトリパスを解決できません。"))
      repository = LayerOutcome(layer: failed, excludedPlugins: nil)
    }
    return LoadedLayers(
      repositoryTarget: target, policy: policy, user: user.layer, repository: repository?.layer,
      userDisabledPlugins: user.excludedPlugins,
      repositoryDisabledPlugins: repository?.excludedPlugins,
      untrustedRepository: untrustedRepository)
  }

  private static func loadUserLayer(
    _ userRoot: URL, excluded: Set<String>, loadsExcluded: Bool
  ) -> LayerOutcome {
    let path =
      HarnessExtensionPackageReader.validatedUserRootPath(userRoot).map(
        HarnessExtensionPackageReader.canonicalizeResolvedPath) ?? userRoot.absoluteString
    let outcome = HarnessExtensionPackageReader.withUserRoot(userRoot) {
      loadLayerContents($0, excluded: excluded, loadsExcluded: loadsExcluded)
    }
    return unwrap(outcome, source: .user, path: path, loadsExcluded: loadsExcluded)
  }

  private static func loadRepositoryLayer(
    _ target: HarnessRepositoryTarget, excluded: Set<String>, loadsExcluded: Bool
  ) -> LayerOutcome {
    let outcome = HarnessExtensionPackageReader.withRepositoryRoot(target) {
      loadLayerContents($0, excluded: excluded, loadsExcluded: loadsExcluded)
    }
    return unwrap(
      outcome, source: .repository,
      path: HarnessExtensionPackageReader.joinedPath(target.worktreeRoot, ".orbe"),
      loadsExcluded: loadsExcluded)
  }

  private static func unwrap(
    _ outcome: HarnessExtensionPackageReader.Opened<LayerOutcome>,
    source: HarnessRoleSource, path: String, loadsExcluded: Bool
  ) -> LayerOutcome {
    let emptyExcluded = loadsExcluded ? PluginsLoad() : nil
    switch outcome {
    case .opened(let loaded):
      return loaded
    case .absent:
      return LayerOutcome(
        layer: .absent(source: source, path: path), excludedPlugins: emptyExcluded)
    case .failed(let failure):
      let failed = LayerLoad.failed(
        source: source, path: path, diagnostic: .fromConfinement(failure))
      return LayerOutcome(layer: failed, excludedPlugins: emptyExcluded)
    }
  }

  /// 単発（`roles.json` → `mcp.json` → `hooks.json` → `skills/`）、続けて `excluded` 以外のプラグインを層の予算で読み、`loadsExcluded` のときだけ
  /// `excluded` のプラグインを独立した予算で読む。
  private static func loadLayerContents(
    _ reader: HarnessExtensionPackageReader, excluded: Set<String>, loadsExcluded: Bool
  ) -> LayerOutcome {
    var budget = HarnessExtensionPackageReader.LayerBudget()
    var layer = LayerLoad(
      source: reader.source, standalone: loadPackage(reader, plugin: nil, budget: &budget))
    var excludedPlugins = loadsExcluded ? PluginsLoad() : nil
    let pluginsPath = reader.childPath("plugins")
    let outcome = reader.withSubdirectory("plugins") { pluginsReader in
      let scan = pluginsReader.scanContainer(.plugins)
      layer.plugins.isListIncomplete = scan.incomplete
      layer.plugins.diagnostics = scan.diagnostics.map {
        HarnessExtensionLayerDiagnostic(
          source: reader.source, plugin: nil, section: .plugins, path: pluginsPath, diagnostic: $0)
      }
      let partition = Dictionary(grouping: scan.candidates) { excluded.contains($0.name) }
      loadPlugins(
        partition[false] ?? [], from: pluginsReader, into: &layer.plugins, budget: &budget)
      guard loadsExcluded else { return }
      var excludedBudget = HarnessExtensionPackageReader.LayerBudget()
      var loaded = PluginsLoad()
      loadPlugins(
        partition[true] ?? [], from: pluginsReader, into: &loaded, budget: &excludedBudget)
      excludedPlugins = loaded
    }
    if case .failed(let failure) = outcome {
      layer.plugins.isListIncomplete = true
      layer.plugins.diagnostics.append(
        HarnessExtensionLayerDiagnostic(
          source: reader.source, plugin: nil, section: .plugins, path: pluginsPath,
          diagnostic: .fromConfinement(failure)))
    }
    return LayerOutcome(layer: layer, excludedPlugins: excludedPlugins)
  }
}
