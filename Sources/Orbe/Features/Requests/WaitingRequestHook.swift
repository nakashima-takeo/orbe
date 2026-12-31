import Foundation

// 確認の答えを待って、control.sock につながっているフック。
struct WaitingRequestHook {
  enum Outcome: Sendable {
    case output(String)
    case released
    case disconnected
  }

  let connection: UUID
  let request: ClaudeRequest
  let resume: (Outcome) -> Void
}
