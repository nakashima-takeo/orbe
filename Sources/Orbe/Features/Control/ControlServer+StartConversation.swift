import Foundation
import OrbeRemoteWire

extension ControlServer {
  func listStartOptions(
    deviceKey: Data, id: Any?, params: ControlParams, conn: Connection
  ) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let request = try params.decoded(StartOptionsRequest.self)
        return try Self.object(
          self.requireTarget(for: .device(key: deviceKey))
            .controlStartOptions(workspaceId: request.workspaceId))
      } catch {
        return .failure(error)
      }
    }
  }

  func listStartSources(
    deviceKey: Data, id: Any?, params: ControlParams, conn: Connection
  ) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let request = try params.decoded(StartSourcesRequest.self)
        return try await Self.object(
          self.requireTarget(for: .device(key: deviceKey)).controlStartSources(request))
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
        let access = try self.requireRemoteAccess(for: .device(key: deviceKey))
        let reply = await access.requestLog.run(
          RemoteRequestKey(deviceKey: deviceKey, requestId: request.requestId),
          verb: RemoteRequestLog.startVerb,
          ifInterrupted: StartConversationReply(outcome: .unknown),
          conversation: request
        ) { () throws(ControlError) in
          try self.requireTarget(for: .device(key: deviceKey)).controlStartConversation(request)
        }
        return reply.flatMap(Self.object)
      } catch {
        return .failure(error)
      }
    }
  }

  func getStart(deviceKey: Data, id: Any?, params: ControlParams, conn: Connection) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let request = try params.decoded(StartRequest.self)
        let access = try self.requireRemoteAccess(for: .device(key: deviceKey))
        return try Self.object(access.requestLog.content(of: request.startId))
      } catch {
        return .failure(error)
      }
    }
  }

  func cancelStart(deviceKey: Data, id: Any?, params: ControlParams, conn: Connection) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let request = try params.decoded(CancelStartRequest.self)
        let access = try self.requireRemoteAccess(for: .device(key: deviceKey))
        let reply = await access.requestLog.run(
          RemoteRequestKey(deviceKey: deviceKey, requestId: request.requestId),
          verb: "cancel_start", ifInterrupted: CancelStartReply(outcome: .unknown)
        ) { () throws(ControlError) in
          try self.requireTarget(for: .device(key: deviceKey)).controlCancelStart(request.startId)
        }
        return reply.flatMap(Self.object)
      } catch {
        return .failure(error)
      }
    }
  }

  func dismissStart(deviceKey: Data, id: Any?, params: ControlParams, conn: Connection) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let request = try params.decoded(StartRequest.self)
        let access = try self.requireRemoteAccess(for: .device(key: deviceKey))
        if let dismissed = try access.requestLog.dismiss(request.startId),
          dismissed.outcome == .failed || dismissed.outcome == .notStarted,
          let tabId = dismissed.tabId,
          let stateChangedAt = dismissed.stateChangedAt
        {
          self.target?.controlDismissStart(tabId: tabId, stateChangedAt: stateChangedAt)
        }
        return Self.object(DismissStartReply(outcome: .dismissed))
      } catch {
        return .failure(error)
      }
    }
  }
}
