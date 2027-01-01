import Foundation
import OrbeRemoteWire

extension ControlServer {
  func listStartOptions(
    caller: RemoteCaller, id: Any?, params: ControlParams, conn: Connection
  ) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let request = try params.decoded(StartOptionsRequest.self)
        return try Self.object(
          self.requireTarget(for: .device(caller))
            .controlStartOptions(workspaceId: request.workspaceId))
      } catch {
        return .failure(error)
      }
    }
  }

  func listStartSources(
    caller: RemoteCaller, id: Any?, params: ControlParams, conn: Connection
  ) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let request = try params.decoded(StartSourcesRequest.self)
        return try await Self.object(
          self.requireTarget(for: .device(caller)).controlStartSources(request))
      } catch {
        return .failure(error)
      }
    }
  }

  func startConversation(caller: RemoteCaller, id: Any?, params: ControlParams, conn: Connection) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let request = try params.decoded(StartConversationRequest.self)
        try params.checkPrompt("prompt", request.prompt)
        let access = try self.requireRemoteAccess(for: .device(caller))
        let reply = await access.requestLog.run(
          RemoteRequestKey(deviceKey: caller.deviceKey, requestId: request.requestId),
          verb: "start_conversation", ifInterrupted: StartConversationReply(outcome: .unknown)
        ) { () throws(ControlError) in
          try self.requireTarget(for: .device(caller)).controlStartConversation(request)
        }
        return reply.flatMap(Self.object)
      } catch {
        return .failure(error)
      }
    }
  }
}
