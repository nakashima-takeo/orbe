import Foundation

func workspaceUUID(_ value: Any?) -> UUID? {
  (value as? String).flatMap(UUID.init(uuidString:))
}
