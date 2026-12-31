import Foundation
import OrbeRemoteWire

extension ControlServer {
  func sendInstruction(deviceKey: Data, id: Any?, params: ControlParams, conn: Connection) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let request = try params.decoded(SendInstructionRequest.self)
        try params.checkPrompt("text", request.text)
        let requests = try self.requireRemoteAccess().requests(of: deviceKey)
        let reply = await requests.run(
          RemoteRequestKey(deviceKey: deviceKey, requestId: request.requestId),
          verb: "send_instruction", ifInterrupted: SendInstructionReply(outcome: .unknown)
        ) { () throws(ControlError) in
          try self.requireTarget().controlSendInstruction(request)
        }
        return reply.flatMap(Self.object)
      } catch {
        return .failure(error)
      }
    }
  }

  func markRead(deviceKey _: Data, id: Any?, params: ControlParams, conn: Connection) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let request = try params.decoded(MarkReadRequest.self)
        return try Self.object(self.requireTarget().controlMarkRead(request))
      } catch {
        return .failure(error)
      }
    }
  }
}
