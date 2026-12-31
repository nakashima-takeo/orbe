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
        let answer = try params.decoded(RemoteRequestAnswer.self)
        return try self.requireTarget().controlAnswerRequest(answer, from: deviceKey)
          .flatMap(Self.object)
      } catch {
        return .failure(error)
      }
    }
  }
}
