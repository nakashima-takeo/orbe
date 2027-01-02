import Foundation
import OrbeRemoteWire

extension ControlServer {
  static func getRequest(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    target.controlRequest(id: try p.string("requestId")).flatMap(object)
  }

  func answerRequest(caller: RemoteCaller, id: Any?, params: ControlParams, conn: Connection) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let answer = try params.requestAnswer()
        return try self.requireTarget(for: .device(caller))
          .controlAnswerRequest(answer, from: caller.deviceKey).flatMap(Self.object)
      } catch {
        return .failure(error)
      }
    }
  }

  func awaitRequestAnswer(id: Any?, params: ControlParams, conn: Connection) {
    let peer = conn.peer
    conn.answer(id: id) {
      do throws(ControlError) {
        let requestId = try params.string("requestId")
        let input = HarnessJSONValue.fromFoundation(try params.value("input"))
        let currentText = try params.optionalString("currentText")
        let target = try self.requireTarget(for: peer)
        let unanswered: Result<Any, ControlError> = .success([String: Any]())
        guard self.remoteAccess?.acceptsAnswers == true else { return unanswered }
        guard let request = await Self.claudeRequest(input, currentText: currentText) else {
          target.controlShowRequest(id: requestId)
          return unanswered
        }
        switch await target.controlAwaitRequestAnswer(request, id: requestId) {
        case .output(let output): return .success(["output": output])
        case .released: return unanswered
        case .disconnected:
          if conn.hasPeerLeft { target.controlEndRequest(id: requestId) }
          return unanswered
        }
      } catch {
        return .failure(error)
      }
    }
  }

  // 差分の計算で、main を止めない。
  private static func claudeRequest(
    _ input: HarnessJSONValue, currentText: String?
  ) async -> ClaudeRequest? {
    ClaudeRequest(input: input, currentText: currentText)
  }
}

extension ControlParams {
  fileprivate func requestAnswer() throws(ControlError) -> RemoteRequestAnswer {
    for (index, answer) in (try optionalObjects("answers") ?? []).enumerated() {
      _ = try ControlParams(
        answer, accepting: ["questionId": .string, "optionIds": .strings, "text": .string],
        prefix: "answers[\(index)].")
    }
    return try decoded(RemoteRequestAnswer.self)
  }
}
