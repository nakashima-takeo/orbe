import Foundation
import OrbeRemoteWire

extension ControlServer {
  static func getRequest(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    target.controlRequest(id: try p.string("requestId")).flatMap(object)
  }

  func answerRequest(deviceKey: Data, id: Any?, params: ControlParams, conn: Connection) {
    let answer: RemoteRequestAnswer
    do throws(ControlError) {
      answer = try params.decoded(RemoteRequestAnswer.self)
    } catch {
      return conn.respond(id: id, result: .failure(error))
    }
    DispatchQueue.main.async {
      let outcome = Result { () throws(ControlError) in try self.requireTarget() }
        .flatMap { $0.controlAnswerRequest(answer, from: deviceKey) }
      self.queue.async { conn.respond(id: id, result: outcome.flatMap(Self.object)) }
    }
  }

  func awaitRequestAnswer(id: Any?, params: ControlParams, conn: Connection) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let requestId = try params.string("requestId")
        let input = HarnessJSONValue.fromFoundation(try params.value("input"))
        let currentText = try params.optionalString("currentText")
        let target = try self.requireTarget()
        guard let remoteAccess = self.remoteAccess, remoteAccess.isEnabled,
          !remoteAccess.devices.isEmpty,
          let request = await Self.claudeRequest(input, currentText: currentText)
        else { return .success([:]) }
        switch await target.controlAwaitRequestAnswer(request, id: requestId) {
        case .output(let output): return .success(["output": output])
        case .released: return .success([:])
        case .disconnected:
          // Orbe の終了で切った接続では、届け先が先に外れている。
          self.target?.controlEndRequest(id: requestId)
          return .success([:])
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
