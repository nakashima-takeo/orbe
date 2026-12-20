import Foundation

/// ハーネス設定の書き込み先。`workspace` の `nil` はアクティブな workspace。
enum HarnessControlScope: Equatable {
  case global
  case workspace(UUID?)
}

/// ハーネスの統一カタログと設定 DB の 8 動詞の domain 操作（`ControlTarget` の一部。main スレッドでのみ呼ぶ）。socket 専用で
/// `orbe-mcp` には出さず、リポジトリの信頼を付与する動詞は持たない。
///
/// 読取の 4 動詞は `workspaceId`（設定の上書きを重ねる workspace。省略はアクティブ WS）と `dir`（リポジトリを探すパス。
/// 省略は対象 workspace の rootPath）を独立に受ける。明示の `dir` が実在ディレクトリでなければ -32602、知らない workspace は
/// -32004、設定 DB を使えなければ -32000（`harness_status` だけは理由を添えて成功する）。
protocol ControlHarnessTarget: AnyObject {
  func controlHarnessStatus(workspaceId: UUID?, dir: String?) -> Result<Any, ControlError>
  func controlHarnessPluginList(workspaceId: UUID?, dir: String?) -> Result<Any, ControlError>
  /// プラグインの有効／無効を書く（harness_plugin_set）。`.clear` はグローバルなら有効へ戻し、workspace なら上書きを外す。
  func controlHarnessPluginSet(
    plugin: String, enabled: ClearableValue<Bool>, scope: HarnessControlScope
  ) -> Result<Any, ControlError>
  func controlHarnessRoleList(workspaceId: UUID?, dir: String?) -> Result<Any, ControlError>
  func controlHarnessPriorityList(workspaceId: UUID?, dir: String?) -> Result<Any, ControlError>
  /// 全体（`role == nil`）または役割の優先順を書く（harness_priority_set）。`.clear` はその層の設定を外す。
  func controlHarnessPrioritySet(
    role: String?, chain: ClearableValue<[HarnessFallbackCandidate]>, scope: HarnessControlScope
  ) -> Result<Any, ControlError>
  func controlHarnessTrustList() -> Result<Any, ControlError>
  /// 信頼を取り消す（harness_trust_revoke）。取り消す信頼が無ければ `revoked: false` で成功する。取り消したあとも
  /// `path` の実在ディレクトリに別スコープの信頼が効いていれば、そのスコープを `stillTrustedScope` に添える。
  func controlHarnessTrustRevoke(path: String, kind: HarnessRepositoryScopeKind?)
    -> Result<Any, ControlError>
}

/// ハーネスの 8 動詞。ハンドラは全引数の型を先に読み、必須・語彙・識別子・絶対パスの字句（違反は -32602）までを検証して、
/// 型の決まった値だけを target へ渡す。ディレクトリの実在・workspace の解決・終了中・設定 DB は target が決める。
extension ControlServer {
  static func harnessStatus(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    let (workspaceId, dir) = try p.harnessInspectionTarget()
    return target.controlHarnessStatus(workspaceId: workspaceId, dir: dir)
  }

  static func harnessPluginList(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    let (workspaceId, dir) = try p.harnessInspectionTarget()
    return target.controlHarnessPluginList(workspaceId: workspaceId, dir: dir)
  }

  static func harnessRoleList(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    let (workspaceId, dir) = try p.harnessInspectionTarget()
    return target.controlHarnessRoleList(workspaceId: workspaceId, dir: dir)
  }

  static func harnessPriorityList(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    let (workspaceId, dir) = try p.harnessInspectionTarget()
    return target.controlHarnessPriorityList(workspaceId: workspaceId, dir: dir)
  }

  static func harnessPluginSet(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    let plugin = try p.optionalString("plugin")
    let enabled = try p.clearableBool("enabled")
    let scope = try p.optionalString("scope")
    let workspaceId = try p.optionalWorkspaceId()
    guard let plugin else { throw p.missing("plugin") }
    guard let enabled else { throw p.missing("enabled") }
    let resolved = try p.harnessScope(scope, workspaceId: workspaceId)
    guard HarnessIdentifier.isValidPluginName(plugin) else {
      throw p.invalidIdentifier("plugin", plugin)
    }
    return target.controlHarnessPluginSet(plugin: plugin, enabled: enabled, scope: resolved)
  }

