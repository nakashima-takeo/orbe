import Foundation

/// Orbe runtime 契約の環境変数。タブが materialize 開始時に surface の起動 env へ注入し、
/// 同梱 CLI（bare `orb`）・エージェント hook（シム → orbe-report）・MCP シム（→ orbe-mcp）・zsh 補完が読む。
/// hook はこれらが無ければ no-op。
/// - ORBE_TAB: 報告元のタブ。
/// - ORBE_BUNDLE_ID: このビルドのチャネル identity。シムが他チャネルの plugin から来た
///   呼び出しを落とすのに使う（`.app` でなくても常に名乗る。同梱 binary が無ければシムが先に no-op）。
/// - ORBE_REPORT_BIN: 同梱の状態報告 binary（`orbe-report`）の絶対パス（`swift run` では未解決→未設定＝no-op）。
/// - ORBE_MCP_BIN: 同梱 MCP ブリッジ（`orbe-mcp`）の絶対パス。プラグインの MCP シムが exec する
///   （`swift run` では未設定＝シムは空サーバーになる）。
/// - ORBE_SOCK: このインスタンスの制御 socket。
/// - PATH: 同梱 CLI（bare `orb`）の bin/ を前置。衝突は改名で解消済みゆえ順序非依存で解決する。
///
/// PATH 以外の注入（`Marker`）はタブの印で、注入する集合と起動時に外す集合（`markerNames`）は同じ定義から出る。
/// Orbe 自身はこれらを読まないので、別の Orbe のタブから起動されたときは自分の環境から外す（`main.swift`）——
/// 残すと git の hook・エディタ・裏の agent など全ての子が親のタブを名乗る。
enum OrbeRuntimeEnv {
  enum Marker: String, CaseIterable {
    case tab = "ORBE_TAB"
    case bundleId = "ORBE_BUNDLE_ID"
    case reportBin = "ORBE_REPORT_BIN"
    case mcpBin = "ORBE_MCP_BIN"
    case sock = "ORBE_SOCK"
  }

  static var markerNames: [String] { Marker.allCases.map(\.rawValue) }

  /// 親エージェントセッションから継承されると子セッション誤判定や履歴欠落を起こす環境変数。
  static let inheritedSessionMarkers = [
    "CLAUDECODE",
    "CLAUDE_CODE_CHILD_SESSION",
    "CLAUDE_CODE_SESSION_ID",
    "CLAUDE_CODE_ENTRYPOINT",
    "CLAUDE_EFFORT",
    "AI_AGENT",
  ]

  /// `.app` 同梱の状態報告 binary（`<bundle>/Contents/Resources/bin/orbe-report`）の絶対パス。
  /// `swift run`（バンドル無し）では nil → env 未注入で hook が no-op。
  static var reportBinaryPath: String? { bundledExecutable("orbe-report") }

  /// `.app` 同梱の MCP ブリッジ（`<bundle>/Contents/Resources/bin/orbe-mcp`）の絶対パス。
  /// `swift run`（バンドル無し）では nil → env 未注入でシムが空サーバーになる。
  static var mcpBinaryPath: String? { bundledExecutable("orbe-mcp") }

  private static func bundledExecutable(_ name: String) -> String? {
    guard let resources = BundledResources.root else { return nil }
    let path = resources.appendingPathComponent("bin/\(name)").path
    return FileManager.default.isExecutableFile(atPath: path) ? path : nil
  }

  /// `.app` 同梱 CLI（`<bundle>/Contents/Resources/bin`。bare `orb` を含む）のディレクトリ。
  /// `swift run`（バンドル無し）では nil → PATH 注入なし。
  static var bundledBinDir: String? {
    guard let resources = BundledResources.root else { return nil }
    let path = resources.appendingPathComponent("bin").path
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
      return nil
    }
    return path
  }

  /// 同梱 CLI（bare `orb`）を解決させるため bin/ を PATH 先頭へ前置する。既存 PATH（agent タブは
  /// initialEnv の login PATH・その他は本プロセスの PATH）を保持して前置だけ行う（login シェルの
  /// path_helper 越しでも bin/ が残る）。バンドル無し（swift run）では no-op。
  static func prependBundledBin(to env: inout [String: String]) {
    guard let binDir = bundledBinDir else { return }
    let base = env["PATH"] ?? ProcessInfo.processInfo.environment["PATH"] ?? ""
    env["PATH"] = base.isEmpty ? binDir : "\(binDir):\(base)"
  }

  static func inject(into env: inout [String: String], tabId: Int) {
    prependBundledBin(to: &env)
    for (marker, value) in markers(tabId: tabId) { env[marker.rawValue] = value }
  }

  /// タブ `tabId` へ注入する印。値の無いもの（`swift run` の同梱 binary 等）は含めない。
  private static func markers(tabId: Int) -> [Marker: String] {
    var markers: [Marker: String] = [.tab: String(tabId), .bundleId: StateDir.channelBundleId]
    if let bin = reportBinaryPath { markers[.reportBin] = bin }
    if let bin = mcpBinaryPath { markers[.mcpBin] = bin }
    let sock = ControlServer.shared.socketPath
    if !sock.isEmpty { markers[.sock] = sock }
    return markers
  }
}
