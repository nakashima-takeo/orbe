import Foundation
import OrbeRemoteWire

extension ControlServer {
  private static let maxPromptBytes = 128 << 10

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

  func startConversation(deviceKey: Data, id: Any?, params: ControlParams, conn: Connection) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let request = try params.decoded(StartConversationRequest.self)
        guard !request.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
          throw params.invalid("prompt", "must not be blank")
        }
        guard request.prompt.utf8.count <= Self.maxPromptBytes else {
          throw params.invalid("prompt", "must be at most \(Self.maxPromptBytes) bytes")
        }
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
