import Foundation

/// 外部 MCP サーバーの合成。サーバー名はプラグイン修飾を持たない単一の名前空間のため、単発の 2 層上書きと
/// プラグインの丸ごと置換の後に、異なる供給源（単発・各プラグイン）間の同名を衝突として双方とも除外する。
extension HarnessExtensionCatalogResolver {
  struct MCPResolution: Equatable, Sendable {
    /// サーバー名の生 UTF-8 昇順。
    let servers: [HarnessExtensionRuntimeMCPServer]
    let collisions: [HarnessExtensionMCPCollision]

    var collidedNames: Set<String> { Set(collisions.map(\.serverName)) }
  }

  /// 第 1 フェーズの読込結果だけから求める（実行用ビューと全件ビューが同じ結果を共有する）。
  static func resolveMCP(_ layers: LoadedLayers) -> MCPResolution {
    var candidates = standaloneMCPServers(
      user: layers.user.standalone, repository: layers.repository?.standalone)
    for (package, _) in activePluginPackages(layers) {
      candidates += package.mcpServers.compactMap(runtimeMCPServer)
    }
    let grouped = Dictionary(grouping: candidates, by: \.name)
    var servers: [HarnessExtensionRuntimeMCPServer] = []
    var collisions: [HarnessExtensionMCPCollision] = []
    for name in grouped.keys.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
      guard let group = grouped[name] else { continue }
      guard group.count > 1 else {
        servers += group
        continue
      }
      collisions.append(collision(name, sources: group.map(\.origin)))
    }
    return MCPResolution(servers: servers, collisions: collisions)
  }

  /// 単発の設定確認用要素。2 層関係は単発スキル・役割と同じ規則で、衝突した実行対象は `isConflicted` になる。
  static func standaloneMCPEntries(
    _ package: HarnessExtensionPackage, counterpart: HarnessExtensionPackage?, isTrusted: Bool,
    collided: Set<String>
  ) -> [HarnessExtensionMCPServerEntry] {
    package.mcpServers.map { server in
      let other = counterpart?.mcpServers.first { $0.name == server.name }
      let (status, isActive) = standaloneRelation(
        validity: server.validity, otherValidity: other?.validity,
        isRepository: package.source == .repository, isTrusted: isTrusted)
      let isConflicted = isActive && collided.contains(server.name)
      return HarnessExtensionMCPServerEntry(
        server: server, isActive: isActive && !isConflicted, overrideStatus: status,
        isConflicted: isConflicted)
    }
  }

  /// プラグインの設定確認用要素。2 層関係はプラグインのものを引き継ぐ。
  static func pluginMCPEntries(
    _ plugin: HarnessExtensionPlugin, isActive: Bool,
    overrideStatus: HarnessExtensionOverrideStatus, collided: Set<String>
  ) -> [HarnessExtensionMCPServerEntry] {
    (plugin.package?.mcpServers ?? []).map { server in
      let isCandidate = isActive && server.validity == .valid
      let isConflicted = isCandidate && collided.contains(server.name)
      return HarnessExtensionMCPServerEntry(
        server: server, isActive: isCandidate && !isConflicted, overrideStatus: overrideStatus,
        isConflicted: isConflicted)
    }
  }

  /// 信頼済みリポジトリ層の有効な単発定義だけが同名のユーザー層定義を上書きする（破損時はユーザー層を残す）。
  private static func standaloneMCPServers(
    user: HarnessExtensionPackage, repository: HarnessExtensionPackage?
  ) -> [HarnessExtensionRuntimeMCPServer] {
    let fromRepository = (repository?.mcpServers ?? []).compactMap(runtimeMCPServer)
    let overridden = Set(fromRepository.map(\.name))
    return fromRepository
      + user.mcpServers.filter { !overridden.contains($0.name) }.compactMap(runtimeMCPServer)
  }

  private static func runtimeMCPServer(
    _ server: HarnessExtensionMCPServer
  ) -> HarnessExtensionRuntimeMCPServer? {
    guard server.validity == .valid, let transport = server.transport else { return nil }
    return HarnessExtensionRuntimeMCPServer(
      name: server.name,
      origin: HarnessExtensionMCPSource(source: server.source, plugin: server.plugin),
      pluginRootPath: server.pluginRootPath, transport: transport)
  }

  private static func collision(
    _ name: String, sources: [HarnessExtensionMCPSource]
  ) -> HarnessExtensionMCPCollision {
    let ordered = sources.sorted { lhs, rhs in
      switch (lhs.plugin, rhs.plugin) {
      case (nil, _): return rhs.plugin != nil
      case (_, nil): return false
      case (let left?, let right?): return left.utf8.lexicographicallyPrecedes(right.utf8)
      }
    }
    let labels = ordered.map { origin in
      let layer = HarnessExtensionRuntimeView.layerName(origin.source)
      guard let plugin = origin.plugin else { return "\(layer)の単発" }
      return "\(layer)のプラグイン「\(HarnessExtensionDiagnostic.safeLabel(plugin))」"
    }
    let label = HarnessExtensionDiagnostic.safeLabel(name)
    return HarnessExtensionMCPCollision(
      serverName: name, sources: ordered,
      diagnostic: .error(
        .mcpServerNameCollision(name),
        "MCP サーバー名「\(label)」が複数の供給源（\(labels.joined(separator: "、"))）で定義されているため、いずれも接続しません。"
      ))
  }
}

extension HarnessExtensionRuntimeView {
  private static let pluginRootEnvironmentName = "PLUGIN_ROOT"

  /// 裸コマンドを `searchPATH`（子プロセスの実行環境の `PATH`）で絶対パスへ解決し、ACP へ送る定義を組み立てる。
  /// 解決できない裸コマンドは送らず除外として返す。stdio の `env` は定義中の `PLUGIN_ROOT` を除き、
  /// 末尾へパッケージの正準ルートを値とする `PLUGIN_ROOT` を加える。
  func resolveMCPServers(searchPATH: String?) -> HarnessResolvedMCPServers {
    var servers: [HarnessACPMCPServer] = []
    var excluded: [HarnessExcludedMCPServer] = []
    for server in mcpServers {
      switch server.transport {
      case .stdio(let command, let args, let env):
        let executable: String?
        switch command {
        case .packageRelative(let resolvedPath, _): executable = resolvedPath
        case .absolutePath(let path): executable = path
        case .bareCommand(let name):
          executable = HarnessProcess.resolveExecutable(name, path: searchPATH)
        }
        guard let executable else {
          excluded.append(HarnessExcludedMCPServer(name: server.name, reason: .commandNotFound))
          continue
        }
        let pluginRoot = HarnessACPMCPServer.EnvEntry(
          name: Self.pluginRootEnvironmentName, value: server.pluginRootPath)
        servers.append(
          HarnessACPMCPServer(
            name: server.name, command: executable, args: args,
            env: env.filter { $0.name != pluginRoot.name } + [pluginRoot]))
      case .http(let url, let headers):
        servers.append(.http(name: server.name, url: url, headers: headers))
      }
    }
    return HarnessResolvedMCPServers(servers: servers, excluded: excluded)
  }
}
