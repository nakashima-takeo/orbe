import Foundation
import OrbeRemoteWire

extension ControlServer {
  func listStartOptions(
    deviceKey _: Data, id: Any?, params: ControlParams, conn: Connection
  ) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let request = try params.decoded(StartOptionsRequest.self)
        return try Self.object(
          self.requireTarget().controlStartOptions(workspaceId: request.workspaceId))
      } catch {
        return .failure(error)
      }
    }
  }

  func listStartSources(
    deviceKey _: Data, id: Any?, params: ControlParams, conn: Connection
  ) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let request = try params.decoded(StartSourcesRequest.self)
        return try await Self.object(self.requireTarget().controlStartSources(request))
      } catch {
        return .failure(error)
      }
    }
  }

  func startConversation(deviceKey: Data, id: Any?, params: ControlParams, conn: Connection) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let request = try params.decoded(StartConversationRequest.self)
        try params.checkPrompt("prompt", request.prompt)
        let requests = try self.requireRemoteAccess().requests(of: deviceKey)
        let reply = await requests.run(
          RemoteRequestKey(deviceKey: deviceKey, requestId: request.requestId),
          verb: "start_conversation", ifInterrupted: StartConversationReply(outcome: .unknown)
        ) { () throws(ControlError) in
          try self.requireTarget().controlStartConversation(request)
        }
        return reply.flatMap(Self.object)
      } catch {
        return .failure(error)
      }
    }
  }
}
