import Foundation

/// `mcp.json` の stdio `command` の解決形。
enum HarnessExtensionMCPCommand: Equatable, Sendable {
  /// パッケージ境界内で検証済みの起動パス（最終成分のシンボリックリンク名を保持する）と記述どおりの値。
  case packageRelative(resolvedPath: String, raw: String)
  case absolutePath(String)
  /// 接続準備時に子プロセスの実行環境の `PATH` で絶対パスへ解決する。
  case bareCommand(String)
}

enum HarnessExtensionMCPTransport: Equatable, Sendable {
  case stdio(
    command: HarnessExtensionMCPCommand, args: [String], env: [HarnessACPMCPServer.EnvEntry])
  /// Streamable HTTP。
  case http(url: String, headers: [HarnessACPMCPServer.HTTPHeader])
}

/// `mcp.json` のサーバー定義 1 件。`invalid` のとき `transport` は `nil`。
struct HarnessExtensionMCPServer: Equatable, Sendable {
  let name: String
  let source: HarnessRoleSource
  let plugin: String?
  /// パッケージの正準ルート（`${PLUGIN_ROOT}` の展開値と stdio の環境変数 `PLUGIN_ROOT`）。
  let pluginRootPath: String
  let transport: HarnessExtensionMCPTransport?
  let validity: HarnessExtensionValidity
  let diagnostics: [HarnessExtensionDiagnostic]
}

/// 設定確認用の MCP サーバー要素（単発・プラグイン共通）。`isConflicted` は異なる供給源と同名のため接続しないか。
struct HarnessExtensionMCPServerEntry: Equatable, Sendable {
  let server: HarnessExtensionMCPServer
  let isActive: Bool
  let overrideStatus: HarnessExtensionOverrideStatus
  let isConflicted: Bool
}

/// MCP サーバーの供給源（`plugin` が `nil` のときは 2 層合成後の単発）。
struct HarnessExtensionMCPSource: Equatable, Hashable, Sendable {
  let source: HarnessRoleSource
  let plugin: String?
}

/// 異なる供給源が同名の MCP サーバーを定義した衝突。衝突した定義はいずれも接続しない。
struct HarnessExtensionMCPCollision: Equatable, Sendable {
  let serverName: String
  /// 単発を先頭に、続けてプラグイン名の生 UTF-8 昇順。
  let sources: [HarnessExtensionMCPSource]
  let diagnostic: HarnessExtensionDiagnostic
}

/// 実行用ビューに残る外部 MCP サーバー（2 層合成と衝突除外を経た有効な定義）。
struct HarnessExtensionRuntimeMCPServer: Equatable, Sendable {
  let name: String
  let origin: HarnessExtensionMCPSource
  let pluginRootPath: String
  let transport: HarnessExtensionMCPTransport
}
