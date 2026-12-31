import Foundation
import OrbeRemoteWire

extension ControlServer {
  static func readConversation(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    target.controlReadConversation(tabId: try p.int("tabId")).flatMap(\.controlResult)
  }
}

extension RemoteConversation {
  fileprivate var controlResult: Result<Any, ControlError> {
    do {
      return .success(try JSONSerialization.jsonObject(with: JSONEncoder().encode(self)))
    } catch {
      return .failure(ControlError(code: -32000, message: "conversation unavailable: \(error)"))
    }
  }
}
