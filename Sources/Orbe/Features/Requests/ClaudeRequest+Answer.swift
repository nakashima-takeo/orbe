import Foundation

enum ClaudeChoice: Equatable {
  case allow
  case allowAlways(ClaudePermissionUpdates)
  case reject
  case approveAcceptingEdits
  case approve
  case revise

  var id: String {
    switch self {
    case .allow: "allow_once"
    case .allowAlways: "allow_always"
    case .reject: "reject"
    case .approveAcceptingEdits: "approve_accept_edits"
    case .approve: "approve"
    case .revise: "revise"
    }
  }
}

extension ClaudeRequest {
  private static let rejection = "The user declined this tool use."
  private static let interruption = "The user interrupted."

  var questions: [HarnessUserQuestion]? {
    if case .question(let questions) = content { questions } else { nil }
  }

  var choices: [ClaudeChoice] {
    switch content {
    case .question: []
    case .plan: [.approveAcceptingEdits, .approve, .revise]
    case .permission(let updates?): [.allow, .allowAlways(updates), .reject]
    case .permission(nil): [.allow, .reject]
    }
  }

  // フックが標準出力に書く JSON。
  func output(for decision: OpenRequest.Decision) -> String? {
    guard let decision = hookDecision(for: decision) else { return nil }
    let output = HarnessJSONValue.object([
      "hookSpecificOutput": .object([
        "hookEventName": .string("PermissionRequest"), "decision": .object(decision),
      ])
    ])
    return output.encodeNDJSON().flatMap { String(bytes: $0, encoding: .utf8) }
  }

  private func hookDecision(for decision: OpenRequest.Decision) -> [String: HarnessJSONValue]? {
    switch decision {
    case .choice(.interrupt, _):
      return Self.denial(Self.interruption).merging(["interrupt": .bool(true)]) { $1 }
    case .choice(.claude(let choice), let text): return hookDecision(for: choice, text: text)
    case .choice(.cli, _): return nil
    case .answers(let answers):
      guard let questions else { return nil }
      let answered = zip(questions, answers).map { ($0.question, HarnessJSONValue.string($1)) }
      var input = toolInput
      input["answers"] = .object(Dictionary(answered) { $1 })
      return Self.allowance.merging(["updatedInput": .object(input)]) { $1 }
    }
  }

  private func hookDecision(
    for choice: ClaudeChoice, text: String?
  ) -> [String: HarnessJSONValue] {
    switch choice {
    case .allow: Self.allowance
    case .allowAlways(let updates):
      Self.allowance.merging(["updatedPermissions": updates.suggestions]) { $1 }
    case .reject: Self.denial(Self.rejection)
    case .approveAcceptingEdits: approval(mode: "acceptEdits")
    case .approve: approval(mode: "default")
    case .revise: Self.denial(text ?? Self.rejection)
    }
  }

  private static let allowance: [String: HarnessJSONValue] = ["behavior": .string("allow")]

  private static func denial(_ message: String) -> [String: HarnessJSONValue] {
    ["behavior": .string("deny"), "message": .string(message)]
  }

  // 計画の前のモードへ戻る動きに頼ると、編集ごとの確認にならないことがある。
  private func approval(mode: String) -> [String: HarnessJSONValue] {
    Self.allowance.merging([
      "updatedInput": .object(toolInput),
      "updatedPermissions": .array([
        .object([
          "type": .string("setMode"), "mode": .string(mode), "destination": .string("session"),
        ])
      ]),
    ]) { $1 }
  }
}
