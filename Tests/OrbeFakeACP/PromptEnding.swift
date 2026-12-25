import Foundation

enum PromptEnding {
  case stop(String)
  case error(code: Int, message: String, data: Any?)
}

func decodeJSONString(_ literal: String) -> String {
  guard let data = literal.data(using: .utf8),
    let text = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
      as? String
  else { return literal }
  return text
}

func promptError(_ rest: String) -> PromptEnding {
  let (head, tail) = splitHeadAndTail(rest)
  let data = tail.data(using: .utf8).flatMap {
    try? JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed])
  }
  return .error(code: Int(head) ?? -32603, message: "prompt failed", data: data)
}
