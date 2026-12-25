import Darwin
import Foundation
import OrbeControlClient
import OrbePaths

// Orbe 自身を構成・操作する CLI（config / ws / tab / agent / session / wait / harness / job / calendar）。
// control.sock（改行区切り JSON-RPC 2.0）へ 1 リクエスト 1 接続で直接送る薄いクライアント。GUI 本体と同じ制御契約面を叩く。socket 解決は
// OrbePaths.controlSocketPath()（ORBE_STATE_DIR 直下・最優先 → ORBE_SOCK → Apple 規定の既定パス）に
// 一本化し、GUI 本体・mcp と同一実装を共有する。
// .app 同梱時は Contents/Resources/bin/orb へ改名され、タブの PATH で bare `orb` に解決する。
// 引数パース・出力・サブコマンドは Support.swift / JobControl.swift / `Commands+<ドメイン>.swift`（手書き）。

// MARK: - socket 解決（OrbePaths に委譲）

let socketPath: String = OrbePaths.controlSocketPath() ?? ""

// MARK: - control.sock クライアント（1 リクエスト 1 接続・同期）

enum RPCResult<Value> {
  case ok(Value)
  case rpcError(code: Int, message: String)
  case transport(String)  // 接続不可・framing 異常等（Orbe 未起動 or タブ外）
}

func controlRequest(method: String, params: [String: Any]) -> RPCResult<Any> {
  let req: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": method, "params": params]
  guard let data = try? JSONSerialization.data(withJSONObject: req) else {
    return .transport("request encode failed")
  }
  let line: Data
  do {
    line = try ControlClient.exchange(data, withSocketAt: socketPath)
  } catch { return .transport(error.message) }
  guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
    return .transport("invalid response")
  }
  if let err = obj["error"] as? [String: Any] {
    return .rpcError(
      code: err["code"] as? Int ?? -32000, message: err["message"] as? String ?? "control error")
  }
  return .ok(obj["result"] ?? [:])
}

// MARK: - ディスパッチ

var args = Array(CommandLine.arguments.dropFirst())
// --json はどこに何度現れてもよい共通フラグ。全て抜き取り、残りを位置引数として扱う
// （1 個だけ抜くと、`orb --json` を包んだラッパ越しの再指定が位置引数に落ちてコマンド名になる）。
while let i = args.firstIndex(of: "--json") {
  wantJSON = true
  args.remove(at: i)
}

if args.isEmpty {
  print(topUsage)
  exit(2)
}

switch args[0] {
case "--help", "-h":
  print(topUsage)
  exit(0)
case "config":
  runConfig(Array(args.dropFirst()))
case "ws":
  runWorkspace(Array(args.dropFirst()))
case "tab":
  runTab(Array(args.dropFirst()))
case "agent":
  runAgent(Array(args.dropFirst()))
case "session":
  runSession(Array(args.dropFirst()))
case "wait":
  runWait(Array(args.dropFirst()))
case "harness":
  runHarness(Array(args.dropFirst()))
case "job":
  runJob(Array(args.dropFirst()))
case "calendar":
  runCalendar(Array(args.dropFirst()))
default:
  usageDie("unknown command: \(args[0])")
}
