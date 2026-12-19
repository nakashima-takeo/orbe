import Foundation

/// プロンプト 1 回の終わり方（`stopReason` 付きの応答か、JSON-RPC エラー）。
enum PromptEnding {
  case stop(String)
  case error(code: Int, message: String, data: Any?)
}

/// `!say-json <JSON 文字列リテラル>`。改行など 1 行に書けない文字を含むチャンクを送る。
func decodeJSONString(_ literal: String) -> String {
  guard let data = literal.data(using: .utf8),
    let text = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
      as? String
  else { return literal }
  return text
}

/// `!prompt-error <code> [data JSON]`。プロンプトを JSON-RPC エラーで終える。
/// `!prompt-error-on <cli>/<model> <code> [data JSON]` は、その CLI・モデルの接続のときだけ同じく終える。
func promptError(_ rest: String) -> PromptEnding {
  let (head, tail) = splitHeadAndTail(rest)
  let data = tail.data(using: .utf8).flatMap {
    try? JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed])
  }
  return .error(code: Int(head) ?? -32603, message: "prompt failed", data: data)
}
