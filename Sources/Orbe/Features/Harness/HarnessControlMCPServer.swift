import Foundation

/// 会話を動かしている Orbe の制御 API を、会話の CLI へ公開する MCP サーバー（同梱 `orbe-mcp`）の定義。
/// `orbeharness` と違って自動許可せず、ツールの実行は会話の承認ポリシーに従う。
enum HarnessControlMCPServer {
  static let serverName = "orbecontrol"

  /// 接続先の制御 socket。接続先を持たない `orbe-mcp` は既定のパスの Orbe へ繋がるため、`nil` ならサーバーを会話へ
  /// 送らず、システムプロンプトでも案内しない。
  static var socketPath: String? { OrbeRuntimeEnv.controlSocketPath }

  /// 接続先は `env` で明示する。codex は MCP サーバーへ CLI の環境をほとんど渡さないため。
  static func spec(bridgeBinaryPath: String) -> HarnessACPMCPServer? {
    socketPath.map {
      HarnessACPMCPServer(
        name: serverName, command: bridgeBinaryPath, args: [],
        env: [.init(name: OrbeRuntimeEnv.Marker.sock.rawValue, value: $0)])
    }
  }
}
