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
}