  static func harnessPrioritySet(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    let role = try p.optionalString("role")
    let chain = try p.clearableObjects("chain")
    let scope = try p.optionalString("scope")
    let workspaceId = try p.optionalWorkspaceId()
    guard let chain else { throw p.missing("chain") }
    let resolved = try p.harnessScope(scope, workspaceId: workspaceId)
    if let role, !HarnessIdentifier.isValidRoleName(role) {
      throw p.invalidIdentifier("role", role)
    }
    return target.controlHarnessPrioritySet(
      role: role, chain: try p.fallbackChain(chain), scope: resolved)
  }

  static func harnessTrustList(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    target.controlHarnessTrustList()
  }

  static func harnessTrustRevoke(_ target: ControlHarnessTarget, _ p: ControlParams)
    throws(ControlError) -> Result<Any, ControlError>
  {
    let path = try p.optionalString("path")
    let kind = try p.optionalString("kind")
    guard let path else { throw p.missing("path") }
    guard Self.isAbsolutePathText(path) else {
      throw p.invalid("path", "must be an absolute path")
    }
    var scopeKind: HarnessRepositoryScopeKind?
    if let kind {
      guard let parsed = HarnessRepositoryScopeKind(rawValue: kind) else {
        throw p.invalid("kind", "pass git or directory")
      }
      scopeKind = parsed
    }
    return target.controlHarnessTrustRevoke(path: path, kind: scopeKind)
  }

  /// `/` で始まり、制御文字（U+0000〜U+001F・U+007F）を含まない。ファイルシステムには触れない。
  static func isAbsolutePathText(_ text: String) -> Bool {
    text.utf8.first == 0x2F
      && !text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
  }
}

extension ControlParams {
  /// 読取 4 動詞の `workspaceId` と `dir`。`dir` は絶対パスの字句だけを検証する。
  fileprivate func harnessInspectionTarget() throws(ControlError) -> (UUID?, String?) {
    let workspaceId = try optionalWorkspaceId()
    let dir = try optionalString("dir")
    if let dir, !ControlServer.isAbsolutePathText(dir) {
      throw invalid("dir", "must be an absolute path")
    }
    return (workspaceId, dir)
  }

  fileprivate func harnessScope(_ raw: String?, workspaceId: UUID?) throws(ControlError)
    -> HarnessControlScope
  {
    switch raw {
    case nil: throw missing("scope")
    case "global":
      guard workspaceId == nil else {
        throw invalid("workspaceId", "scope global takes no workspaceId")
      }
      return .global
    case "workspace": return .workspace(workspaceId)
    default: throw invalid("scope", "pass global or workspace")
    }
  }

  fileprivate func invalidIdentifier(_ key: String, _ raw: String) -> ControlError {
    let label = HarnessTextSanitizer.sanitizeTitle(raw, limit: 120)
    return label.isEmpty ? invalid(key) : invalid(key, label)
  }

  /// 優先順の候補列（`[{cli, model}]`、64 件まで、重複なし）。`null` はその層の設定を外す。
  fileprivate func fallbackChain(_ raw: ClearableValue<[[String: Any]]>) throws(ControlError)
    -> ClearableValue<[HarnessFallbackCandidate]>
  {
    guard case .set(let items) = raw else { return .clear }
    guard items.count <= HarnessFallbackCandidate.maxChainCount else {
      throw invalid(
        "chain", "at most \(HarnessFallbackCandidate.maxChainCount) candidates allowed")
    }
    var chain: [HarnessFallbackCandidate] = []
    for (index, item) in items.enumerated() {
      let fields = try ControlParams(
        item, accepting: ["cli": .string, "model": .string], prefix: "chain[\(index)].")
      let cli = try fields.string("cli")
      let model = try fields.string("model")
      guard let kind = HarnessAgentKind(rawValue: cli) else {
        throw fields.invalid("cli", "pass claude, codex, or agy")
      }
      guard HarnessIdentifier.isValidModelName(model) else { throw fields.invalid("model") }
      let candidate = HarnessFallbackCandidate(kind: kind, model: model)
      guard !chain.contains(candidate) else {
        throw invalid("chain", "duplicate candidate \(cli):\(model)")
      }
      chain.append(candidate)
    }
    return .set(chain)
  }
}
