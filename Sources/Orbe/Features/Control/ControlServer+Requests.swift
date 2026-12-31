import Foundation
import OrbeRemoteWire

extension ControlServer {
  static func getRequest(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    target.controlRequest(id: try p.string("requestId")).flatMap(object)
  }

  func answerRequest(deviceKey: Data, id: Any?, params: ControlParams, conn: Connection) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let answer = try params.requestAnswer()
        return try self.requireTarget().controlAnswerRequest(answer, from: deviceKey)
          .flatMap(Self.object)
      } catch {
        return .failure(error)
      }
    }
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
