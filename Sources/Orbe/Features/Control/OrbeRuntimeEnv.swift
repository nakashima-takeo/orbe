import Foundation

/// Orbe runtime 契約の環境変数。タブが materialize 開始時に surface の起動 env へ注入し、
/// 同梱 CLI（bare `orb`）・エージェント hook（シム → orbe-report）・MCP シム（→ orbe-mcp）・zsh 補完が読む。
/// hook はこれらが無ければ no-op。
///
/// このうち ORBE_SOCK と PATH は「どの Orbe に繋ぐか」を表す接続情報で、タブに属さない。ハーネスの CLI とジョブの
/// コマンドへは、接続情報だけを渡す（`injectConnection`）。会話の状態は Orbe が CLI との接続から直接受け取り、
/// ハーネスタブ宛ての hook の報告（`report_agent`）は拒否するので、残りは要らない。
///
/// - ORBE_TAB: 報告元のタブ。
/// - ORBE_BUNDLE_ID: このビルドのチャネル identity。シムが他チャネルの plugin から来た
///   呼び出しを落とすのに使う（`.app` でなくても常に名乗る。同梱 binary が無ければシムが先に no-op）。
/// - ORBE_REPORT_BIN: 同梱の状態報告 binary（`orbe-report`）の絶対パス（`swift run` では未解決→未設定＝no-op）。
/// - ORBE_MCP_BIN: 同梱 MCP ブリッジ（`orbe-mcp`）の絶対パス。プラグインの MCP シムが exec する
///   （`swift run` では未設定＝シムは空サーバーになる）。
/// - ORBE_SOCK: このインスタンスの制御 socket。
/// - PATH: 同梱 CLI（bare `orb`）の bin/ を前置。衝突は改名で解消済みゆえ順序非依存で解決する。
///
/// PATH 以外の注入（`Marker`）は、注入する集合と起動時に外す集合（`markerNames`）が同じ定義から出る。
/// Orbe 自身はこれらを読まないので、別の Orbe のタブから起動されたときは自分の環境から外す（`main.swift`）——
/// 残すと git の hook・エディタなど全ての子が親のタブを名乗る。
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

  /// シェル統合の機能一覧。libghostty は有効な機能が 1 つも無いとこの変数を設定しないので、起動時に空にしないと、
  /// 親のタブの値がそのままタブへ渡って Orbe の既定（`orbe-defaults.conf` の `shell-integration-features`）に勝つ。
  /// 継いでいないときも空の値を設定するのは、この変数が無いと同梱の nushell 統合が `ssh` と `sudo` をエラーにするため。
  static let shellFeaturesName = "GHOSTTY_SHELL_FEATURES"

  /// PATH から Orbe の GUI 本体のディレクトリを除く。親のタブから継いだ PATH に残っていると、大文字小文字を区別しない
  /// ファイルシステムではタブの `orbe` が GUI 本体 `Orbe` に解決される。
  static func removingGUIDirectories(from path: String) -> String {
    path.split(separator: ":", omittingEmptySubsequences: false)
      .filter { !isGUIDirectory(String($0)) }
      .joined(separator: ":")
  }

  /// Orbe の GUI 本体のディレクトリか。本番 / Dev / 旧版を問わず、`.app/Contents/MacOS` の形をしていて実行可能な
  /// `Orbe` を持つ dir がそれ。`.app` の中に限るのは、限らないと利用者の `~/bin/orbe` も `Orbe` に一致し、`~/bin` ごと
  /// 外れるため。
  private static func isGUIDirectory(_ path: String) -> Bool {
    let directory = URL(fileURLWithPath: path)
    let tail = directory.pathComponents.suffix(3)
    guard tail.count == 3, tail.first?.hasSuffix(".app") == true,
      tail.dropFirst().elementsEqual(["Contents", "MacOS"])
    else { return false }
    return FileManager.default.isExecutableFile(
      atPath: directory.appendingPathComponent("Orbe").path)
  }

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
    injectConnection(into: &env)
    for (marker, value) in tabMarkers(tabId: tabId) { env[marker.rawValue] = value }
  }

  /// この Orbe への接続情報（同梱 `bin/` の PATH 前置と制御 socket）だけを注入する。
  static func injectConnection(into env: inout [String: String]) {
    prependBundledBin(to: &env)
    if let sock = controlSocketPath { env[Marker.sock.rawValue] = sock }
  }

  /// この Orbe の制御 socket の絶対パス。制御 API が無効なら nil。
  static var controlSocketPath: String? {
    let sock = ControlServer.shared.socketPath
    return sock.isEmpty ? nil : sock
  }

  /// 接続情報のほかにタブ `tabId` へ注入する印。値の無いもの（`swift run` の同梱 binary 等）は含めない。
  private static func tabMarkers(tabId: Int) -> [Marker: String] {
    var markers: [Marker: String] = [.tab: String(tabId), .bundleId: StateDir.channelBundleId]
    if let bin = reportBinaryPath { markers[.reportBin] = bin }
    if let bin = mcpBinaryPath { markers[.mcpBin] = bin }
    return markers
  }
}
