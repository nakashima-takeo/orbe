import Foundation
import OrbeRemoteWire

extension ControlServer {
  func sendInstruction(caller: RemoteCaller, id: Any?, params: ControlParams, conn: Connection) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let request = try params.decoded(SendInstructionRequest.self)
        try params.checkPrompt("text", request.text)
        let access = try self.requireRemoteAccess(for: .device(caller))
        let reply = await access.requestLog.run(
          RemoteRequestKey(deviceKey: caller.deviceKey, requestId: request.requestId),
          verb: "send_instruction", ifInterrupted: SendInstructionReply(outcome: .unknown)
        ) { () throws(ControlError) in
          try self.requireTarget(for: .device(caller)).controlSendInstruction(request)
        }
        return reply.flatMap(Self.object)
      } catch {
        return .failure(error)
      }
    }
  }

  func cancelInstruction(caller: RemoteCaller, id: Any?, params: ControlParams, conn: Connection) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let request = try params.decoded(CancelInstructionRequest.self)
        let access = try self.requireRemoteAccess(for: .device(caller))
        let reply = await access.requestLog.run(
          RemoteRequestKey(deviceKey: caller.deviceKey, requestId: request.requestId),
          verb: "cancel_instruction", ifInterrupted: CancelInstructionReply(outcome: .unknown)
        ) { () throws(ControlError) in
          let reply = try self.requireTarget(for: .device(caller)).controlCancelInstruction(request)
          return RemoteRequestLog.Started(ifInterrupted: reply) { _ in reply }
        }
        return reply.flatMap(Self.object)
      } catch {
        return .failure(error)
      }
    }
  }

  func markRead(caller: RemoteCaller, id: Any?, params: ControlParams, conn: Connection) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let request = try params.decoded(MarkReadRequest.self)
        return try Self.object(
          self.requireTarget(for: .device(caller)).controlMarkRead(request))
      } catch {
        return .failure(error)
      }
    }
  }
}
